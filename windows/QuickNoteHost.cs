using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Net;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace Folio;

/// <summary>
/// Manages Windows system tray icon, global hotkey (RegisterHotKey),
/// optional hot-corner trigger, URL/URI launching, OpenGraph preview fetching,
/// clipboard image/file capture, browser context capture, and per-user folio:// URI registration.
/// </summary>
internal sealed class QuickNoteHost : IDisposable
{
    const int WmHotkey = 0x0312;
    const int HotkeyId = 0x464F; // 'FO'
    const uint ModAlt = 0x0001;
    const uint ModControl = 0x0002;
    const uint ModShift = 0x0004;
    const uint ModWin = 0x0008;
    const uint ModNoRepeat = 0x4000;

    static readonly HttpClient PreviewHttp = new(new HttpClientHandler
    {
        AllowAutoRedirect = true,
        AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate,
    })
    {
        Timeout = TimeSpan.FromSeconds(3.5),
    };

    readonly WindowManager manager;
    readonly bool headless;
    readonly HotkeySink sink;
    readonly System.Windows.Forms.Timer cornerTimer;
    NotifyIcon? trayIcon;
    Icon? generatedIcon;
    bool hotkeyRegistered;
    string activeHotkey = "Ctrl+Alt+Q";
    string hotCorner = "off"; // off | bottomRight | bottomLeft | topRight | topLeft
    DateTime? cornerEnteredAt;
    bool cornerFired;

    public string ActiveHotkey => activeHotkey;
    public string HotCorner => hotCorner;
    public bool HotkeyRegistered => hotkeyRegistered;
    public bool TrayVisible => trayIcon?.Visible == true;

    public QuickNoteHost(WindowManager manager, bool headless)
    {
        this.manager = manager;
        this.headless = headless;
        sink = new HotkeySink(OnHotkeyPressed);
        cornerTimer = new System.Windows.Forms.Timer { Interval = 220 };
        cornerTimer.Tick += (_, _) => CheckHotCorner();

        if (!headless)
        {
            InitTray();
            RegisterHotkeyString(activeHotkey);
        }
    }

    void InitTray()
    {
        generatedIcon = CreateTrayIcon();
        var menu = new ContextMenuStrip();
        menu.Items.Add("Quick Note", null, (_, _) => manager.ToggleQuickNoteWindow());
        menu.Items.Add("Open Notes", null, (_, _) => manager.FocusMainWindow());
        menu.Items.Add("Capture Link / Selection", null, (_, _) => { if (!manager.UpdateExitInProgress) manager.OpenQuickNoteWindow(captureClipboard: true); });
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Exit", null, (_, _) => manager.ExitApplication());

        trayIcon = new NotifyIcon
        {
            Icon = generatedIcon,
            Text = "Notes",
            ContextMenuStrip = menu,
            Visible = true,
        };
        trayIcon.MouseClick += (_, e) =>
        {
            if (e.Button == MouseButtons.Left) manager.ToggleQuickNoteWindow();
        };
        trayIcon.DoubleClick += (_, _) => manager.FocusMainWindow();
    }

    static Icon CreateTrayIcon()
    {
        var embedded = Program.LoadAppIcon(SystemInformation.SmallIconSize);
        if (embedded != null) return embedded;
        using var bmp = new Bitmap(32, 32, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.Clear(Color.Transparent);
        using var bg = new SolidBrush(Color.FromArgb(242, 169, 34));
        using var path = RoundedRect(new Rectangle(2, 2, 28, 28), 7);
        g.FillPath(bg, path);
        using var page = new SolidBrush(Color.FromArgb(255, 252, 245));
        using var pagePath = RoundedRect(new Rectangle(7, 6, 18, 20), 3);
        g.FillPath(page, pagePath);
        using var linePen = new Pen(Color.FromArgb(180, 128, 30), 2f);
        g.DrawLine(linePen, 10, 12, 22, 12);
        g.DrawLine(linePen, 10, 17, 22, 17);
        g.DrawLine(linePen, 10, 22, 18, 22);
        IntPtr hIcon = bmp.GetHicon();
        try
        {
            using var tmp = Icon.FromHandle(hIcon);
            return (Icon)tmp.Clone();
        }
        finally
        {
            DestroyIcon(hIcon);
        }
    }

    static GraphicsPath RoundedRect(Rectangle r, int radius)
    {
        int d = radius * 2;
        var p = new GraphicsPath();
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    public bool Configure(string? hotkey, string? corner, bool? trayEnabled)
    {
        if (corner != null)
        {
            hotCorner = corner is "bottomRight" or "bottomLeft" or "topRight" or "topLeft"
                ? corner
                : "off";
            if (!headless)
            {
                if (hotCorner == "off") cornerTimer.Stop();
                else cornerTimer.Start();
            }
        }
        if (trayEnabled.HasValue && trayIcon != null)
        {
            trayIcon.Visible = trayEnabled.Value;
        }
        if (!string.IsNullOrWhiteSpace(hotkey))
        {
            activeHotkey = hotkey.Trim();
            if (!headless) return RegisterHotkeyString(activeHotkey);
        }
        return true;
    }

    bool RegisterHotkeyString(string spec)
    {
        if (hotkeyRegistered)
        {
            UnregisterHotKey(sink.Handle, HotkeyId);
            hotkeyRegistered = false;
        }
        if (string.Equals(spec, "off", StringComparison.OrdinalIgnoreCase)) return true;

        uint mods = ModNoRepeat;
        Keys key = Keys.None;
        foreach (var rawPart in spec.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            switch (rawPart.ToLowerInvariant())
            {
                case "ctrl":
                case "control":
                    mods |= ModControl;
                    break;
                case "alt":
                    mods |= ModAlt;
                    break;
                case "shift":
                    mods |= ModShift;
                    break;
                case "win":
                case "meta":
                    mods |= ModWin;
                    break;
                default:
                    if (rawPart.Length == 1 && char.IsDigit(rawPart[0]))
                    {
                        key = (Keys)((int)Keys.D0 + (rawPart[0] - '0'));
                    }
                    else if (rawPart == "\\") key = Keys.Oem5;
                    else if (rawPart == ",") key = Keys.Oemcomma;
                    else if (rawPart == ".") key = Keys.OemPeriod;
                    else if (rawPart == "/") key = Keys.OemQuestion;
                    else if (rawPart == "-") key = Keys.OemMinus;
                    else if (rawPart == "=") key = Keys.Oemplus;
                    else if (rawPart == "[") key = Keys.OemOpenBrackets;
                    else if (rawPart == "]") key = Keys.Oem6;
                    else if (rawPart == ";") key = Keys.Oem1;
                    else if (rawPart == "'") key = Keys.Oem7;
                    else if (rawPart == "`") key = Keys.Oemtilde;
                    else if (Enum.TryParse<Keys>(rawPart, ignoreCase: true, out var parsed))
                    {
                        key = parsed;
                    }
                    break;
            }
        }
        if (key == Keys.None || (mods & (ModControl | ModAlt | ModShift | ModWin)) == 0)
        {
            return false;
        }
        hotkeyRegistered = RegisterHotKey(sink.Handle, HotkeyId, mods, (uint)key);
        return hotkeyRegistered;
    }

    void OnHotkeyPressed()
    {
        manager.ToggleQuickNoteWindow();
    }

    void CheckHotCorner()
    {
        if (hotCorner == "off" || manager.UpdateExitInProgress) return;
        var screen = Screen.PrimaryScreen;
        if (screen == null) return;
        var b = screen.Bounds;
        var pt = Cursor.Position;
        const int margin = 8;
        bool inCorner = hotCorner switch
        {
            "bottomRight" => pt.X >= b.Right - margin && pt.Y >= b.Bottom - margin,
            "bottomLeft" => pt.X <= b.Left + margin && pt.Y >= b.Bottom - margin,
            "topRight" => pt.X >= b.Right - margin && pt.Y <= b.Top + margin,
            "topLeft" => pt.X <= b.Left + margin && pt.Y <= b.Top + margin,
            _ => false,
        };
        if (!inCorner)
        {
            cornerEnteredAt = null;
            cornerFired = false;
            return;
        }
        if (cornerFired) return;
        cornerEnteredAt ??= DateTime.UtcNow;
        if ((DateTime.UtcNow - cornerEnteredAt.Value).TotalMilliseconds >= 420)
        {
            cornerFired = true;
            manager.OpenQuickNoteWindow();
        }
    }

    /// <summary>Opens a validated web URL or application URI via the Windows shell.</summary>
    public static bool OpenUrl(string rawUrl)
    {
        if (string.IsNullOrWhiteSpace(rawUrl)) return false;
        if (!Uri.TryCreate(rawUrl.Trim(), UriKind.Absolute, out var uri)) return false;
        string scheme = uri.Scheme.ToLowerInvariant();
        if (scheme is "javascript" or "vbscript" or "data") return false;
        if (scheme == "file")
        {
            string ext = Path.GetExtension(uri.LocalPath).ToLowerInvariant();
            if (ext is ".exe" or ".bat" or ".cmd" or ".ps1" or ".vbs" or ".msi" or ".scr")
            {
                throw new InvalidOperationException("Executable file URIs are blocked for safety.");
            }
        }
        Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
        return true;
    }

    /// <summary>Fetches OpenGraph / HTML title & description for http(s) preview cards with offline fallback.</summary>
    public static async Task<object> FetchLinkPreviewAsync(string rawUrl)
    {
        if (!Uri.TryCreate(rawUrl.Trim(), UriKind.Absolute, out var uri) ||
            (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps))
        {
            return new { url = rawUrl, host = rawUrl, title = rawUrl, description = "" };
        }
        string host = uri.Host;
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, uri);
            req.Headers.UserAgent.ParseAdd("FolioNotes/1.0 (+Windows)");
            using var resp = await PreviewHttp.SendAsync(req, HttpCompletionOption.ResponseHeadersRead);
            if (!resp.IsSuccessStatusCode)
            {
                return new { url = uri.AbsoluteUri, host, title = host, description = "" };
            }
            var mediaType = resp.Content.Headers.ContentType?.MediaType ?? "";
            if (!mediaType.Contains("html", StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(mediaType))
            {
                return new { url = uri.AbsoluteUri, host, title = host, description = mediaType };
            }
            using var stream = await resp.Content.ReadAsStreamAsync();
            var buf = new byte[128 * 1024];
            int total = 0;
            while (total < buf.Length)
            {
                int read = await stream.ReadAsync(buf, total, buf.Length - total);
                if (read <= 0) break;
                total += read;
            }
            string html = Encoding.UTF8.GetString(buf, 0, total);
            string title = ExtractMeta(html, "og:title")
                ?? ExtractMeta(html, "twitter:title")
                ?? ExtractHtmlTitle(html)
                ?? host;
            string desc = ExtractMeta(html, "og:description")
                ?? ExtractMeta(html, "description")
                ?? "";
            return new
            {
                url = uri.AbsoluteUri,
                host,
                title = WebUtility.HtmlDecode(title).Trim(),
                description = WebUtility.HtmlDecode(desc).Trim(),
            };
        }
        catch
        {
            // Offline or unreachable: gracefully return clean host-based card metadata.
            return new { url = uri.AbsoluteUri, host, title = host, description = "" };
        }
    }

    static string? ExtractMeta(string html, string name)
    {
        var pattern = $@"<meta\s+[^>]*(?:property|name)\s*=\s*[""']{Regex.Escape(name)}[""'][^>]*content\s*=\s*[""']([^""']+)[""']";
        var m = Regex.Match(html, pattern, RegexOptions.IgnoreCase | RegexOptions.Singleline);
        if (m.Success) return m.Groups[1].Value;
        var rev = $@"<meta\s+[^>]*content\s*=\s*[""']([^""']+)[""'][^>]*(?:property|name)\s*=\s*[""']{Regex.Escape(name)}[""']";
        m = Regex.Match(html, rev, RegexOptions.IgnoreCase | RegexOptions.Singleline);
        return m.Success ? m.Groups[1].Value : null;
    }

    static string? ExtractHtmlTitle(string html)
    {
        var m = Regex.Match(html, @"<title[^>]*>(.*?)</title>", RegexOptions.IgnoreCase | RegexOptions.Singleline);
        return m.Success ? Regex.Replace(m.Groups[1].Value, @"\s+", " ").Trim() : null;
    }

    /// <summary>Captures active browser/app window title plus URL & selected text from Windows clipboard.</summary>
    public static object CaptureBrowserContext()
    {
        string windowTitle = "";
        try
        {
            IntPtr fg = GetForegroundWindow();
            if (fg != IntPtr.Zero)
            {
                var sb = new StringBuilder(512);
                if (GetWindowText(fg, sb, sb.Capacity) > 0) windowTitle = sb.ToString();
            }
        }
        catch { }

        string clipText = "";
        string? clipHtml = null;
        string? detectedUrl = null;
        try
        {
            if (Clipboard.ContainsText(TextDataFormat.UnicodeText))
            {
                clipText = Clipboard.GetText(TextDataFormat.UnicodeText);
            }
            if (Clipboard.ContainsText(TextDataFormat.Html))
            {
                clipHtml = Clipboard.GetText(TextDataFormat.Html);
            }
            if (!string.IsNullOrEmpty(clipHtml))
            {
                var srcMatch = Regex.Match(clipHtml, @"SourceURL:(\S+)", RegexOptions.IgnoreCase);
                if (srcMatch.Success) detectedUrl = srcMatch.Groups[1].Value.Trim();
            }
            if (string.IsNullOrEmpty(detectedUrl))
            {
                var urlMatch = Regex.Match(clipText, @"https?://[^\s<>""']+", RegexOptions.IgnoreCase);
                if (urlMatch.Success) detectedUrl = urlMatch.Value.TrimEnd('.', ',', ';', ')');
            }
        }
        catch { }

        return new
        {
            sourceWindow = windowTitle,
            url = detectedUrl ?? "",
            text = clipText,
        };
    }

    /// <summary>Reads an image or file from the Windows clipboard for quick pasting into notes.</summary>
    public static object? ReadClipboardAttachment(bool imageOnly = false)
    {
        try
        {
            if (Clipboard.ContainsImage())
            {
                using var img = Clipboard.GetImage();
                if (img != null)
                {
                    using var ms = new MemoryStream();
                    img.Save(ms, ImageFormat.Png);
                    string name = $"clipboard-{DateTime.Now:yyyyMMdd-HHmmss}.png";
                    return new { name, data = Convert.ToBase64String(ms.ToArray()) };
                }
            }
            if (!imageOnly && Clipboard.ContainsFileDropList())
            {
                var files = Clipboard.GetFileDropList();
                if (files.Count > 0 && !string.IsNullOrEmpty(files[0]) && File.Exists(files[0]))
                {
                    var info = new FileInfo(files[0]!);
                    if (info.Length <= 25L * 1024L * 1024L)
                    {
                        return new { name = info.Name, data = Convert.ToBase64String(File.ReadAllBytes(info.FullName)) };
                    }
                }
            }
        }
        catch { }
        return null;
    }

    /// <summary>Writes a base64 PNG image onto the Windows clipboard (used by copy image & QA tests).</summary>
    public static bool WriteClipboardImage(string base64Png)
    {
        try
        {
            var bytes = Convert.FromBase64String(base64Png);
            using var ms = new MemoryStream(bytes);
            using var img = Image.FromStream(ms);
            Clipboard.SetImage(img);
            return true;
        }
        catch
        {
            return false;
        }
    }

    /// <summary>Registers or unregisters the per-user `folio://` URI protocol in HKCU (no admin required).</summary>
    public static bool RegisterUriProtocol(bool enable)
    {
        const string rootPath = @"Software\Classes\folio";
        try
        {
            if (!enable)
            {
                Registry.CurrentUser.DeleteSubKeyTree(rootPath, throwOnMissingSubKey: false);
                return true;
            }
            string exePath = Path.Combine(SetupLayout.PresentationRoot(AppContext.BaseDirectory), "MANGOnotes.exe");
            using var key = Registry.CurrentUser.CreateSubKey(rootPath);
            if (key == null) return false;
            key.SetValue("", "URL:Notes Link Protocol");
            key.SetValue("URL Protocol", "");
            using var cmd = key.CreateSubKey(@"shell\open\command");
            cmd?.SetValue("", $"\"{exePath}\" --uri \"%1\"");
            return true;
        }
        catch
        {
            return false;
        }
    }

    public static bool IsUriProtocolRegistered()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Classes\folio\shell\open\command");
            return key?.GetValue("") is string s && s.Contains("--uri", StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return false;
        }
    }

    public void Dispose()
    {
        cornerTimer.Stop();
        cornerTimer.Dispose();
        if (hotkeyRegistered)
        {
            UnregisterHotKey(sink.Handle, HotkeyId);
            hotkeyRegistered = false;
        }
        if (trayIcon != null)
        {
            trayIcon.Visible = false;
            trayIcon.Dispose();
            trayIcon = null;
        }
        generatedIcon?.Dispose();
        generatedIcon = null;
        sink.DestroyHandle();
    }

    sealed class HotkeySink : NativeWindow
    {
        readonly Action onHotkey;

        public HotkeySink(Action onHotkey)
        {
            this.onHotkey = onHotkey;
            CreateHandle(new CreateParams());
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == WmHotkey && m.WParam.ToInt32() == HotkeyId)
            {
                onHotkey();
                return;
            }
            base.WndProc(ref m);
        }
    }

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    [DllImport("user32.dll")]
    static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool DestroyIcon(IntPtr hIcon);
}
