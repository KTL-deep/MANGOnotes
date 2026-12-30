using System.Text.Json;

namespace Folio;

/// <summary>
/// Coordinates the main Folio window, floating Quick Note window, secondary note windows,
/// system tray, global hotkey, and live cross-window sync inside one ApplicationContext.
/// </summary>
internal sealed class WindowManager : ApplicationContext
{
    readonly string[] baseArguments;
    readonly bool isCapture;
    readonly bool isQa;
    readonly string dataDirectory;
    readonly bool isPortable;
    readonly WindowStateStore stateStore;
    readonly QuickNoteHost quickNoteHost;
    readonly UpdateCoordinator updater;
    bool updateExitInProgress, updateExitApproved;
    readonly List<FlutterWindow> windows = new();
    readonly Dictionary<string, FlutterWindow> noteWindows = new();
    FlutterWindow? mainWindow;
    FlutterWindow? quickNoteWindow;
    bool quickNoteAlwaysOnTop = true;
    bool exiting;

    public WindowStateStore StateStore => stateStore;
    public UpdateCoordinator Updater => updater;
    public bool UpdateExitInProgress => updateExitInProgress;
    public QuickNoteHost QuickNoteHost => quickNoteHost;
    public string DataDirectory => dataDirectory;
    public bool IsPortable => isPortable;
    public int OpenWindowCount => windows.Count;
    public bool QuickNoteVisible => quickNoteWindow?.QuickNotePresented == true;
    public bool QuickNoteTopMost => quickNoteAlwaysOnTop;
    public IReadOnlyCollection<string> OpenNoteIds => noteWindows.Keys;

    public WindowManager(string[] args)
    {
        baseArguments = args;
        isCapture = args.Contains("--screenshot");
        isQa = args.Contains("--qa");
        (dataDirectory, isPortable) = ResolveDataDirectory(args);
        updater = new UpdateCoordinator(AppContext.BaseDirectory, dataDirectory, isPortable, isCapture || isQa || args.Contains("--secondary-qa"));
        stateStore = new WindowStateStore(dataDirectory);
        quickNoteHost = new QuickNoteHost(this, headless: isCapture || isQa);

        int uriArg = Array.IndexOf(args, "--uri");
        string? launchUri = uriArg >= 0 && uriArg + 1 < args.Length ? args[uriArg + 1] : null;

        int noteArg = Array.IndexOf(args, "--note");
        if (launchUri != null && launchUri.StartsWith("folio://quick-note", StringComparison.OrdinalIgnoreCase))
        {
            OpenQuickNoteWindow(launchUri: launchUri);
        }
        else if (args.Contains("--quick-note"))
        {
            OpenQuickNoteWindow();
        }
        else if (noteArg >= 0 && noteArg + 1 < args.Length)
        {
            OpenNoteWindow(args[noteArg + 1], null, showImmediately: true);
        }
        else
        {
            OpenMainWindow();
            if (launchUri != null && mainWindow != null)
            {
                mainWindow.SendHostEvent(JsonSerializer.Serialize(new { @event = "uri", uri = launchUri }));
            }
        }
    }

    static (string Dir, bool Portable) ResolveDataDirectory(string[] args)
    {
        int dataIdx = Array.IndexOf(args, "--data-dir");
        if (dataIdx >= 0 && dataIdx + 1 < args.Length)
        {
            return (Path.GetFullPath(args[dataIdx + 1]), args.Contains("--portable"));
        }
        int shotIdx = Array.IndexOf(args, "--screenshot");
        if (shotIdx >= 0 && shotIdx + 1 < args.Length)
        {
            var parent = Path.GetDirectoryName(Path.GetFullPath(args[shotIdx + 1])) ?? Path.GetTempPath();
            return (Path.Combine(parent, "screenshot-library"), false);
        }
        bool portableMarker = args.Contains("--portable") ||
            File.Exists(Path.Combine(AppContext.BaseDirectory, "portable.mode"));
        if (portableMarker)
        {
            return (Path.Combine(AppContext.BaseDirectory, "portable-data"), true);
        }
        return (Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "Folio"), false);
    }

    public FlutterWindow OpenMainWindow()
    {
        if (updateExitInProgress) throw new InvalidOperationException("Update shutdown in progress");
        if (mainWindow != null && !mainWindow.IsDisposed)
        {
            RestoreAndFocus(mainWindow);
            return mainWindow;
        }
        var win = new FlutterWindow(this, baseArguments, noteId: null, initialTitle: "Notes", isQuickNote: false);
        mainWindow = win;
        TrackWindow(win);
        win.Show();
        return win;
    }

    public FlutterWindow OpenQuickNoteWindow(bool? forceNew = null, bool captureClipboard = false, string? launchUri = null)
    {
        if (updateExitInProgress) throw new InvalidOperationException("Update shutdown in progress");
        if (quickNoteWindow != null && !quickNoteWindow.IsDisposed)
        {
            quickNoteWindow.TopMost = quickNoteAlwaysOnTop;
            quickNoteWindow.AnimateQuickNoteShow();
            quickNoteWindow.SendHostEvent(JsonSerializer.Serialize(new
            {
                @event = "quickNoteActivate",
                forceNew = forceNew == true,
                captureClipboard,
                uri = launchUri,
            }));
            return quickNoteWindow;
        }

        var childArgs = BuildChildArgs("--quick-note", null);
        if (!string.IsNullOrEmpty(launchUri))
        {
            childArgs = childArgs.Concat(new[] { "--uri", launchUri }).ToArray();
        }
        var win = new FlutterWindow(this, childArgs, noteId: null, initialTitle: "Quick Note", isQuickNote: true);
        win.TopMost = quickNoteAlwaysOnTop;
        quickNoteWindow = win;
        TrackWindow(win);
        win.AnimateQuickNoteShow();
        if (captureClipboard)
        {
            win.SendHostEvent(JsonSerializer.Serialize(new
            {
                @event = "quickNoteActivate",
                forceNew = forceNew == true,
                captureClipboard = true,
            }));
        }
        return win;
    }

    public bool HideQuickNoteWindow()
    {
        if (quickNoteWindow != null && !quickNoteWindow.IsDisposed)
        {
            quickNoteWindow.AnimateQuickNoteHide();
            return true;
        }
        return false;
    }

    public async void ToggleQuickNoteWindow() => await ToggleQuickNoteWindowAsync();

    public async Task<bool> ToggleQuickNoteWindowAsync()
    {
        if (updateExitInProgress) return false;
        var current = quickNoteWindow;
        if (current != null && !current.IsDisposed)
        {
            if (current.QuickNoteHidePending) return false;
            if (current.QuickNotePresented)
                return await current.RequestQuickNoteHideAsync();
            // Reuse the live editor and its selection, including minimized
            // windows that may still have unsaved edits.
            current.AnimateQuickNoteShow();
            return true;
        }
        OpenQuickNoteWindow();
        return true;
    }

    public bool MinimizeQuickNoteForQa()
    {
        if (!isQa || quickNoteWindow == null || quickNoteWindow.IsDisposed ||
            quickNoteWindow.QuickNoteHidePending) return false;
        quickNoteWindow.WindowState = FormWindowState.Minimized;
        return true;
    }

    public bool SetQuickNoteTopMost(bool topMost)
    {
        quickNoteAlwaysOnTop = topMost;
        if (quickNoteWindow != null && !quickNoteWindow.IsDisposed)
        {
            quickNoteWindow.TopMost = topMost;
        }
        return quickNoteAlwaysOnTop;
    }

    public FlutterWindow OpenNoteWindow(string noteId, string? title, bool showImmediately = true)
    {
        if (updateExitInProgress) throw new InvalidOperationException("Update shutdown in progress");
        if (noteWindows.TryGetValue(noteId, out var existing) && !existing.IsDisposed)
        {
            RestoreAndFocus(existing);
            return existing;
        }

        var childArgs = BuildChildArgs("--note", noteId);
        string windowTitle = string.IsNullOrWhiteSpace(title) ? "Notes" : title;
        var win = new FlutterWindow(this, childArgs, noteId: noteId, initialTitle: windowTitle, isQuickNote: false);
        noteWindows[noteId] = win;
        TrackWindow(win);
        if (showImmediately) win.Show();
        return win;
    }

    string[] BuildChildArgs(string modeFlag, string? modeValue)
    {
        var list = new List<string>();
        for (int i = 0; i < baseArguments.Length; i++)
        {
            var arg = baseArguments[i];
            if (arg is "--screenshot" or "--note" or "--uri")
            {
                i++; // skip value
                continue;
            }
            if (arg is "--qa" or "--quick-note") continue;
            if (arg == "--bundle")
            {
                // Always use production app bundle for child windows when QA runs with qa bundle
                i++;
                continue;
            }
            list.Add(arg);
        }
        list.Add(modeFlag);
        if (modeValue != null) list.Add(modeValue);
        if (isQa) list.Add("--secondary-qa");
        return list.ToArray();
    }

    void TrackWindow(FlutterWindow win)
    {
        windows.Add(win);
        win.FormClosed += (_, _) =>
        {
            windows.Remove(win);
            if (win.NoteId != null && noteWindows.TryGetValue(win.NoteId, out var mapped) && mapped == win)
            {
                noteWindows.Remove(win.NoteId);
            }
            if (mainWindow == win) mainWindow = null;
            if (quickNoteWindow == win) quickNoteWindow = null;
            // Exit when main & secondary windows are all closed (ignore hidden warm QuickNote if exiting).
            bool anyRealOpen = windows.Any(w => !w.IsQuickNote || w.Visible);
            if (exiting || !anyRealOpen)
            {
                if (!exiting)
                {
                    exiting = true;
                    foreach (var w in windows.ToArray())
                    {
                        if (!w.IsDisposed) w.ForceClose();
                    }
                }
                if (windows.Count == 0)
                {
                    quickNoteHost.Dispose();
                    if (updateExitApproved) updater.LaunchAfterFlushedExit();
                    ExitThread();
                }
            }
        };
    }

    public void FocusMainWindow(string? openNoteId = null)
    {
        if (updateExitInProgress) return;
        var win = OpenMainWindow();
        if (!string.IsNullOrEmpty(openNoteId))
        {
            win.SendHostEvent(JsonSerializer.Serialize(new { @event = "openNote", noteId = openNoteId }));
        }
    }

    public bool CloseNoteWindow(string noteId)
    {
        if (noteWindows.TryGetValue(noteId, out var win) && !win.IsDisposed)
        {
            win.ForceClose();
            return true;
        }
        return false;
    }

    public bool CloseQuickNoteWindow()
    {
        if (quickNoteWindow != null && !quickNoteWindow.IsDisposed)
        {
            quickNoteWindow.ForceClose();
            return true;
        }
        return false;
    }

    public void CloseAllWindows()
    {
        exiting = true;
        foreach (var win in windows.ToArray())
        {
            if (!win.IsDisposed) win.ForceClose();
        }
        if (windows.Count == 0)
        {
            quickNoteHost.Dispose();
            ExitThread();
        }
    }

    public bool ShouldBeginSafeUpdateExit(FlutterWindow requested) => updater.HasReady && !requested.IsQuickNote &&
        windows.All(w => w == requested || (w.IsQuickNote && !w.Visible));

    public void BeginSafeUpdateExit()
    {
        if (updateExitInProgress || !updater.HasReady) return;
        _ = SafeUpdateExitAsync();
    }

    async Task SafeUpdateExitAsync()
    {
        updateExitInProgress = true;
        var snapshot = windows.ToArray();
        var prepared = new List<FlutterWindow>();
        bool ready = false;
        try
        {
            if (VoiceAudio.AnyUnfinishedCapture) return;
            foreach (var window in snapshot)
            {
                if (!window.PrepareUpdateClose()) return;
                prepared.Add(window);
            }
            // Every window, including hidden warm Quick Note, must independently
            // confirm its local save queue. Do not close a failed/timed-out one.
            var primary = mainWindow;
            foreach (var window in prepared)
                if (!await window.FlushPreparedUpdateClose(window == primary && snapshot.Length == 1)) return;
            if (VoiceAudio.AnyUnfinishedCapture || !windows.SequenceEqual(snapshot)) return;
            ready = true;
            updateExitApproved = snapshot.Length == 1 && primary != null && primary.UpdateInstallAllowed && updater.HasReady;
            if (!updateExitApproved) updater.Cancel();
            exiting = true;
            foreach (var window in prepared) window.CloseAfterConfirmedUpdateFlush();
        }
        catch { ready = false; updateExitApproved = false; exiting = false; }
        finally
        {
            if (!ready)
            {
                updater.Cancel();
                foreach (var window in prepared) window.AbortPreparedUpdateClose();
                updateExitInProgress = false;
                MessageBox.Show("Automatic update deferred: all notes could not be safely closed. Nothing was installed.", "MANGOnotes", MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
        }
    }

    public void ExitApplication()
    {
        if (updateExitInProgress) return;
        if (updater.HasReady) BeginSafeUpdateExit();
        else CloseAllWindows();
    }

    public void BroadcastLibraryChanged(FlutterWindow source, string? noteId)
    {
        string payload = JsonSerializer.Serialize(new { @event = "reload", noteId });
        foreach (var win in windows.ToArray())
        {
            if (win != source && !win.IsDisposed)
            {
                win.SendHostEvent(payload);
            }
        }
    }

    static void RestoreAndFocus(Form form)
    {
        if (form.WindowState == FormWindowState.Minimized)
        {
            form.WindowState = FormWindowState.Normal;
        }
        form.Show();
        form.Activate();
        form.BringToFront();
    }
}
