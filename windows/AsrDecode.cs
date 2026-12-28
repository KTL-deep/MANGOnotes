// SPDX-License-Identifier: GPL-3.0-or-later
using System.Collections.Concurrent;
using System.Text.Json;
using Windows.Media.MediaProperties;
using Windows.Media.Transcoding;
using Windows.Storage;

/// Decode a local attachment only. No microphone, network or shared temp
/// files; only app-private scratch directories named by the native host.
internal sealed class AsrDecode : IDisposable
{
    const int MaxBytes = 25 * 1024 * 1024;
    const int MaxWaveBytes = 20 * 60 * 16000 * 2 + 65536;
    readonly ConcurrentDictionary<string, Job> jobs = new();
    readonly string root;
    volatile bool closed;
    static readonly ConcurrentDictionary<string, byte> swept = new();

    sealed class Job(string path)
    {
        public readonly string Path = path;
        public readonly CancellationTokenSource Cancel = new();
    }

    public AsrDecode(string profileDirectory) =>
        root = System.IO.Path.Combine(profileDirectory, "tinyasr-volatile");

    public static string LibraryPath => Path.Combine(AppContext.BaseDirectory, "tinyasr.dll");
    public static bool Supported => File.Exists(LibraryPath);

    static string ReadToken(JsonElement args)
    {
        var token = args.GetProperty("session").GetString() ?? "";
        if (token.Length is < 1 or > 128 ||
            token.Any(c => !char.IsAsciiLetterOrDigit(c) && c != '_' && c != '-'))
            throw new IOException("Invalid transcription session.");
        return token;
    }

    void Sweep()
    {
        Directory.CreateDirectory(root);
        if (!swept.TryAdd(root, 0)) return;
        // Interrupted process cleanup. Never touch files outside this
        // component, or a fresh job which another process might own.
        foreach (var dir in Directory.EnumerateDirectories(root, "decode-*"))
        {
            try
            {
                if ((File.GetAttributes(dir) & System.IO.FileAttributes.ReparsePoint) == 0 &&
                    Directory.GetLastWriteTimeUtc(dir) < DateTime.UtcNow.AddDays(-1))
                    Directory.Delete(dir, true);
            }
            catch { }
        }
    }

    public object? Cancel(string session)
    {
        if (jobs.TryGetValue(session, out var job)) job.Cancel.Cancel();
        return true;
    }

    public object? Release(string session)
    {
        if (jobs.TryRemove(session, out var job))
        {
            job.Cancel.Cancel();
            try { Directory.Delete(job.Path, true); } catch { }
            // Do not dispose a token source while its worker may await.
        }
        return true;
    }

    public async Task<object?> Handle(string method, JsonElement args)
    {
        var token = ReadToken(args);
        if (method == "asrCancel") return Cancel(token);
        if (method == "asrRelease") return Release(token);
        if (method != "asrDecode") throw new NotSupportedException();
        if (closed || !Supported || jobs.Count != 0)
            throw new IOException("Transcription unavailable.");
        var encoded = args.GetProperty("data").GetString() ?? "";
        if (encoded.Length is 0 or > 35 * 1024 * 1024)
            throw new IOException("Invalid audio.");
        Sweep();
        var job = new Job(Path.Combine(root, "decode-" + Guid.NewGuid().ToString("N")));
        if (!jobs.TryAdd(token, job)) throw new IOException("Duplicate session.");
        try
        {
            return await Task.Run(async () =>
            {
                var ct = job.Cancel.Token;
                ct.ThrowIfCancellationRequested();
                Directory.CreateDirectory(job.Path);
                string input = Path.Combine(job.Path, "input.m4a");
                string output = Path.Combine(job.Path, "output.wav");
                try
                {
                    byte[] data = Convert.FromBase64String(encoded);
                    if (data.Length is 0 or > MaxBytes) throw new IOException("Invalid audio.");
                    await File.WriteAllBytesAsync(input, data, ct);
                    data = Array.Empty<byte>();
                    var source = await StorageFile.GetFileFromPathAsync(input);
                    var props = await source.Properties.GetMusicPropertiesAsync();
                    if (props.Duration <= TimeSpan.Zero || props.Duration > TimeSpan.FromMinutes(20.1))
                        throw new IOException("Audio duration invalid.");
                    await File.WriteAllBytesAsync(output, Array.Empty<byte>(), ct);
                    var destination = await StorageFile.GetFileFromPathAsync(output);
                    var profile = MediaEncodingProfile.CreateWav(AudioEncodingQuality.Low);
                    profile.Audio = AudioEncodingProperties.CreatePcm(16000, 1, 16);
                    var transcoder = new MediaTranscoder();
                    var prep = await transcoder.PrepareFileTranscodeAsync(source, destination, profile);
                    ct.ThrowIfCancellationRequested();
                    if (!prep.CanTranscode) throw new IOException("Unable to decode audio.");
                    var operation = prep.TranscodeAsync();
                    using (ct.Register(() => { try { operation.Cancel(); } catch { } }))
                        await operation;
                    ct.ThrowIfCancellationRequested();
                    var bytes = new FileInfo(output).Length;
                    if (bytes <= 44 || bytes > MaxWaveBytes) throw new IOException("Decoded audio exceeds limits.");
                    return new { path = output };
                }
                finally
                {
                    try { File.Delete(input); } catch { }
                }
            });
        }
        catch
        {
            Release(token);
            throw new IOException("Audio decoding failed or was cancelled.");
        }
    }

    public void Dispose()
    {
        closed = true;
        foreach (var key in jobs.Keys) Release(key);
    }
}
