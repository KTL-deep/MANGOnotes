using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Folio;

internal sealed record UpdateAsset(string Name, long Size, string Sha256, string? PackageManifestSha256);
internal sealed record SignedUpdate(Version Version, string Tag, Version MinimumUpdater, int DatabaseSchema, UpdateAsset Asset);
internal sealed record ManagedUpdateFile(string Path, long Size, string Sha256);
internal sealed record ManagedUpdateInventory(Version Version, string Tag, int DatabaseSchema, IReadOnlyDictionary<string, ManagedUpdateFile> Files);

/// The only production trust anchor is compiled from the canonical publisher
/// PEM. No caller/manifest may supply a verification key. Test harnesses link
/// this source and construct disposable in-memory keys independently.
internal sealed class UpdateTrust : IDisposable
{
    public const string Repo = "KTL-deep/MANGOnotes";
    public const string PortableAsset = "MANGOnotes-Windows-x64-portable.zip";
    public const string SetupAsset = "MANGOnotes-Windows-x64-Setup.exe";
    public const string InventoryName = "MANGOnotes-package-manifest-v1.json";
    public const string InventorySignature = "MANGOnotes-package-manifest-v1.sig";
    public const int ManifestMax = 64 * 1024;
    public const int InventoryMax = 2 * 1024 * 1024;
    public const long MaxArchive = 1024L * 1024 * 1024;
    public const long MaxTotal = 2L * 1024 * 1024 * 1024;
    static readonly Regex Stable = new("^v?(0|[1-9][0-9]{0,8})\\.(0|[1-9][0-9]{0,8})\\.(0|[1-9][0-9]{0,8})$", RegexOptions.CultureInvariant);
    static readonly Regex Hex = new("^[0-9a-f]{64}$", RegexOptions.CultureInvariant);
    static readonly Regex Commit = new("^[0-9a-f]{40}$", RegexOptions.CultureInvariant);
    readonly RSA rsa;
    public string KeyId { get; }

    UpdateTrust(RSA publicKey)
    {
        if (publicKey.KeySize != 3072) throw new InvalidDataException("Invalid publisher key size");
        rsa = publicKey;
        KeyId = "rsa3072-" + Convert.ToHexString(SHA256.HashData(rsa.ExportSubjectPublicKeyInfo())).ToLowerInvariant()[..16];
    }

    public static UpdateTrust? Embedded()
    {
        RSA? key = null;
        try
        {
            using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("MangoUpdatePublisherPublic.pem");
            if (stream == null || stream.Length is < 128 or > 4096) return null;
            using var reader = new StreamReader(stream);
            string pem = reader.ReadToEnd();
            // Accept public SPKI only, never a private PEM in redistributed code.
            if (!pem.StartsWith("-----BEGIN PUBLIC KEY-----", StringComparison.Ordinal) || pem.Contains("PRIVATE KEY", StringComparison.Ordinal)) return null;
            key = RSA.Create(); key.ImportFromPem(pem);
            var trust = new UpdateTrust(key); key = null;
            return trust;
        }
        catch { return null; }
        finally { key?.Dispose(); }
    }

    internal static UpdateTrust Synthetic(byte[] spki)
    {
        var key = RSA.Create();
        try { key.ImportSubjectPublicKeyInfo(spki, out int consumed); if (consumed != spki.Length) throw new InvalidDataException(); return new UpdateTrust(key); }
        catch { key.Dispose(); throw; }
    }

    static byte[] Decode(string value, int cap)
    {
        if (string.IsNullOrEmpty(value) || value.Length > ((cap + 2) / 3) * 4 + 8) throw new InvalidDataException("Encoded payload exceeds limit");
        var bytes = Convert.FromBase64String(value);
        if (bytes.Length > cap) throw new InvalidDataException("Decoded payload exceeds limit");
        return bytes;
    }
    public static byte[] ManifestBytes(string value) => Decode(value, ManifestMax);
    public static byte[] SignatureBytes(string value) => Decode(value, 384);
    public static byte[] SetupInventoryBytes(string value) => Decode(value, 1024*1024);

    public bool Verify(byte[] payload, byte[] signature, string keyId, int maximum)
    {
        if (payload.Length == 0 || payload.Length > maximum || signature.Length != 384 || keyId != KeyId) return false;
        return rsa.VerifyData(payload, signature, HashAlgorithmName.SHA256, RSASignaturePadding.Pss);
    }

    static void RejectDuplicateProperties(JsonElement element)
    {
        if (element.ValueKind == JsonValueKind.Object)
        {
            var names = new HashSet<string>(StringComparer.Ordinal);
            foreach (var p in element.EnumerateObject())
            {
                if (!names.Add(p.Name)) throw new InvalidDataException("Duplicate JSON property");
                RejectDuplicateProperties(p.Value);
            }
        }
        else if (element.ValueKind == JsonValueKind.Array)
            foreach (var value in element.EnumerateArray()) RejectDuplicateProperties(value);
    }

    static JsonDocument StrictJson(byte[] bytes)
    {
        var doc = JsonDocument.Parse(bytes, new JsonDocumentOptions { MaxDepth = 12 });
        try { RejectDuplicateProperties(doc.RootElement); return doc; } catch { doc.Dispose(); throw; }
    }
    static string Text(JsonElement obj, string name, int maximum = 512)
    {
        string? value = obj.GetProperty(name).GetString();
        if (string.IsNullOrEmpty(value) || value.Length > maximum) throw new InvalidDataException("Invalid signed field: " + name);
        return value;
    }
    static long Number(JsonElement obj, string name, long minimum, long maximum)
    {
        long n = obj.GetProperty(name).GetInt64();
        if (n < minimum || n > maximum) throw new InvalidDataException("Invalid signed number: " + name);
        return n;
    }
    public static string HashString(string value) => Hex.IsMatch(value) && value.Length == 64 ? value : throw new InvalidDataException("Invalid SHA256");
    public static Version ParseVersion(string value, bool requireTag = false)
    {
        var match = Stable.Match(value);
        if (!match.Success || match.Length != value.Length || (requireTag && !value.StartsWith('v'))) throw new InvalidDataException("Invalid stable version");
        return new Version(int.Parse(match.Groups[1].Value), int.Parse(match.Groups[2].Value), int.Parse(match.Groups[3].Value));
    }
    void Common(JsonElement root, string keyId)
    {
        if (Number(root, "schemaVersion", 1, 1) != 1 || Text(root, "repo") != Repo || Text(root, "keyId") != keyId || keyId != KeyId)
            throw new InvalidDataException("Invalid publisher or schema");
    }
    public SignedUpdate ParseRelease(byte[] payload, byte[] signature, string keyId, string expectedPlatform)
    {
        if (!Verify(payload, signature, keyId, ManifestMax)) throw new CryptographicException("Update manifest signature rejected");
        using var doc = StrictJson(payload);
        var root = doc.RootElement; Common(root, keyId);
        string tag = Text(root, "tag", 64);
        Version version = ParseVersion(tag, requireTag: true);
        Version min = ParseVersion(Text(root, "minUpdaterVersion", 64));
        string commit = Text(root, "commitSha", 40);
        if (!Commit.IsMatch(commit) || commit.Length != 40) throw new InvalidDataException("Invalid commit identity");
        int schema = checked((int)Number(root, "databaseSchema", 1, int.MaxValue));
        _ = Number(root, "androidVersionCode", 1, int.MaxValue);
        var platforms = new HashSet<string>(StringComparer.Ordinal);
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        UpdateAsset? match = null;
        foreach (var asset in root.GetProperty("assets").EnumerateArray())
        {
            string platform = Text(asset, "platform", 32), name = Text(asset, "name", 128);
            string canonical = platform switch { "windows-portable" => PortableAsset, "windows-setup" => SetupAsset, "android-arm64" => "MANGOnotes-Android-arm64-v8a.apk", _ => throw new InvalidDataException("Invalid platform") };
            if (name != canonical || !names.Add(name) || !platforms.Add(platform)) throw new InvalidDataException("Duplicate or noncanonical asset");
            long size = Number(asset, "size", 1, MaxArchive);
            string hash = HashString(Text(asset, "sha256", 64));
            string? packageHash = null;
            if (platform is "windows-portable" or "windows-setup") packageHash = HashString(Text(asset, "packageManifestSha256", 64));
            else if(asset.TryGetProperty("packageManifestSha256",out _)) throw new InvalidDataException("Unexpected Android package inventory");
            if (platform == expectedPlatform) match = new UpdateAsset(name, size, hash, packageHash);
        }
        return new SignedUpdate(version, tag, min, schema, match ?? throw new InvalidDataException("No matching signed artifact"));
    }

    public ManagedUpdateInventory ParseInventory(byte[] bytes, byte[] sig)
    {
        if (!Verify(bytes, sig, KeyId, InventoryMax)) throw new CryptographicException("Package inventory signature rejected");
        using var doc = StrictJson(bytes);
        var root = doc.RootElement; Common(root, KeyId);
        string tag = Text(root, "tag", 64);
        var version = ParseVersion(tag, requireTag: true);
        int schema = checked((int)Number(root, "databaseSchema", 1, int.MaxValue));
        var files = new Dictionary<string, ManagedUpdateFile>(StringComparer.OrdinalIgnoreCase);
        long total = 0;
        foreach (var f in root.GetProperty("files").EnumerateArray())
        {
            string path = Text(f, "path", 512); UpdatePaths.ValidateManaged(path);
            long size = Number(f, "size", 0, MaxArchive);
            total = checked(total + size);
            if (total > MaxTotal || files.Count >= 12000 || !files.TryAdd(path, new(path, size, HashString(Text(f, "sha256", 64)))))
                throw new InvalidDataException("Duplicate or oversized inventory");
        }
        // Both actual launcher and portable mode are essential package records.
        foreach (var required in new[] {"MANGOnotes.exe", "MANGOnotes.dll", "MANGOnotes.deps.json", "MANGOnotes.runtimeconfig.json", "portable.mode", "runtime/dotnet.exe", "data/app.so"})
            if (!files.ContainsKey(required)) throw new InvalidDataException("Incomplete managed inventory");
        // A file must never be an ancestor of a second file on Windows.
        foreach (var path in files.Keys)
            for (int i = path.IndexOf('/'); i >= 0; i = path.IndexOf('/', i + 1))
                if (files.ContainsKey(path[..i])) throw new InvalidDataException("Inventory path conflict");
        return new(version, tag, schema, files);
    }

    public ManagedUpdateInventory ParseSetupInventory(byte[] bytes, SignedUpdate release)
    {
        if(release.Asset.Name!=SetupAsset || release.Asset.PackageManifestSha256==null || bytes.Length==0 || bytes.Length>1024*1024 || Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant()!=release.Asset.PackageManifestSha256)
            throw new CryptographicException("Setup inventory hash mismatch");
        using var doc=StrictJson(bytes); var root=doc.RootElement; Common(root,KeyId);
        string tag=Text(root,"tag",64); var version=ParseVersion(tag,true);
        int schema=checked((int)Number(root,"databaseSchema",1,int.MaxValue));
        if(tag!=release.Tag || schema!=release.DatabaseSchema || Text(root,"platform",32)!="windows-setup")throw new InvalidDataException("Setup inventory identity mismatch");
        var files=new Dictionary<string,ManagedUpdateFile>(StringComparer.OrdinalIgnoreCase);long total=0;
        string prefix="versions/"+tag+"/";
        foreach(var f in root.GetProperty("files").EnumerateArray())
        {
            string path=Text(f,"path",512);UpdatePaths.ValidateManaged(path);
            if(path!="MANGOnotes.exe" && path!=SetupLayout.RootIcon)
            {
                if(!path.StartsWith(prefix,StringComparison.Ordinal))throw new InvalidDataException("Setup path outside version payload");
                string tail=path[prefix.Length..];UpdatePaths.ValidateManaged(tail);
                if(tail.Equals("portable.mode",StringComparison.OrdinalIgnoreCase)||tail.Equals(SetupLayout.InventoryName,StringComparison.OrdinalIgnoreCase))throw new InvalidDataException("Setup protected metadata path");
            }
            long size=Number(f,"size",0,MaxArchive);total=checked(total+size);
            if(total>MaxTotal||files.Count>=12000||!files.TryAdd(path,new(path,size,HashString(Text(f,"sha256",64)))))throw new InvalidDataException("Duplicate or oversized Setup inventory");
        }
        foreach(var required in new[]{"MANGOnotes.exe",SetupLayout.RootIcon,prefix+"MANGOnotes.exe",prefix+"MANGOnotes.dll",prefix+"MANGOnotes.deps.json",prefix+"MANGOnotes.runtimeconfig.json",prefix+"runtime/dotnet.exe",prefix+"data/app.so",prefix+SetupLayout.RootIcon})
            if(!files.TryGetValue(required,out var f)||f.Path!=required)throw new InvalidDataException("Incomplete Setup inventory");
        foreach(var path in files.Keys)for(int i=path.IndexOf('/');i>=0;i=path.IndexOf('/',i+1))if(files.ContainsKey(path[..i]))throw new InvalidDataException("Setup inventory path conflict");
        return new(version,tag,schema,files);
    }

    public static string FileSha256(string path) { using var file = File.OpenRead(path); return Convert.ToHexString(SHA256.HashData(file)).ToLowerInvariant(); }
    public void Dispose() => rsa.Dispose();
}

internal static class UpdatePaths
{
    public const string Marker = "MANGOnotes-update.pending";
    static readonly HashSet<string> Reserved = new(new[] { "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9", "CONIN$", "CONOUT$", "COM¹", "COM²", "COM³", "LPT¹", "LPT²", "LPT³" }, StringComparer.OrdinalIgnoreCase);
    public static void ValidateManaged(string path)
    {
        if (path.Length == 0 || path.Length > 512 || path.Contains('\\') || path.Contains(':') || path.StartsWith('/')) throw new InvalidDataException("Unsafe managed path");
        var segments = path.Split('/');
        foreach (var part in segments)
        {
            if (part.Length == 0 || part.Length > 200 || part is "." or ".." || part.EndsWith('.') || part.EndsWith(' ') || part.Any(c => c < 32 || "<>\"|?*".Contains(c)) || Reserved.Contains(part.Split('.')[0].TrimEnd()))
                throw new InvalidDataException("Unsafe Windows managed path");
        }
        string top = segments[0];
        if (top.Equals("portable-data", StringComparison.OrdinalIgnoreCase) || top.StartsWith("folio.sqlite", StringComparison.OrdinalIgnoreCase) ||
            top.StartsWith(".mango-update", StringComparison.OrdinalIgnoreCase) || top.Equals(Marker, StringComparison.OrdinalIgnoreCase) ||
            top.Equals(UpdateTrust.InventoryName, StringComparison.OrdinalIgnoreCase) || top.Equals(UpdateTrust.InventorySignature, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Protected user or updater path");
    }
    public static string Under(string root, string relative, bool inventoryMetadata = false)
    {
        if (inventoryMetadata && (relative == UpdateTrust.InventoryName || relative == UpdateTrust.InventorySignature)) { }
        else ValidateManaged(relative);
        string full = Path.GetFullPath(Path.Combine(root, relative.Replace('/', Path.DirectorySeparatorChar)));
        if (!full.StartsWith(Path.TrimEndingDirectorySeparator(Path.GetFullPath(root)) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("Path outside root");
        return full;
    }
    public static void NoReparse(string path)
    {
        var full = Path.GetFullPath(path);
        // Also reject reparse points in parents (junctions, symlinks, etc.).
        for (string? p = full; p != null; p = Path.GetDirectoryName(p))
        {
            try { if ((File.GetAttributes(p) & FileAttributes.ReparsePoint) != 0) throw new InvalidDataException("Reparse path refused"); }
            catch (FileNotFoundException) { }
            catch (DirectoryNotFoundException) { }
            if (string.Equals(p, Path.GetPathRoot(p), StringComparison.OrdinalIgnoreCase)) break;
        }
    }
}

// Cooperative cross-process root lease: every managed portable entry point
// keeps a shared read handle; update helper requires exclusive access.
internal static class UpdateRootLease
{
    public static FileStream Acquire(string root, bool exclusive)
    {
        string path = Path.Combine(root, ".mango-update-root.lock");
        UpdatePaths.NoReparse(path);
        if (!File.Exists(path))
        {
            try { using var created = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.Read); created.Flush(true); }
            catch (IOException) when (File.Exists(path)) { }
        }
        UpdatePaths.NoReparse(path);
        return new FileStream(path, FileMode.Open, FileAccess.Read, exclusive ? FileShare.None : FileShare.Read);
    }
}
