using System.Runtime.InteropServices;
using ComDataObject = System.Runtime.InteropServices.ComTypes.IDataObject;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
using System.Text.Json;

namespace Folio;

[StructLayout(LayoutKind.Sequential)]
public struct FileDropPoint
{
    public int X, Y;
}

[ComImport, Guid("00000122-0000-0000-C000-000000000046")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IFileDropOleTarget
{
    [PreserveSig] int DragEnter(ComDataObject data, uint keys, FileDropPoint point, ref uint effect);
    [PreserveSig] int DragOver(uint keys, FileDropPoint point, ref uint effect);
    [PreserveSig] int DragLeave();
    [PreserveSig] int Drop(ComDataObject data, uint keys, FileDropPoint point, ref uint effect);
}

// Register with the Flutter child itself: Explorer targets the HWND under the pointer.
[ComVisible(true), ClassInterface(ClassInterfaceType.None)]
public sealed class FileDropTarget : IFileDropOleTarget, IDisposable
{
    const uint Copy = 1;
    const int FileDropFormat = 15; // CF_HDROP
    const int MaxFiles = 10;
    readonly IntPtr window;
    readonly Action<string> publish;
    bool registered, supportsFiles;
    string? hovered, dragToken;
    Area? area;

    sealed record Area(string Token, double Left, double Top, double Right, double Bottom);

    public FileDropTarget(IntPtr window, Action<string> publish)
    {
        this.window = window;
        this.publish = publish;
        registered = window != IntPtr.Zero &&
            Application.OleRequired() == ApartmentState.STA &&
            RegisterDragDrop(window, this) == 0;
    }

    public bool SetArea(JsonElement args)
    {
        if (!registered) return false;
        var token = args.GetProperty("token").GetString();
        var left = args.GetProperty("left").GetDouble();
        var top = args.GetProperty("top").GetDouble();
        var right = args.GetProperty("right").GetDouble();
        var bottom = args.GetProperty("bottom").GetDouble();
        if (string.IsNullOrEmpty(token) || !double.IsFinite(left) || !double.IsFinite(top) ||
            !double.IsFinite(right) || !double.IsFinite(bottom) ||
            right <= left || bottom <= top) return false;
        if (area?.Token != token) SetHover(null);
        area = new Area(token, left, top, right, bottom);
        return true;
    }

    public bool ClearArea(string? token)
    {
        if (area == null || area.Token != token) return false;
        area = null;
        SetHover(null);
        return true;
    }

    public void Dispose()
    {
        if (!registered) return;
        registered = false;
        area = null;
        hovered = null;
        RevokeDragDrop(window);
    }

    double Scale => Math.Max(96u, GetDpiForWindow(window)) / 96.0;

    string? Hit(FileDropPoint point)
    {
        if (area is not { } target || !ScreenToClient(window, ref point)) return null;
        var scale = Scale;
        var x = point.X / scale;
        var y = point.Y / scale;
        return x >= target.Left && x < target.Right && y >= target.Top && y < target.Bottom
            ? target.Token : null;
    }

    void SetHover(string? token)
    {
        if (hovered == token) return;
        if (hovered is { } previous)
            publish(JsonSerializer.Serialize(new { @event = "hover", token = previous, over = false }));
        hovered = token;
        if (token != null)
            publish(JsonSerializer.Serialize(new { @event = "hover", token, over = true }));
    }

    static FORMATETC FileFormat() => new()
    {
        cfFormat = FileDropFormat, dwAspect = DVASPECT.DVASPECT_CONTENT,
        lindex = -1, ptd = IntPtr.Zero, tymed = TYMED.TYMED_HGLOBAL,
    };

    static bool IsFileDrop(ComDataObject data)
    {
        try
        {
            var format = FileFormat();
            return data.QueryGetData(ref format) == 0;
        }
        catch (Exception) { return false; }
    }

    public int DragEnter(ComDataObject data, uint keys, FileDropPoint point, ref uint effect)
    {
        supportsFiles = IsFileDrop(data);
        dragToken = supportsFiles ? area?.Token : null;
        return DragOver(keys, point, ref effect);
    }

    public int DragOver(uint keys, FileDropPoint point, ref uint effect)
    {
        try
        {
            var token = supportsFiles && (effect & Copy) != 0 ? Hit(point) : null;
            if (token != dragToken) token = null;
            SetHover(token);
            effect = token == null ? 0u : Copy;
        }
        catch (Exception) { effect = 0; }
        return 0;
    }

    public int DragLeave()
    {
        supportsFiles = false;
        dragToken = null;
        try { SetHover(null); }
        catch (Exception) { hovered = null; }
        return 0;
    }

    public int Drop(ComDataObject data, uint keys, FileDropPoint point, ref uint effect)
    {
        var mayCopy = (effect & Copy) != 0;
        effect = 0;
        var originalToken = dragToken;
        DragLeave();
        try
        {
            if (!mayCopy || Hit(point) is not { } token || token != originalToken || !IsFileDrop(data)) return 0;
            var format = FileFormat();
            data.GetData(ref format, out var medium);
            try
            {
                if (medium.tymed != TYMED.TYMED_HGLOBAL || medium.unionmember == IntPtr.Zero)
                    return 0;
                var count = DragQueryFile(medium.unionmember, uint.MaxValue, null, 0);
                if (count == 0) return 0;
                var paths = new List<string>();
                for (uint i = 0; i < Math.Min(count, MaxFiles); i++)
                {
                    var length = DragQueryFile(medium.unionmember, i, null, 0);
                    if (length == 0 || length > 32767) continue;
                    var path = new StringBuilder((int)length + 1);
                    if (DragQueryFile(medium.unionmember, i, path, length + 1) == 0) continue;
                    var local = path.ToString();
                    // No UNC/device paths. Dart validates whether each path is a safe
                    // readable file and enforces byte limits off the UI thread.
                    if (local.Length < 3 || !char.IsAsciiLetter(local[0]) ||
                        local[1] != ':' || local[2] != '\\') continue;
                    paths.Add(local);
                }
                publish(JsonSerializer.Serialize(new
                {
                    @event = "drop", token, paths, skipped = (long)count - paths.Count,
                }));
                if (paths.Count > 0) effect = Copy;
            }
            finally { ReleaseStgMedium(ref medium); }
        }
        catch (Exception) { effect = 0; }
        return 0;
    }

    // Test only: exercise the same CF_HDROP/IDropTarget path without moving the
    // real pointer or generating operating-system-wide keyboard/mouse events.
    public bool Simulate(JsonElement args)
    {
        var phase = args.TryGetProperty("phase", out var value) ? value.GetString() : "drop";
        if (phase == "leave") { DragLeave(); return true; }
        if (!registered || area is not { } target) return false;
        var paths = args.GetProperty("paths").EnumerateArray().Select(p => p.GetString()!).ToArray();
        if (paths.Length == 0) return false;
        var data = new DataObject(DataFormats.FileDrop, paths);
        var point = new FileDropPoint
        {
            X = (int)Math.Round((target.Left + target.Right) / 2 * Scale),
            Y = (int)Math.Round((target.Top + target.Bottom) / 2 * Scale),
        };
        if (!ClientToScreen(window, ref point)) return false;
        uint effect = Copy;
        if (phase != "continue") DragEnter(data, 0, point, ref effect);
        if ((phase == "drop" || phase == "continue") && effect == Copy) Drop(data, 0, point, ref effect);
        return effect == Copy;
    }

    [DllImport("ole32.dll")] static extern int RegisterDragDrop(IntPtr hwnd, IFileDropOleTarget target);
    [DllImport("ole32.dll")] static extern int RevokeDragDrop(IntPtr hwnd);
    [DllImport("ole32.dll")] static extern void ReleaseStgMedium(ref STGMEDIUM medium);
    [DllImport("user32.dll")] static extern bool ScreenToClient(IntPtr hwnd, ref FileDropPoint point);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr hwnd, ref FileDropPoint point);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern uint DragQueryFile(IntPtr hdrop, uint index, StringBuilder? path, uint length);
}
