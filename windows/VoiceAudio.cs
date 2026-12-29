using System.Diagnostics;
using System.Text.Json;
using Windows.Media.Capture;
using Windows.Media.MediaProperties;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage.Streams;

/// <summary>Foreground-only local recorder/player for the native Flutter host.
/// The owned random-access streams are in memory, not shared temp files.</summary>
internal sealed class VoiceAudio : IDisposable
{
    const int MaxBytes = 25 * 1024 * 1024;
    const int MaxDuration = 20 * 60 * 1000;
    static VoiceAudio? captureOwner;
    static readonly object OwnerLock = new();
    internal static bool AnyUnfinishedCapture { get { lock (OwnerLock) return captureOwner != null; } }
    readonly SemaphoreSlim gate = new(1, 1);
    readonly Stopwatch clock = new();
    readonly System.Windows.Forms.Timer limitTimer = new() { Interval = 500 };
    MediaCapture? capture;
    InMemoryRandomAccessStream? captureStream;
    string? captureToken;
    bool capturing, ready, closed;
    volatile bool captureFailed;
    int capturedMs;
    MediaPlayer? player;
    InMemoryRandomAccessStream? playStream;
    MediaSource? playSource;
    string? playToken;
    volatile bool playFailed, playEnded;
    bool foreground = true;

    public VoiceAudio() => limitTimer.Tick += async (_, _) =>
    {
        try
        {
            await gate.WaitAsync();
            try
            {
                if (capturing && (clock.ElapsedMilliseconds >= MaxDuration ||
                    (captureStream?.Size ?? 0) >= MaxBytes - 128 * 1024 || captureFailed))
                    await StopCapture();
            }
            finally { gate.Release(); }
        }
        catch { DiscardCapture(); }
    };

    static string ReadToken(JsonElement args)
    {
        var token = args.GetProperty("session").GetString() ?? "";
        if (token.Length is < 1 or > 128 || token.Any(c => !char.IsAsciiLetterOrDigit(c) && c != '_' && c != '-'))
            throw new IOException("Invalid voice session.");
        return token;
    }

    public async Task<object?> Handle(string method, JsonElement args)
    {
        var token = ReadToken(args);
        await gate.WaitAsync();
        try
        {
            if (closed) throw new ObjectDisposedException(nameof(VoiceAudio));
            switch (method)
            {
                case "voiceStartCapture":
                    return await StartCapture(token);
                case "voiceCaptureStatus":
                    if (capturing && captureFailed) await StopCapture();
                    return CaptureStatus(token);
                case "voiceFinishCapture":
                    return await FinishCapture(token);
                case "voiceCancelCapture":
                    if (captureToken == token) { await StopCapture(); DiscardCapture(); }
                    return true;
                case "voiceLoadPlayback":
                    return await LoadPlayback(token, args.GetProperty("data").GetString()!, args.GetProperty("name").GetString()!);
                case "voicePlaybackStatus":
                    return PlaybackStatus(token);
                case "voiceSetPlaying":
                    if (playToken == token && player != null && !playFailed)
                    {
                        if (args.GetProperty("playing").GetBoolean() && foreground)
                        {
                            if (playEnded) { player.PlaybackSession.Position = TimeSpan.Zero; playEnded = false; }
                            player.Play();
                        }
                        else player.Pause();
                    }
                    return PlaybackStatus(token);
                case "voiceSeek":
                    if (playToken == token && player != null && !playFailed && player.PlaybackSession.CanSeek)
                    {
                        var duration = Math.Max(0, player.PlaybackSession.NaturalDuration.TotalMilliseconds);
                        player.PlaybackSession.Position = TimeSpan.FromMilliseconds(Math.Clamp(args.GetProperty("positionMs").GetInt32(), 0, duration));
                        playEnded = false;
                    }
                    return PlaybackStatus(token);
                case "voiceReleasePlayback":
                    if (playToken == token) ReleasePlayer();
                    return true;
                default: throw new NotSupportedException("Unknown audio operation.");
            }
        }
        finally { gate.Release(); }
    }

    async Task<bool> StartCapture(string token)
    {
        if (!foreground || closed) throw new IOException("Recording requires an open note.");
        if (captureToken != null) throw new IOException("Another recording is active.");
        lock (OwnerLock)
        {
            if (captureOwner != null) throw new IOException("Another recording is active.");
            captureOwner = this;
        }
        ReleasePlayer();
        captureToken = token;
        capturedMs = 0;
        captureFailed = ready = false;
        try
        {
            var next = new MediaCapture();
            capture = next;
            next.Failed += (_, _) => captureFailed = true;
            await next.InitializeAsync(new MediaCaptureInitializationSettings
            {
                StreamingCaptureMode = StreamingCaptureMode.Audio,
                MediaCategory = MediaCategory.Speech,
                AudioProcessing = Windows.Media.AudioProcessing.Default,
            });
            if (closed || !foreground) { DiscardCapture(); return false; }
            captureStream = new InMemoryRandomAccessStream();
            var profile = MediaEncodingProfile.CreateM4a(AudioEncodingQuality.Low);
            await next.StartRecordToStreamAsync(profile, captureStream);
            if (closed) { DiscardCapture(); return false; }
            capturing = true;
            clock.Restart();
            limitTimer.Start();
            if (!foreground) await StopCapture();
            return capturing || ready;
        }
        catch (UnauthorizedAccessException) { DiscardCapture(); return false; }
        catch { DiscardCapture(); throw; }
    }

    void ReleaseOwner()
    {
        lock (OwnerLock) if (ReferenceEquals(captureOwner, this)) captureOwner = null;
    }

    async Task StopCapture()
    {
        var current = capture;
        if (!capturing || current == null) return;
        capturing = false;
        capturedMs = (int)Math.Min(MaxDuration, clock.ElapsedMilliseconds);
        clock.Stop(); limitTimer.Stop();
        try
        {
            await current.StopRecordAsync();
            ready = !captureFailed && captureStream != null && captureStream.Size > 0 && captureStream.Size <= MaxBytes && capturedMs > 0;
        }
        catch { ready = false; }
        finally
        {
            capture = null;
            try { current.Dispose(); } catch { }
            ReleaseOwner();
        }
        if (!ready) DiscardCapture();
    }

    void DiscardCapture()
    {
        capturing = ready = false;
        clock.Stop(); limitTimer.Stop();
        try { capture?.Dispose(); } catch { }
        capture = null;
        try { captureStream?.Dispose(); } catch { }
        captureStream = null; captureToken = null; capturedMs = 0;
        ReleaseOwner();
    }

    object CaptureStatus(string token)
    {
        bool owns = captureToken == token;
        return new { recording = owns && capturing, ready = owns && ready,
            durationMs = owns ? capturing ? (int)Math.Min(MaxDuration, clock.ElapsedMilliseconds) : capturedMs : 0 };
    }

    async Task<object?> FinishCapture(string token)
    {
        if (captureToken != token) return null;
        await StopCapture();
        if (!ready || captureStream == null) return null;
        try
        {
            int duration = capturedMs;
            captureStream.Seek(0);
            var size = checked((uint)captureStream.Size);
            if (size == 0 || size > MaxBytes) throw new IOException("Invalid audio size.");
            using var reader = new DataReader(captureStream);
            if (await reader.LoadAsync(size) != size) throw new IOException("Unable to read recording.");
            var bytes = new byte[size];
            reader.ReadBytes(bytes);
            reader.DetachStream();
            return new { data = Convert.ToBase64String(bytes), durationMs = duration };
        }
        finally { DiscardCapture(); }
    }

    static string Mime(string name) => Path.GetExtension(name).ToLowerInvariant() switch
    {
        ".m4a" => "audio/mp4", ".mp3" => "audio/mpeg", ".wav" => "audio/wav", ".ogg" => "audio/ogg",
        _ => throw new IOException("Unsupported audio type.")
    };

    async Task<object> LoadPlayback(string token, string encoded, string name)
    {
        if (!foreground || capturing || closed) throw new IOException("Audio unavailable while recording.");
        if (encoded.Length > 35 * 1024 * 1024) throw new IOException("Audio too large.");
        byte[] bytes = Convert.FromBase64String(encoded);
        if (bytes.Length == 0 || bytes.Length > MaxBytes) throw new IOException("Invalid audio size.");
        ReleasePlayer();
        try
        {
            playStream = new InMemoryRandomAccessStream();
            using (var writer = new DataWriter(playStream))
            {
                writer.WriteBytes(bytes);
                await writer.StoreAsync();
                writer.DetachStream();
            }
            if (closed || !foreground) throw new IOException("Audio unavailable.");
            playStream.Seek(0);
            playSource = MediaSource.CreateFromStream(playStream, Mime(name));
            var next = new MediaPlayer();
            player = next; playToken = token;
            playFailed = playEnded = false;
            next.MediaFailed += (_, _) => { if (ReferenceEquals(player, next)) playFailed = true; };
            next.MediaEnded += (_, _) => { if (ReferenceEquals(player, next)) playEnded = true; };
            next.Source = playSource;
            next.Play();
            return PlaybackStatus(token);
        }
        catch { ReleasePlayer(); throw; }
    }

    object PlaybackStatus(string token)
    {
        if (playToken == token && playFailed)
        {
            ReleasePlayer();
            throw new IOException("Unable to play this audio.");
        }
        bool owns = playToken == token && player != null;
        var session = owns ? player!.PlaybackSession : null;
        int duration = session == null ? 0 : (int)Math.Clamp(session.NaturalDuration.TotalMilliseconds, 0, int.MaxValue);
        int position = session == null ? 0 : playEnded ? duration : (int)Math.Clamp(session.Position.TotalMilliseconds, 0, int.MaxValue);
        var playing = session != null && !playEnded && (session.PlaybackState is MediaPlaybackState.Playing or MediaPlaybackState.Opening or MediaPlaybackState.Buffering);
        return new { loaded = owns, playing, positionMs = position, durationMs = duration };
    }

    void ReleasePlayer()
    {
        var current = player; player = null; playToken = null; playEnded = playFailed = false;
        try { current?.Pause(); current?.Dispose(); } catch { }
        try { playSource?.Dispose(); } catch { }
        try { playStream?.Dispose(); } catch { }
        playSource = null; playStream = null;
    }

    public void Resume() => foreground = true;
    public async Task Suspend()
    {
        foreground = false;
        await gate.WaitAsync();
        try { if (!closed) { await StopCapture(); ReleasePlayer(); } }
        finally { gate.Release(); }
    }

    public void Dispose()
    {
        if (closed) return;
        closed = true;
        foreground = false;
        DiscardCapture(); ReleasePlayer(); limitTimer.Dispose();
        // Do not dispose the semaphore while an asynchronous native call awaits it.
    }
}
