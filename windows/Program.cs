using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Diagnostics;
using System.Security.Cryptography;

namespace Folio;

// The window is a native Win32 host for the official Flutter Windows engine.
// All application layout, rendering and editing is Dart/Flutter.
internal static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        if (args.Length > 0 && args[0] is "--apply-update-plan" or "--recover-update-plan")
        {
            bool recover = args[0] == "--recover-update-plan";
            Environment.ExitCode = args.Length == (recover ? 2 : 3) ? UpdateCoordinator.RunHelper(args[1], recover, recover ? null : args[2]) : 1;
            return;
        }
        // Do not bypass the launcher's interrupted-update barrier even when a
        // user invokes the managed DLL through a separate dotnet executable.
        FileStream? rootLease = null;
        try
        {
            var layout=SetupLayout.Resolve(AppContext.BaseDirectory);
            string root=layout?.Root ?? AppContext.BaseDirectory;
            if (File.Exists(Path.Combine(AppContext.BaseDirectory, "portable.mode"))) rootLease = UpdateRootLease.Acquire(root, exclusive: false);
            else if(layout!=null && File.Exists(Path.Combine(root,".mango-update-root.lock"))) rootLease = UpdateRootLease.Acquire(root, exclusive:false);
            string marker = Path.Combine(root, UpdatePaths.Marker);
            UpdatePaths.NoReparse(marker);
            if (File.Exists(marker) || Directory.Exists(marker)) throw new IOException("Pending update");
        }
        catch
        {
            MessageBox.Show("An update is in progress or needs recovery. Do not start Mango until it finishes. If interrupted, see RECOVERY.txt in %LOCALAPPDATA%\\MANGOnotes\\update\\ready.", "MANGOnotes", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            Environment.ExitCode = 5; return;
        }
        TaskbarIdentity.SetProcessAppId();
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2);
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        // Flutter pairs WM_CHAR / WM_SYSCHAR with WM_KEYDOWN to complete key
        // events, including Ctrl shortcuts. Let the child window receive both.
        using (rootLease) Application.Run(new WindowManager(args));
    }

    internal static Icon? LoadAppIcon(Size? preferredSize = null)
    {
        try
        {
            using var stream = typeof(Program).Assembly.GetManifestResourceStream("app.ico");
            if (stream != null)
            {
                return preferredSize.HasValue ? new Icon(stream, preferredSize.Value) : new Icon(stream);
            }
        }
        catch { }
        return null;
    }
}

internal sealed class FlutterWindow : Form
{
    readonly WindowManager manager;
    readonly bool capture;
    readonly bool secondaryQa;
    readonly string[] arguments;
    readonly string? noteId;
    readonly bool isQuickNote;
    bool screenProtected;
    int privateAuthentications;

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool SetWindowDisplayAffinity(IntPtr hwnd, uint affinity);

    bool ApplyCapturePolicy()
    {
        if (!IsHandleCreated) return false;
        if (!screenProtected && privateAuthentications == 0)
            return SetWindowDisplayAffinity(Handle, 0); // WDA_NONE
        // Fall back to WDA_MONITOR on pre-2004 Windows 10.
        return SetWindowDisplayAffinity(Handle, 0x11) || SetWindowDisplayAffinity(Handle, 1);
    }

    async Task<bool> VerifyPrivately()
    {
        privateAuthentications++;
        ApplyCapturePolicy();
        try { return await Hello.Verify(Handle); }
        finally { privateAuthentications--; ApplyCapturePolicy(); }
    }
    IntPtr controller, child, messenger;
    readonly Engine.MessageCallback callback;
    FileDropTarget? fileDrop;
    readonly VoiceAudio voiceAudio = new();
    readonly AsrDecode asrDecode;
    bool closing;
    bool closingRequested;
    TaskCompletionSource<bool>? pendingCloseReply;
    bool isFullscreen;
    FormBorderStyle savedBorderStyle = FormBorderStyle.Sizable;
    FormWindowState savedWindowState = FormWindowState.Normal;
    Rectangle savedNormalBounds;
    readonly System.Windows.Forms.Timer redraw = new() { Interval = 16 };
    System.Windows.Forms.Timer? qnAnimTimer;
    bool qnAnimating;
    bool qnTargetHidden;
    string? qnHideToken;
    TaskCompletionSource<bool>? qnHideReply;
    public bool QuickNoteHidePending => qnHideReply != null;
    public bool QuickNotePresented => !IsDisposed && Visible &&
        WindowState != FormWindowState.Minimized && !qnTargetHidden;

    public async Task<bool> RequestQuickNoteHideAsync()
    {
        if (!isQuickNote || !QuickNotePresented || QuickNoteHidePending ||
            closingRequested || manager.UpdateExitInProgress || messenger == IntPtr.Zero)
            return false;
        var reply = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var token = Guid.NewGuid().ToString("N");
        qnHideReply = reply;
        qnHideToken = token;
        // Freeze edits while the existing note save queue drains.
        Enabled = false;
        try
        {
            var bytes = JsonSerializer.SerializeToUtf8Bytes(new { @event = "quickNoteHideRequested", token });
            if (!Engine.FlutterDesktopMessengerSend(messenger, "folio/native", bytes, (nuint)bytes.Length))
                return false;
            await Task.WhenAny(reply.Task, Task.Delay(15000));
            if (IsDisposed || manager.UpdateExitInProgress || closingRequested ||
                !reply.Task.IsCompletedSuccessfully || !reply.Task.Result)
                return false;
            AnimateQuickNoteHide();
            return true;
        }
        finally
        {
            if (qnHideReply == reply)
            {
                qnHideReply = null;
                qnHideToken = null;
                if (!IsDisposed && !manager.UpdateExitInProgress && !closingRequested &&
                    !qnTargetHidden)
                    Enabled = true;
            }
        }
    }

    bool AcceptQuickNoteHideReply(JsonElement args)
    {
        if (!isQuickNote || qnHideReply == null ||
            !args.TryGetProperty("token", out var token) || token.ValueKind != JsonValueKind.String ||
            token.GetString() != qnHideToken)
            return false;
        var ready = args.TryGetProperty("ready", out var value) && value.ValueKind == JsonValueKind.True;
        return qnHideReply.TrySetResult(ready);
    }

    int qnRestingTop;
    readonly Icon? windowIcon;

    public string? NoteId => noteId;
    public bool IsQuickNote => isQuickNote;
    public bool IsFullscreen => isFullscreen;

    protected override bool ShowWithoutActivation => capture || secondaryQa;
    protected override CreateParams CreateParams
    {
        get
        {
            var p = base.CreateParams;
            if (capture || secondaryQa) p.ExStyle |= 0x08000000;
            return p;
        }
    }

    public FlutterWindow(WindowManager manager, string[] args, string? noteId, string initialTitle, bool isQuickNote = false)
    {
        this.manager = manager;
        asrDecode = new AsrDecode(manager.DataDirectory);
        this.noteId = noteId;
        this.isQuickNote = isQuickNote;
        arguments = args;
        capture = args.Contains("--screenshot");
        secondaryQa = args.Contains("--secondary-qa");
        callback = OnMessage;

        Text = initialTitle;
        windowIcon = Program.LoadAppIcon();
        if (windowIcon != null) Icon = windowIcon;
        MinimumSize = isQuickNote
            ? new Size(360, 380)
            : noteId == null
            ? new Size(370, 500)
            : new Size(420, 440);
        if (isQuickNote)
        {
            ShowInTaskbar = true;
            MaximizeBox = false;
        }
        BackColor = Color.FromArgb(247, 246, 241);

        ApplyInitialGeometry();

        FormClosing += ClosingAsync;
        Resize += (_, _) =>
        {
            if (child != IntPtr.Zero) Engine.MoveWindow(child, 0, 0, ClientSize.Width, ClientSize.Height, true);
            if (!isFullscreen && !qnAnimating && WindowState == FormWindowState.Normal) savedNormalBounds = Bounds;
        };
        Move += (_, _) =>
        {
            if (!isFullscreen && !qnAnimating && WindowState == FormWindowState.Normal) savedNormalBounds = Bounds;
        };
        DpiChanged += (_, _) =>
        {
            if (child != IntPtr.Zero) Engine.MoveWindow(child, 0, 0, ClientSize.Width, ClientSize.Height, true);
        };
        Shown += (_, _) =>
        {
            if (capture || secondaryQa) Engine.SetWindowPos(Handle, new IntPtr(1), 0, 0, 0, 0, 0x0013);
        };
        redraw.Tick += (_, _) =>
        {
            if (controller != IntPtr.Zero) Engine.FlutterDesktopViewControllerForceRedraw(controller);
        };
    }

    void ApplyInitialGeometry()
    {
        if (capture)
        {
            Width = 1380;
            Height = 890;
            StartPosition = FormStartPosition.CenterScreen;
            savedNormalBounds = Bounds;
            return;
        }

        var saved = isQuickNote
            ? manager.StateStore.GetQuickNote()
            : noteId == null
            ? manager.StateStore.GetMain()
            : manager.StateStore.GetNote(noteId);
        if (saved != null && saved.Width >= MinimumSize.Width && saved.Height >= MinimumSize.Height)
        {
            var clamped = WindowStateStore.ClampToScreens(
                new Rectangle(saved.X, saved.Y, saved.Width, saved.Height),
                MinimumSize);
            StartPosition = FormStartPosition.Manual;
            Bounds = clamped;
            savedNormalBounds = clamped;
            if (saved.Maximized && !isQuickNote) WindowState = FormWindowState.Maximized;
        }
        else if (isQuickNote)
        {
            var area = Screen.PrimaryScreen?.WorkingArea ?? new Rectangle(0, 0, 1280, 800);
            const int qW = 470;
            const int qH = 540;
            var desired = new Rectangle(
                Math.Max(area.Left + 24, area.Right - qW - 28),
                Math.Max(area.Top + 24, area.Bottom - qH - 28),
                qW,
                qH);
            var clamped = WindowStateStore.ClampToScreens(desired, MinimumSize);
            StartPosition = FormStartPosition.Manual;
            Bounds = clamped;
            savedNormalBounds = clamped;
        }
        else if (noteId == null)
        {
            Width = 1380;
            Height = 890;
            StartPosition = FormStartPosition.CenterScreen;
            savedNormalBounds = Bounds;
        }
        else
        {
            int offset = 36 * Math.Min(6, manager.OpenWindowCount);
            var area = Screen.PrimaryScreen?.WorkingArea ?? new Rectangle(0, 0, 1280, 800);
            var desired = new Rectangle(
                area.Left + 140 + offset,
                area.Top + 90 + offset,
                780,
                700);
            var clamped = WindowStateStore.ClampToScreens(desired, MinimumSize);
            StartPosition = FormStartPosition.Manual;
            Bounds = clamped;
            savedNormalBounds = clamped;
        }
    }

    public void PersistGeometry(bool force = false)
    {
        if (!force && (capture || secondaryQa)) return;
        Rectangle toSave = isFullscreen
            ? savedNormalBounds
            : (WindowState == FormWindowState.Normal ? Bounds : RestoreBounds);
        if (toSave.Width < MinimumSize.Width || toSave.Height < MinimumSize.Height) return;
        bool maximized = isFullscreen ? savedWindowState == FormWindowState.Maximized : WindowState == FormWindowState.Maximized;
        if (isQuickNote) manager.StateStore.SaveQuickNote(toSave);
        else if (noteId == null) manager.StateStore.SaveMain(toSave, maximized);
        else manager.StateStore.SaveNote(noteId, toSave, maximized);
    }

    public bool ToggleFullscreen(bool? explicitState = null)
    {
        bool target = explicitState ?? !isFullscreen;
        if (target == isFullscreen) return isFullscreen;

        if (target)
        {
            savedBorderStyle = FormBorderStyle;
            savedWindowState = WindowState;
            savedNormalBounds = WindowState == FormWindowState.Normal ? Bounds : RestoreBounds;
            var screenBounds = Screen.FromHandle(Handle).Bounds;
            isFullscreen = true;
            FormBorderStyle = FormBorderStyle.None;
            WindowState = FormWindowState.Normal;
            Bounds = screenBounds;
            ApplyWindowCorners(rounded: false);
        }
        else
        {
            isFullscreen = false;
            FormBorderStyle = savedBorderStyle;
            Bounds = WindowStateStore.ClampToScreens(savedNormalBounds, MinimumSize);
            WindowState = savedWindowState;
            ApplyWindowCorners(rounded: true);
        }
        if (child != IntPtr.Zero) Engine.MoveWindow(child, 0, 0, ClientSize.Width, ClientSize.Height, true);
        SendHostEvent(JsonSerializer.Serialize(new { @event = "fullscreenChanged", value = isFullscreen }));
        return isFullscreen;
    }

    void ApplyImmersiveDarkMode(bool dark)
    {
        BackColor = dark ? Color.FromArgb(28, 28, 30) : Color.FromArgb(247, 246, 241);
        int value = dark ? 1 : 0;
        // DWMWA_USE_IMMERSIVE_DARK_MODE = 20 on Windows 11 / 20H1+, fallback 19 on older Win10 builds
        if (Engine.DwmSetWindowAttribute(Handle, 20, ref value, sizeof(int)) != 0)
        {
            Engine.DwmSetWindowAttribute(Handle, 19, ref value, sizeof(int));
        }
        ApplyWindowCorners(rounded: !isFullscreen);
    }

    void ApplyWindowCorners(bool rounded = true)
    {
        if (!IsHandleCreated) return;
        // DWMWA_WINDOW_CORNER_PREFERENCE = 33: DWMWCP_ROUND (2), DWMWCP_DONOTROUND (1)
        // Applies natively on Windows 11 (Build >= 22000); ignored cleanly on Windows 10.
        int pref = rounded ? 2 : 1;
        Engine.DwmSetWindowAttribute(Handle, 33, ref pref, sizeof(int));
    }

    void StopQuickNoteAnimation()
    {
        if (qnAnimTimer != null)
        {
            qnAnimTimer.Stop();
            qnAnimTimer.Dispose();
            qnAnimTimer = null;
        }
        qnAnimating = false;
    }

    public void AnimateQuickNoteShow()
    {
        if (IsDisposed) return;
        qnHideReply?.TrySetResult(false);
        qnTargetHidden = false;
        if (!manager.UpdateExitInProgress && !closingRequested) Enabled = true;
        StopQuickNoteAnimation();
        if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
        if (capture || secondaryQa || !SystemInformation.IsMenuAnimationEnabled)
        {
            Opacity = 1.0;
            Show();
            Activate();
            BringToFront();
            return;
        }
        double scale = Math.Max(1.0, DeviceDpi / 96.0);
        int slidePx = (int)Math.Round(16.0 * scale);
        int targetTop = savedNormalBounds.Height >= MinimumSize.Height ? savedNormalBounds.Y : Top;
        qnRestingTop = targetTop;
        qnAnimating = true;
        Opacity = 0.0;
        Top = targetTop + slidePx;
        Show();
        Activate();
        BringToFront();

        var started = Stopwatch.StartNew();
        const double durationMs = 190.0;
        var timer = new System.Windows.Forms.Timer { Interval = 16 };
        qnAnimTimer = timer;
        timer.Tick += (_, _) =>
        {
            if (IsDisposed)
            {
                StopQuickNoteAnimation();
                return;
            }
            double t = Math.Min(1.0, started.Elapsed.TotalMilliseconds / durationMs);
            // easeOutCubic
            double eased = 1.0 - Math.Pow(1.0 - t, 3.0);
            Opacity = eased;
            Top = targetTop + (int)Math.Round(slidePx * (1.0 - eased));
            if (t >= 1.0)
            {
                Opacity = 1.0;
                Top = targetTop;
                StopQuickNoteAnimation();
            }
        };
        timer.Start();
    }

    public void AnimateQuickNoteHide()
    {
        if (IsDisposed || !Visible || qnTargetHidden) return;
        qnTargetHidden = true;
        PersistGeometry(force: true);
        StopQuickNoteAnimation();
        if (capture || secondaryQa || !SystemInformation.IsMenuAnimationEnabled)
        {
            Hide();
            return;
        }
        double scale = Math.Max(1.0, DeviceDpi / 96.0);
        int slidePx = (int)Math.Round(14.0 * scale);
        int startTop = Top;
        qnRestingTop = startTop;
        qnAnimating = true;

        var started = Stopwatch.StartNew();
        const double durationMs = 145.0;
        var timer = new System.Windows.Forms.Timer { Interval = 16 };
        qnAnimTimer = timer;
        timer.Tick += (_, _) =>
        {
            if (IsDisposed)
            {
                StopQuickNoteAnimation();
                return;
            }
            double t = Math.Min(1.0, started.Elapsed.TotalMilliseconds / durationMs);
            // easeInCubic
            double eased = t * t * t;
            Opacity = Math.Max(0.0, 1.0 - eased);
            Top = startTop + (int)Math.Round(slidePx * eased);
            if (t >= 1.0)
            {
                Hide();
                Top = qnRestingTop;
                Opacity = 1.0;
                StopQuickNoteAnimation();
            }
        };
        timer.Start();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        ApplyCapturePolicy();
        TaskbarIdentity.ApplyWindowProperties(Handle);
        ApplyWindowCorners(rounded: !isFullscreen);
    }

    protected override void OnHandleDestroyed(EventArgs e)
    {
        TaskbarIdentity.ClearWindowProperties(Handle);
        base.OnHandleDestroyed(e);
    }

    public void SendHostEvent(string payload) => SendHostMessage("folio/native", payload);

    void SendHostMessage(string channel, string payload)
    {
        if (IsDisposed || messenger == IntPtr.Zero) return;
        void send()
        {
            if (IsDisposed || messenger == IntPtr.Zero) return;
            var bytes = Encoding.UTF8.GetBytes(payload);
            Engine.FlutterDesktopMessengerSend(messenger, channel, bytes, (nuint)bytes.Length);
        }
        if (InvokeRequired) BeginInvoke((Action)send);
        else send();
    }

    public void ForceClose()
    {
        closing = true;
        if (InvokeRequired) BeginInvoke((Action)Close);
        else Close();
    }

    protected override void OnLoad(EventArgs e)
    {
        base.OnLoad(e);
        string root = AppContext.BaseDirectory;
        int bundle = Array.IndexOf(arguments, "--bundle");
        if (bundle >= 0 && bundle + 1 < arguments.Length) root = Path.GetFullPath(arguments[bundle + 1]);
        var assets = Marshal.StringToHGlobalUni(Path.Combine(root, "data", "flutter_assets"));
        var icu = Marshal.StringToHGlobalUni(Path.Combine(root, "data", "icudtl.dat"));
        var aot = Marshal.StringToHGlobalUni(Path.Combine(root, "data", "app.so"));
        var argv = arguments.Select(Marshal.StringToCoTaskMemUTF8).ToArray();
        IntPtr args = Marshal.AllocHGlobal(IntPtr.Size * argv.Length);
        for (int i = 0; i < argv.Length; i++) Marshal.WriteIntPtr(args, i * IntPtr.Size, argv[i]);
        var props = new Engine.Properties
        {
            assets_path = assets,
            icu_data_path = icu,
            aot_library_path = aot,
            dart_entrypoint_argc = argv.Length,
            dart_entrypoint_argv = args,
        };
        var engine = Engine.FlutterDesktopEngineCreate(ref props);
        Marshal.FreeHGlobal(assets);
        Marshal.FreeHGlobal(icu);
        Marshal.FreeHGlobal(aot);
        foreach (var p in argv) Marshal.FreeCoTaskMem(p);
        Marshal.FreeHGlobal(args);
        if (engine == IntPtr.Zero)
        {
            MessageBox.Show("The Flutter engine could not start.", "Notes");
            Close();
            return;
        }
        messenger = Engine.FlutterDesktopEngineGetMessenger(engine);
        Engine.FlutterDesktopMessengerSetCallback(messenger, "folio/native", callback, IntPtr.Zero);
        controller = Engine.FlutterDesktopViewControllerCreate(ClientSize.Width, ClientSize.Height, engine);
        if (controller == IntPtr.Zero)
        {
            MessageBox.Show("The Flutter view could not start.", "Notes");
            Close();
            return;
        }
        child = Engine.FlutterDesktopViewGetHWND(Engine.FlutterDesktopViewControllerGetView(controller));
        Engine.SetParent(child, Handle);
        Engine.MoveWindow(child, 0, 0, ClientSize.Width, ClientSize.Height, true);
        fileDrop = new FileDropTarget(child, payload => SendHostMessage("folio/file-drop", payload));
        if (!capture && !secondaryQa) Engine.SetFocus(child);
        if (capture) redraw.Start();
    }

    protected override void WndProc(ref Message m)
    {
        const int WM_CLOSE = 0x0010;
        const int WM_MENUCHAR = 0x0120;
        const int WM_SYSCHAR = 0x0106;
        const int WM_CHAR = 0x0102;
        if (m.Msg == WM_MENUCHAR)
        {
            // Suppress Windows warning beep (MNC_CLOSE << 16) on Alt / Ctrl+Alt shortcuts.
            m.Result = (IntPtr)0x00010000;
            return;
        }
        if (m.Msg != WM_CLOSE &&
            controller != IntPtr.Zero &&
            Engine.FlutterDesktopViewControllerHandleTopLevelWindowProc(controller, m.HWnd, (uint)m.Msg, m.WParam, m.LParam, out var result))
        {
            m.Result = result;
            return;
        }
        if (m.Msg == WM_SYSCHAR && (int)m.WParam != 0x20)
        {
            m.Result = IntPtr.Zero;
            return;
        }
        if (m.Msg == WM_CHAR)
        {
            int ch = (int)m.WParam;
            if (ch > 0 && ch < 0x20 && ch != 0x08 && ch != 0x09 && ch != 0x0D && ch != 0x1B)
            {
                m.Result = IntPtr.Zero;
                return;
            }
        }
        base.WndProc(ref m);
    }

    void OnMessage(IntPtr source, IntPtr pointer, IntPtr userdata)
    {
        var msg = Marshal.PtrToStructure<Engine.Message>(pointer);
        var bytes = new byte[(int)msg.message_size];
        Marshal.Copy(msg.message, bytes, 0, bytes.Length);
        var handle = msg.response_handle;
        BeginInvoke(async () =>
        {
            object? value = null;
            string? error = null;
            try
            {
                using var json = JsonDocument.Parse(bytes);
                string method = json.RootElement.GetProperty("method").GetString()!;
                var a = json.RootElement.GetProperty("args");
                switch (method)
                {
                    case "setScreenProtected":
                        screenProtected = a.GetProperty("protected").GetBoolean();
                        value = ApplyCapturePolicy();
                        break;
                    case "asrLibraryPath":
                        value = AsrDecode.Supported ? AsrDecode.LibraryPath : null;
                        break;
                    case "asrDecode": case "asrCancel": case "asrRelease":
                        value = await asrDecode.Handle(method, a);
                        break;
                    case "voiceStartCapture": case "voiceCaptureStatus": case "voiceFinishCapture":
                    case "voiceCancelCapture": case "voiceLoadPlayback": case "voicePlaybackStatus":
                    case "voiceSetPlaying": case "voiceSeek": case "voiceReleasePlayback":
                        value = await voiceAudio.Handle(method, a);
                        break;
                    case "renderPdfPage":
                        value = await PdfPreview.Render(a.GetProperty("data").GetString()!,
                            a.GetProperty("index").GetInt32(), a.GetProperty("maxEdge").GetInt32());
                        break;
                    case "pick":
                        using (var dialog = new OpenFileDialog { Title = "Add a file", CheckFileExists = true })
                        {
                            if (dialog.ShowDialog(this) == DialogResult.OK)
                            {
                                var info = new FileInfo(dialog.FileName);
                                if (info.Length > (info.Extension.Equals(".folio", StringComparison.OrdinalIgnoreCase) ? 256 : 25) * 1024L * 1024L)
                                    throw new IOException("File exceeds the import limit (25 MB per attachment, 256 MB per backup).");
                                value = new { name = info.Name, data = Convert.ToBase64String(await File.ReadAllBytesAsync(info.FullName)) };
                            }
                        }
                        break;
                    case "export":
                        using (var dialog = new SaveFileDialog { Title = "Export", FileName = SafeName(a.GetProperty("name").GetString()!), OverwritePrompt = true })
                        {
                            if (dialog.ShowDialog(this) == DialogResult.OK)
                            {
                                await File.WriteAllBytesAsync(dialog.FileName, Convert.FromBase64String(a.GetProperty("data").GetString()!));
                                value = true;
                            }
                            else value = false;
                        }
                        break;
                    case "saveToDownloads":
                        {
                            string downloadsDir = GetDownloadsDirectory();
                            Directory.CreateDirectory(downloadsDir);
                            string safe = SafeName(a.GetProperty("name").GetString()!);
                            string dest = UniqueFilePath(downloadsDir, safe);
                            await File.WriteAllBytesAsync(dest, Convert.FromBase64String(a.GetProperty("data").GetString()!));
                            value = dest;
                            break;
                        }
                    case "open":
                        {
                            string dir = Path.Combine(Path.GetTempPath(), "Folio-preview");
                            Directory.CreateDirectory(dir);
                            string path = Path.Combine(dir, SafeName(a.GetProperty("name").GetString()!));
                            await File.WriteAllBytesAsync(path, Convert.FromBase64String(a.GetProperty("data").GetString()!));
                            Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
                            value = true;
                            break;
                        }
                    case "authenticate":
                        value = await VerifyPrivately();
                        break;
                    case "authAvailability":
                        value = await Hello.Availability();
                        break;
                    case "setFileDropTarget":
                        value = fileDrop?.SetArea(a) == true;
                        break;
                    case "clearFileDropTarget":
                        value = fileDrop?.ClearArea(a.GetProperty("token").GetString()) == true;
                        break;
                    case "testFileDrop":
                        if (!arguments.Contains("--qa")) throw new NotSupportedException();
                        value = fileDrop?.Simulate(a) == true;
                        break;
                    case "testWindowSize":
                        if (!arguments.Contains("--qa")) throw new NotSupportedException();
                        ClientSize = new Size(a.GetProperty("width").GetInt32(), a.GetProperty("height").GetInt32());
                        value = true;
                        break;
                    case "protect":
                        value = Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(a.GetProperty("data").GetString()!), null, DataProtectionScope.CurrentUser));
                        break;
                    case "unprotectSecret":
                        value = Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(a.GetProperty("data").GetString()!), null, DataProtectionScope.CurrentUser));
                        break;
                    case "unprotect":
                        if (!await VerifyPrivately())
                            throw new UnauthorizedAccessException("Windows Hello verification was cancelled or is unavailable. Set up Windows Hello in Windows Settings.");
                        value = Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(a.GetProperty("data").GetString()!), null, DataProtectionScope.CurrentUser));
                        break;
                    case "directory":
                        value = manager.DataDirectory;
                        break;
                    case "portableDirectory":
                        value = Path.Combine(AppContext.BaseDirectory, "portable-data");
                        break;
                    case "isPortable":
                        value = manager.IsPortable;
                        break;
                    case "spellCheck":
                        {
                            string txt = a.GetProperty("text").GetString() ?? "";
                            string? lang = a.TryGetProperty("lang", out var lp) ? lp.GetString() : null;
                            var custom = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                            if (a.TryGetProperty("dictionary", out var dp) && dp.ValueKind == JsonValueKind.Array)
                            {
                                foreach (var item in dp.EnumerateArray())
                                {
                                    var w = item.GetString();
                                    if (!string.IsNullOrWhiteSpace(w)) custom.Add(w.ToLowerInvariant());
                                }
                            }
                            value = EditorServices.CheckSpelling(txt, lang, custom);
                            break;
                        }
                    case "addDictionaryWord":
                        {
                            string w = a.GetProperty("word").GetString() ?? "";
                            string lang = a.TryGetProperty("lang", out var lp) ? (lp.GetString() ?? "en-US") : "en-US";
                            value = EditorServices.AddToOsDictionary(w, lang);
                            break;
                        }
                    case "startDictation":
                        if (child != IntPtr.Zero) Engine.SetFocus(child);
                        value = EditorServices.TriggerWindowsDictation();
                        break;
                    case "readClipboardRich":
                        value = EditorServices.ReadClipboardRich();
                        break;
                    case "writeClipboardRich":
                        {
                            string plain = a.GetProperty("text").GetString() ?? "";
                            string? html = a.TryGetProperty("html", out var hp) ? hp.GetString() : null;
                            value = EditorServices.WriteClipboardRich(plain, html);
                            break;
                        }
                    case "setTitle":
                        Text = a.GetProperty("title").GetString() ?? "Notes";
                        value = true;
                        break;
                    case "setWindowTheme":
                        ApplyImmersiveDarkMode(a.GetProperty("dark").GetBoolean());
                        value = true;
                        break;
                    case "toggleFullscreen":
                        bool? explicitFs = a.TryGetProperty("enabled", out var fsProp) ? fsProp.GetBoolean() : null;
                        value = ToggleFullscreen(explicitFs);
                        break;
                    case "openNoteWindow":
                        {
                            string targetId = a.GetProperty("noteId").GetString()!;
                            string? noteTitle = a.TryGetProperty("title", out var tProp) ? tProp.GetString() : null;
                            manager.OpenNoteWindow(targetId, noteTitle);
                            value = manager.OpenWindowCount;
                            break;
                        }
                    case "closeNoteWindow":
                        {
                            string targetId = a.GetProperty("noteId").GetString()!;
                            value = manager.CloseNoteWindow(targetId);
                            break;
                        }
                    case "focusMainWindow":
                        {
                            string? openNoteId = a.TryGetProperty("noteId", out var onProp) ? onProp.GetString() : null;
                            manager.FocusMainWindow(openNoteId);
                            value = true;
                            break;
                        }
                    case "verifyUpdateManifest":
                        value = UpdateCoordinator.VerifyManifest(a); break;
                    case "updateCacheDirectory":
                        value = manager.Updater.CacheDirectory(); break;
                    case "windowsUpdateCapability":
                        value = manager.Updater.Capability(); break;
                    case "stageWindowsUpdate":
                        if (isQuickNote || noteId != null || capture || secondaryQa || arguments.Contains("--qa") || manager.UpdateExitInProgress || manager.OpenNoteIds.Count != 0)
                            value = new { ready = false, reason = "manualRequired" };
                        else value = await manager.Updater.StageAsync(a);
                        break;
                    case "cancelWindowsUpdate":
                        value = manager.Updater.Cancel(); break;
                    case "openUrl":
                        {
                            string rawUrl = a.GetProperty("url").GetString() ?? "";
                            value = QuickNoteHost.OpenUrl(rawUrl);
                            break;
                        }
                    case "fetchLinkPreview":
                        {
                            string rawUrl = a.GetProperty("url").GetString() ?? "";
                            value = await QuickNoteHost.FetchLinkPreviewAsync(rawUrl);
                            break;
                        }
                    case "openQuickNote":
                        {
                            bool? forceNew = a.TryGetProperty("forceNew", out var fnProp) ? fnProp.GetBoolean() : null;
                            bool captureClip = a.TryGetProperty("captureClipboard", out var ccProp) && ccProp.GetBoolean();
                            string? uri = a.TryGetProperty("uri", out var uProp) ? uProp.GetString() : null;
                            manager.OpenQuickNoteWindow(forceNew, captureClip, uri);
                            value = manager.OpenWindowCount;
                            break;
                        }
                    case "qaToggleQuickNote":
                        value = arguments.Contains("--qa") && await manager.ToggleQuickNoteWindowAsync();
                        break;
                    case "qaMinimizeQuickNote":
                        value = arguments.Contains("--qa") && manager.MinimizeQuickNoteForQa();
                        break;
                    case "quickNoteHideReply":
                        value = AcceptQuickNoteHideReply(a);
                        break;
                    case "hideQuickNote":
                        value = manager.HideQuickNoteWindow();
                        break;
                    case "closeQuickNote":
                        value = manager.CloseQuickNoteWindow();
                        break;
                    case "setQuickNoteTopMost":
                        value = manager.SetQuickNoteTopMost(a.GetProperty("topMost").GetBoolean());
                        break;
                    case "configureQuickNote":
                        {
                            string? hk = a.TryGetProperty("hotkey", out var hkProp) ? hkProp.GetString() : null;
                            string? corner = a.TryGetProperty("hotCorner", out var hcProp) ? hcProp.GetString() : null;
                            bool? tray = a.TryGetProperty("trayEnabled", out var trProp) ? trProp.GetBoolean() : null;
                            if (a.TryGetProperty("alwaysOnTop", out var aotProp))
                            {
                                manager.SetQuickNoteTopMost(aotProp.GetBoolean());
                            }
                            value = manager.QuickNoteHost.Configure(hk, corner, tray);
                            break;
                        }
                    case "getQuickNoteInfo":
                        value = new
                        {
                            visible = manager.QuickNoteVisible,
                            topMost = manager.QuickNoteTopMost,
                            hotkey = manager.QuickNoteHost.ActiveHotkey,
                            hotkeyRegistered = manager.QuickNoteHost.HotkeyRegistered,
                            hotCorner = manager.QuickNoteHost.HotCorner,
                            trayVisible = manager.QuickNoteHost.TrayVisible,
                            uriRegistered = QuickNoteHost.IsUriProtocolRegistered(),
                        };
                        break;
                    case "captureBrowserContext":
                        value = QuickNoteHost.CaptureBrowserContext();
                        break;
                    case "readClipboardAttachment":
                        {
                            bool imageOnly = a.TryGetProperty("imageOnly", out var ioProp) && ioProp.GetBoolean();
                            value = QuickNoteHost.ReadClipboardAttachment(imageOnly);
                            break;
                        }
                    case "writeClipboardImage":
                        value = QuickNoteHost.WriteClipboardImage(a.GetProperty("data").GetString() ?? "");
                        break;
                    case "registerUriProtocol":
                        value = QuickNoteHost.RegisterUriProtocol(a.GetProperty("enabled").GetBoolean());
                        break;
                    case "notifyChanged":
                        {
                            string? changedId = a.TryGetProperty("noteId", out var nProp) ? nProp.GetString() : null;
                            manager.BroadcastLibraryChanged(this, changedId);
                            value = true;
                            break;
                        }
                    case "saveWindowState":
                        PersistGeometry(force: true);
                        value = true;
                        break;
                    case "getWindowInfo":
                        value = new
                        {
                            x = Bounds.X,
                            y = Bounds.Y,
                            width = Bounds.Width,
                            height = Bounds.Height,
                            maximized = WindowState == FormWindowState.Maximized,
                            fullscreen = isFullscreen,
                            dpi = DeviceDpi,
                            monitorCount = Screen.AllScreens.Length,
                            windowCount = manager.OpenWindowCount,
                            isSecondary = noteId != null,
                            noteId,
                        };
                        break;
                    case "closeWindow":
                        value = true;
                        BeginInvoke((Action)Close);
                        break;
                    case "closeReply":
                        {
                            bool ok = a.TryGetProperty("ready", out var rp) && rp.ValueKind == JsonValueKind.True;
                            if (updateCloseToken != null)
                            {
                                if (!UpdateCloseAuthorization.Matches(a, updateCloseToken)) { value = false; break; }
                                updateInstallAllowed = UpdateCloseAuthorization.Allows(a, updateCloseToken);
                            }
                            pendingCloseReply?.TrySetResult(ok);
                            value = true;
                            break;
                        }
                    case "quit":
                        value = true;
                        if (arguments.Contains("--qa")) BeginInvoke((Action)(() => manager.CloseAllWindows()));
                        else
                        {
                            closing = true;
                            BeginInvoke((Action)Close);
                        }
                        break;
                    default:
                        throw new NotSupportedException($"Unsupported native operation: {method}");
                }
            }
            catch (Exception ex)
            {
                error = ex.Message;
            }
            if (controller != IntPtr.Zero && !IsDisposed)
            {
                var reply = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(error == null ? new { value } : (object)new { error }));
                Engine.FlutterDesktopMessengerSendResponse(source, handle, reply, (nuint)reply.Length);
            }
        });
    }

    static string SafeName(string name)
    {
        foreach (char c in Path.GetInvalidFileNameChars()) name = name.Replace(c, '_');
        return string.IsNullOrWhiteSpace(name) ? "Note" : Path.GetFileName(name);
    }

    static string GetDownloadsDirectory()
    {
        var folderId = new Guid("374DE290-123F-4565-9164-39C4925E467B");
        if (Engine.SHGetKnownFolderPath(ref folderId, 0, IntPtr.Zero, out var ptr) == 0 && ptr != IntPtr.Zero)
        {
            try
            {
                var known = Marshal.PtrToStringUni(ptr);
                if (!string.IsNullOrWhiteSpace(known)) return known;
            }
            finally
            {
                Marshal.FreeCoTaskMem(ptr);
            }
        }
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
    }

    static string UniqueFilePath(string directory, string fileName)
    {
        string candidate = Path.Combine(directory, fileName);
        if (!File.Exists(candidate)) return candidate;
        string stem = Path.GetFileNameWithoutExtension(fileName);
        string ext = Path.GetExtension(fileName);
        for (int i = 1; i < 10000; i++)
        {
            candidate = Path.Combine(directory, $"{stem} ({i}){ext}");
            if (!File.Exists(candidate)) return candidate;
        }
        return Path.Combine(directory, $"{stem}-{DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()}{ext}");
    }

    bool updateFlushConfirmed, updateInstallAllowed;
    string? updateCloseToken;
    public bool UpdateInstallAllowed => updateFlushConfirmed && updateInstallAllowed;
    public bool PrepareUpdateClose()
    {
        if (IsDisposed || closing || closingRequested || !Enabled || privateAuthentications > 0 || messenger == IntPtr.Zero || controller == IntPtr.Zero) return false;
        closingRequested = true;
        updateFlushConfirmed = false; updateInstallAllowed = false;
        Enabled = false; // no edits can race the flush during a normal exit
        return true;
    }

    public async Task<bool> FlushPreparedUpdateClose(bool requirePrimaryAuthorization)
    {
        if (!closingRequested || IsDisposed || messenger == IntPtr.Zero || controller == IntPtr.Zero) return false;
        var reply = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        pendingCloseReply = reply;
        try
        {
            updateCloseToken = requirePrimaryAuthorization ? Guid.NewGuid().ToString("N") : null;
            var bytes = JsonSerializer.SerializeToUtf8Bytes(new { @event = "closing", updateCloseToken, primaryUpdateWindow = requirePrimaryAuthorization });
            if (!Engine.FlutterDesktopMessengerSend(messenger, "folio/native", bytes, (nuint)bytes.Length)) return false;
            await Task.WhenAny(reply.Task, Task.Delay(15000));
            return updateFlushConfirmed = reply.Task.IsCompletedSuccessfully && reply.Task.Result;
        }
        finally { pendingCloseReply = null; updateCloseToken = null; }
    }

    public void AbortPreparedUpdateClose()
    {
        if (IsDisposed) return;
        closingRequested = false;
        updateFlushConfirmed = false; updateInstallAllowed = false; updateCloseToken = null;
        Enabled = true;
        SendHostEvent("{\"event\":\"updateCloseAborted\"}");
    }

    public void CloseAfterConfirmedUpdateFlush()
    {
        if (!updateFlushConfirmed || !closingRequested || IsDisposed) throw new InvalidOperationException("Unsafe close refused");
        closing = true;
        Close();
    }

    async void ClosingAsync(object? sender, FormClosingEventArgs e)
    {
        PersistGeometry();
        if (closing) return;
        if (manager.UpdateExitInProgress || manager.ShouldBeginSafeUpdateExit(this))
        {
            e.Cancel = true;
            manager.BeginSafeUpdateExit();
            return;
        }
        // Floating Quick Note hides smoothly when closed via X unless the app is exiting.
        if (isQuickNote && !arguments.Contains("--secondary-qa"))
        {
            e.Cancel = true;
            await RequestQuickNoteHideAsync();
            return;
        }
        if (messenger == IntPtr.Zero || controller == IntPtr.Zero)
        {
            closing = true;
            return;
        }
        e.Cancel = true;
        if (closingRequested) return;
        closingRequested = true;
        // Ask Dart to finish its local save queue before terminating the engine.
        var reply = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        pendingCloseReply = reply;
        var bytes = Encoding.UTF8.GetBytes("{\"event\":\"closing\"}");
        bool sent = Engine.FlutterDesktopMessengerSend(messenger, "folio/native", bytes, (nuint)bytes.Length);
        if (!sent)
        {
            pendingCloseReply = null;
            closing = true;
            Close();
            return;
        }
        await Task.WhenAny(reply.Task, Task.Delay(15000));
        pendingCloseReply = null;
        if (!reply.Task.IsCompletedSuccessfully || !reply.Task.Result)
        {
            var choice = MessageBox.Show(
                this,
                "Some local changes could not be saved. Close anyway?",
                "Notes",
                MessageBoxButtons.YesNo,
                MessageBoxIcon.Warning);
            if (choice != DialogResult.Yes)
            {
                closingRequested = false;
                return;
            }
        }
        closing = true;
        Close();
    }

    protected override void OnActivated(EventArgs e)
    {
        base.OnActivated(e);
        voiceAudio?.Resume();
    }

    protected override async void OnDeactivate(EventArgs e)
    {
        base.OnDeactivate(e);
        try { if (voiceAudio != null) await voiceAudio.Suspend(); }
        catch { /* The voice service already stopped or the window closed. */ }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) { asrDecode.Dispose(); voiceAudio.Dispose(); }
        StopQuickNoteAnimation();
        redraw.Stop();
        redraw.Dispose();
        fileDrop?.Dispose();
        fileDrop = null;
        var old = controller;
        controller = IntPtr.Zero;
        if (old != IntPtr.Zero) Engine.FlutterDesktopViewControllerDestroy(old);
        if (disposing) windowIcon?.Dispose();
        base.Dispose(disposing);
    }
}

internal static class Engine
{
    const string Dll = "flutter_windows.dll";
    [StructLayout(LayoutKind.Sequential)] internal struct Properties { public IntPtr assets_path, icu_data_path, aot_library_path, dart_entrypoint; public int dart_entrypoint_argc; public IntPtr dart_entrypoint_argv; public int gpu_preference, ui_thread_policy, accessibility_mode; }
    [StructLayout(LayoutKind.Sequential)] internal struct Message { public nuint struct_size; public IntPtr channel, message; public nuint message_size; public IntPtr response_handle; }
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] internal delegate void MessageCallback(IntPtr messenger, IntPtr message, IntPtr userdata);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] internal delegate void ReplyCallback(IntPtr data, nuint size, IntPtr userdata);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr FlutterDesktopEngineCreate(ref Properties p);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr FlutterDesktopViewControllerCreate(int w, int h, IntPtr engine);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] internal static extern void FlutterDesktopViewControllerDestroy(IntPtr controller);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr FlutterDesktopViewControllerGetView(IntPtr controller);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr FlutterDesktopViewGetHWND(IntPtr view);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] internal static extern void FlutterDesktopViewControllerForceRedraw(IntPtr controller);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)][return: MarshalAs(UnmanagedType.I1)] internal static extern bool FlutterDesktopViewControllerHandleTopLevelWindowProc(IntPtr controller, IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp, out IntPtr result);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr FlutterDesktopEngineGetMessenger(IntPtr engine);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] internal static extern void FlutterDesktopMessengerSetCallback(IntPtr messenger, [MarshalAs(UnmanagedType.LPUTF8Str)] string channel, MessageCallback callback, IntPtr userdata);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] internal static extern void FlutterDesktopMessengerSendResponse(IntPtr messenger, IntPtr handle, byte[] data, nuint size);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] internal static extern bool FlutterDesktopMessengerSend(IntPtr messenger, [MarshalAs(UnmanagedType.LPUTF8Str)] string channel, byte[] data, nuint size);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] internal static extern bool FlutterDesktopMessengerSendWithReply(IntPtr messenger, [MarshalAs(UnmanagedType.LPUTF8Str)] string channel, byte[] data, nuint size, ReplyCallback callback, IntPtr userdata);
    [DllImport("user32.dll")] internal static extern IntPtr SetParent(IntPtr child, IntPtr parent);
    [DllImport("user32.dll")] internal static extern bool MoveWindow(IntPtr hwnd, int x, int y, int w, int h, bool redraw);
    [DllImport("user32.dll")] internal static extern IntPtr SetFocus(IntPtr hwnd);
    [DllImport("user32.dll")] internal static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int w, int h, uint flags);
    [DllImport("dwmapi.dll")] internal static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
    [DllImport("shell32.dll")] internal static extern int SHGetKnownFolderPath(ref Guid rfid, uint dwFlags, IntPtr hToken, out IntPtr ppszPath);
}

/// Pins taskbar relaunch identity directly to MANGOnotes.exe (and its icon)
/// instead of the embedded runtime\dotnet.exe child host.
internal static class TaskbarIdentity
{
    internal const string AppUserModelId = "MANGOnotes.App";
    internal const string TaskbarIconFileName = "MANGOnotes-taskbar-outline-v1.ico";
    static readonly Guid AppUserModelFmtId = new("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");
    static readonly Guid IidPropertyStore = new("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");

    static readonly PropertyKey PkeyRelaunchCommand = new() { fmtid = AppUserModelFmtId, pid = 2 };
    static readonly PropertyKey PkeyRelaunchIcon = new() { fmtid = AppUserModelFmtId, pid = 3 };
    static readonly PropertyKey PkeyRelaunchDisplayName = new() { fmtid = AppUserModelFmtId, pid = 4 };
    static readonly PropertyKey PkeyAppUserModelId = new() { fmtid = AppUserModelFmtId, pid = 5 };

    [StructLayout(LayoutKind.Sequential)]
    struct PropertyKey
    {
        public Guid fmtid;
        public uint pid;
    }

    [StructLayout(LayoutKind.Explicit)]
    struct PropVariant
    {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(2)] public ushort wReserved1;
        [FieldOffset(4)] public ushort wReserved2;
        [FieldOffset(6)] public ushort wReserved3;
        [FieldOffset(8)] public IntPtr pwszVal;
        [FieldOffset(16)] public IntPtr pad;
    }

    [ComImport]
    [Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint cProps);
        [PreserveSig] int GetAt(uint iProp, out PropertyKey pkey);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant pv);
        [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant pv);
        [PreserveSig] int Commit();
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SetCurrentProcessExplicitAppUserModelID(string appId);

    [DllImport("shell32.dll")]
    static extern int SHGetPropertyStoreForWindow(
        IntPtr hwnd,
        ref Guid riid,
        [MarshalAs(UnmanagedType.Interface)] out IPropertyStore? propertyStore);

    [DllImport("ole32.dll")]
    static extern int PropVariantClear(ref PropVariant pvar);

    internal static void SetProcessAppId()
    {
        try { SetCurrentProcessExplicitAppUserModelID(AppUserModelId); }
        catch { }
    }

    static void SetStringProp(IPropertyStore store, PropertyKey key, string? value)
    {
        var pv = new PropVariant();
        if (value != null)
        {
            pv.vt = 31; // VT_LPWSTR
            pv.pwszVal = Marshal.StringToCoTaskMemUni(value);
        }
        try
        {
            store.SetValue(ref key, ref pv);
        }
        finally
        {
            PropVariantClear(ref pv);
        }
    }

    internal static void ApplyWindowProperties(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return;
        IPropertyStore? store = null;
        try
        {
            var iid = IidPropertyStore;
            if (SHGetPropertyStoreForWindow(hwnd, ref iid, out store) != 0 || store == null) return;

            var presentationRoot = SetupLayout.PresentationRoot(AppContext.BaseDirectory);
            var exePath = Path.Combine(presentationRoot, "MANGOnotes.exe");
            SetStringProp(store, PkeyAppUserModelId, AppUserModelId);
            SetStringProp(store, PkeyRelaunchDisplayName, "MANGOnotes");
            if (File.Exists(exePath))
            {
                SetStringProp(store, PkeyRelaunchCommand, $"\"{exePath}\"");
                // Use the documented direct .ico resource form, independent of
                // cached EXE icons from older installed or pinned versions.
                // The fallback preserves older/non-packaged development builds.
                var iconPath = Path.Combine(presentationRoot, TaskbarIconFileName);
                SetStringProp(store, PkeyRelaunchIcon,
                    File.Exists(iconPath) ? $"{iconPath},0" : $"{exePath},0");
            }
            store.Commit();
        }
        catch { }
        finally
        {
            if (store != null) Marshal.ReleaseComObject(store);
        }
    }

    internal static void ClearWindowProperties(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return;
        IPropertyStore? store = null;
        try
        {
            var iid = IidPropertyStore;
            if (SHGetPropertyStoreForWindow(hwnd, ref iid, out store) != 0 || store == null) return;
            SetStringProp(store, PkeyAppUserModelId, null);
            SetStringProp(store, PkeyRelaunchCommand, null);
            SetStringProp(store, PkeyRelaunchDisplayName, null);
            SetStringProp(store, PkeyRelaunchIcon, null);
            store.Commit();
        }
        catch { }
        finally
        {
            if (store != null) Marshal.ReleaseComObject(store);
        }
    }
}
