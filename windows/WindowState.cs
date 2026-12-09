using System.Text.Json;

namespace Folio;

internal sealed class WindowBoundsRecord
{
    public int X { get; set; }
    public int Y { get; set; }
    public int Width { get; set; }
    public int Height { get; set; }
    public bool Maximized { get; set; }
}

internal sealed class WindowStateDocument
{
    public WindowBoundsRecord? Main { get; set; }
    public WindowBoundsRecord? QuickNote { get; set; }
    public Dictionary<string, WindowBoundsRecord> Notes { get; set; } = new();
}

/// <summary>
/// Persists window position, size, and maximized state across sessions
/// while clamping restored bounds safely onto currently connected monitors.
/// </summary>
internal sealed class WindowStateStore
{
    readonly string filePath;
    readonly object gate = new();
    WindowStateDocument doc;

    public WindowStateStore(string dataDirectory)
    {
        Directory.CreateDirectory(dataDirectory);
        filePath = Path.Combine(dataDirectory, "window-state.json");
        doc = Load();
    }

    WindowStateDocument Load()
    {
        try
        {
            if (File.Exists(filePath))
            {
                var parsed = JsonSerializer.Deserialize<WindowStateDocument>(File.ReadAllText(filePath));
                if (parsed != null)
                {
                    parsed.Notes ??= new();
                    return parsed;
                }
            }
        }
        catch
        {
            // Corrupted state file falls back cleanly to defaults.
        }
        return new WindowStateDocument();
    }

    void SaveLocked()
    {
        try
        {
            var json = JsonSerializer.Serialize(doc, new JsonSerializerOptions { WriteIndented = true });
            var tmp = filePath + ".tmp";
            File.WriteAllText(tmp, json);
            File.Move(tmp, filePath, overwrite: true);
        }
        catch
        {
            // Never crash window closing if state file write fails.
        }
    }

    public WindowBoundsRecord? GetMain()
    {
        lock (gate) return doc.Main;
    }

    public WindowBoundsRecord? GetQuickNote()
    {
        lock (gate) return doc.QuickNote;
    }

    public WindowBoundsRecord? GetNote(string noteId)
    {
        lock (gate) return doc.Notes.TryGetValue(noteId, out var r) ? r : null;
    }

    public void SaveMain(Rectangle bounds, bool maximized)
    {
        lock (gate)
        {
            doc.Main = FromRect(bounds, maximized);
            SaveLocked();
        }
    }

    public void SaveQuickNote(Rectangle bounds)
    {
        lock (gate)
        {
            doc.QuickNote = FromRect(bounds, false);
            SaveLocked();
        }
    }

    public void SaveNote(string noteId, Rectangle bounds, bool maximized)
    {
        lock (gate)
        {
            doc.Notes[noteId] = FromRect(bounds, maximized);
            if (doc.Notes.Count > 64)
            {
                var firstKey = doc.Notes.Keys.First();
                if (firstKey != noteId) doc.Notes.Remove(firstKey);
            }
            SaveLocked();
        }
    }

    static WindowBoundsRecord FromRect(Rectangle r, bool maximized) => new()
    {
        X = r.X,
        Y = r.Y,
        Width = r.Width,
        Height = r.Height,
        Maximized = maximized,
    };

    /// <summary>
    /// Validates saved bounds against all currently connected screens so that
    /// disconnecting a secondary monitor never leaves a window off-screen.
    /// </summary>
    public static Rectangle ClampToScreens(Rectangle desired, Size minSize)
    {
        int w = Math.Max(desired.Width, minSize.Width);
        int h = Math.Max(desired.Height, minSize.Height);
        var candidate = new Rectangle(desired.X, desired.Y, w, h);

        var screens = Screen.AllScreens;
        if (screens.Length == 0) return candidate;

        var titleBand = new Rectangle(candidate.X, candidate.Y, candidate.Width, Math.Min(48, candidate.Height));
        foreach (var screen in screens)
        {
            var inter = Rectangle.Intersect(titleBand, screen.WorkingArea);
            if (inter.Width >= 80 && inter.Height >= 24)
            {
                return candidate;
            }
        }

        // Saved monitor is no longer reachable: fit onto the nearest available screen.
        var target = Screen.FromRectangle(candidate).WorkingArea;
        if (target.IsEmpty) target = Screen.PrimaryScreen?.WorkingArea ?? new Rectangle(0, 0, 1280, 800);

        int fitW = Math.Min(w, Math.Max(minSize.Width, target.Width));
        int fitH = Math.Min(h, Math.Max(minSize.Height, target.Height));
        int x = target.Left + Math.Max(0, (target.Width - fitW) / 2);
        int y = target.Top + Math.Max(0, (target.Height - fitH) / 2);
        return new Rectangle(x, y, fitW, fitH);
    }
}
