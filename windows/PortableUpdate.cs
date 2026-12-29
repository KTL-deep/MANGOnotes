using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Folio;

internal sealed record PortablePackage(ManagedUpdateInventory Inventory, IReadOnlyDictionary<string, ManagedUpdateFile> AllFiles);

/// Portable application-file transaction: no profile, registry, installer,
/// unmanaged user file, or other installation is overwritten. A durable
/// external backup precedes the in-root gate and every file replacement.
internal static class PortableUpdate
{
    const string ZipRoot = "MANGOnotes-Windows/";
    static readonly HashSet<string> Metadata = new(new[] { UpdateTrust.InventoryName, UpdateTrust.InventorySignature }, StringComparer.Ordinal);

    static byte[] ReadBounded(Stream stream, int cap)
    {
        using var buffer = new MemoryStream();
        byte[] chunk = new byte[16384];
        for (int n; (n = stream.Read(chunk, 0, chunk.Length)) > 0;)
        {
            if (buffer.Length + n > cap) throw new InvalidDataException("Oversized update metadata");
            buffer.Write(chunk, 0, n);
        }
        return buffer.ToArray();
    }
    public static byte[] ReadSmallFile(string path, int cap)
    {
        UpdatePaths.NoReparse(path);
        using var f = File.OpenRead(path);
        if (f.Length > cap) throw new InvalidDataException("Oversized update file");
        return ReadBounded(f, cap);
    }
    static byte[] DecodeSignature(byte[] text)
    {
        string signature = new UTF8Encoding(false, true).GetString(text).Trim();
        return UpdateTrust.SignatureBytes(signature);
    }
    static string Hash(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
    static ManagedUpdateFile MetadataFile(string path, byte[] bytes) => new(path, bytes.LongLength, Hash(bytes));
    static PortablePackage JoinInventory(ManagedUpdateInventory inventory, byte[] bytes, byte[] signatureText)
    {
        var all = new Dictionary<string, ManagedUpdateFile>(inventory.Files, StringComparer.OrdinalIgnoreCase);
        all.Add(UpdateTrust.InventoryName, MetadataFile(UpdateTrust.InventoryName, bytes));
        all.Add(UpdateTrust.InventorySignature, MetadataFile(UpdateTrust.InventorySignature, signatureText));
        return new(inventory, all);
    }
    static string FileAt(string root, string path) => UpdatePaths.Under(root, path, inventoryMetadata: true);

    public static PortablePackage Current(UpdateTrust trust, string root, bool verifyFiles = true)
    {
        UpdatePaths.NoReparse(root);
        var bytes = ReadSmallFile(FileAt(root, UpdateTrust.InventoryName), UpdateTrust.InventoryMax);
        var sigText = ReadSmallFile(FileAt(root, UpdateTrust.InventorySignature), 1024);
        var pkg = JoinInventory(trust.ParseInventory(bytes, DecodeSignature(sigText)), bytes, sigText);
        if (verifyFiles) VerifyFiles(root, pkg);
        return pkg;
    }

    public static void VerifyFile(string path, ManagedUpdateFile expected)
    {
        UpdatePaths.NoReparse(path);
        using var stream = File.OpenRead(path);
        _ = Identity(stream, path);
        if (stream.Length != expected.Size || Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant() != expected.Sha256)
            throw new InvalidDataException("Managed file differs from inventory: " + expected.Path);
    }
    public static void VerifyFiles(string root, PortablePackage package)
    {
        foreach (var file in package.AllFiles.Values) VerifyFile(FileAt(root, file.Path), file);
    }

    /// Check the exact release archive hash on the same handle used to read
    /// entries. Every entry must be present in and match the signed inventory.
    /// `extractRoot` is a new, empty private directory; null means verify only.
    public static PortablePackage ReadArchive(UpdateTrust trust, SignedUpdate release, string zipPath, string? extractRoot = null)
    {
        if (release.Asset.Name != UpdateTrust.PortableAsset || release.Asset.PackageManifestSha256 == null) throw new InvalidDataException("Not a portable update");
        UpdatePaths.NoReparse(zipPath);
        using var file = new FileStream(zipPath, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (file.Length != release.Asset.Size || Convert.ToHexString(SHA256.HashData(file)).ToLowerInvariant() != release.Asset.Sha256)
            throw new CryptographicException("Update archive size/hash mismatch");
        file.Position = 0;
        using var archive = new ZipArchive(file, ZipArchiveMode.Read);
        var entries = new Dictionary<string, ZipArchiveEntry>(StringComparer.OrdinalIgnoreCase);
        var dirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in archive.Entries)
        {
            if (!entry.FullName.StartsWith(ZipRoot, StringComparison.Ordinal) || entry.FullName.Contains('\\') || entry.FullName.Length > 600)
                throw new InvalidDataException("Unexpected archive root/path");
            int type = (entry.ExternalAttributes >> 16) & 0xF000;
            if (type is not (0 or 0x8000 or 0x4000) || (entry.ExternalAttributes & 0x400) != 0)
                throw new InvalidDataException("Archive link/device refused");
            string rel = entry.FullName[ZipRoot.Length..];
            if (rel.Length == 0) { if (entry.Length != 0) throw new InvalidDataException("Invalid root directory"); continue; }
            if (rel.EndsWith('/'))
            {
                rel = rel.TrimEnd('/'); UpdatePaths.ValidateManaged(rel);
                if (entry.Length != 0 || !dirs.Add(rel)) throw new InvalidDataException("Invalid archive directory");
                continue;
            }
            if (!Metadata.Contains(rel)) UpdatePaths.ValidateManaged(rel);
            if (entries.Count >= 12002 || !entries.TryAdd(rel, entry)) throw new InvalidDataException("Duplicate archive entry");
        }
        if (!entries.TryGetValue(UpdateTrust.InventoryName, out var inv) || !entries.TryGetValue(UpdateTrust.InventorySignature, out var sig) ||
            inv.Length > UpdateTrust.InventoryMax || sig.Length > 1024) throw new InvalidDataException("Unsigned/missing package inventory");
        byte[] bytes, sigText;
        using (var stream = inv.Open()) bytes = ReadBounded(stream, UpdateTrust.InventoryMax);
        using (var stream = sig.Open()) sigText = ReadBounded(stream, 1024);
        if (Hash(bytes) != release.Asset.PackageManifestSha256) throw new CryptographicException("Inventory hash differs from release manifest");
        var inventory = trust.ParseInventory(bytes, DecodeSignature(sigText));
        if (inventory.Tag != release.Tag || inventory.DatabaseSchema != release.DatabaseSchema) throw new InvalidDataException("Inventory version/schema mismatch");
        var pkg = JoinInventory(inventory, bytes, sigText);
        if (entries.Count != pkg.AllFiles.Count) throw new InvalidDataException("Archive includes unmanaged or missing files");
        foreach (var dir in dirs)
            if (!pkg.AllFiles.Keys.Any(path => path.StartsWith(dir + "/", StringComparison.OrdinalIgnoreCase))) throw new InvalidDataException("Unexpected archive directory");
        if (extractRoot != null)
        {
            UpdatePaths.NoReparse(extractRoot);
            if (Directory.Exists(extractRoot)) throw new InvalidDataException("Extraction root must be fresh");
            Directory.CreateDirectory(extractRoot);
        }
        byte[] chunk = new byte[128 * 1024];
        foreach (var expected in pkg.AllFiles.Values)
        {
            if (!entries.TryGetValue(expected.Path, out var entry) || entry.FullName[ZipRoot.Length..] != expected.Path || entry.Length != expected.Size)
                throw new InvalidDataException("Archive entry differs from inventory: " + expected.Path);
            using var input = entry.Open();
            using var hasher = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            FileStream? output = null;
            try
            {
                if (extractRoot != null)
                {
                    string target = FileAt(extractRoot, expected.Path);
                    UpdatePaths.NoReparse(target); Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                    output = new FileStream(target, FileMode.CreateNew, FileAccess.Write, FileShare.None);
                }
                long count = 0;
                for (int n; (n = input.Read(chunk, 0, chunk.Length)) > 0;)
                {
                    count = checked(count + n);
                    if (count > expected.Size) throw new InvalidDataException("Expanded archive exceeds signed size");
                    hasher.AppendData(chunk, 0, n); output?.Write(chunk, 0, n);
                }
                if (count != expected.Size || Convert.ToHexString(hasher.GetHashAndReset()).ToLowerInvariant() != expected.Sha256)
                    throw new CryptographicException("Archive entry hash mismatch: " + expected.Path);
                output?.Flush(flushToDisk: true);
            }
            finally { output?.Dispose(); }
        }
        return pkg;
    }

    public static void Compatible(PortablePackage old, PortablePackage incoming, SignedUpdate release)
    {
        if (old.Inventory.Version >= incoming.Inventory.Version || old.Inventory.Version < release.MinimumUpdater ||
            old.Inventory.DatabaseSchema != incoming.Inventory.DatabaseSchema)
            throw new InvalidDataException("Manual update required for version/schema change");
        // Never allow case-only renames; Windows paths compare case-insensitively.
        foreach (var oldFile in old.AllFiles.Values)
            if (incoming.AllFiles.TryGetValue(oldFile.Path, out var newer) && newer.Path != oldFile.Path)
                throw new InvalidDataException("Ambiguous case-only file rename");
    }

    static void Preflight(string root, PortablePackage old, PortablePackage incoming)
    {
        VerifyFiles(root, old);
        foreach (var item in incoming.AllFiles.Values)
        {
            string target = FileAt(root, item.Path); UpdatePaths.NoReparse(target);
            if (Directory.Exists(target) || (!old.AllFiles.ContainsKey(item.Path) && File.Exists(target)))
                throw new InvalidDataException("Unmanaged collision: " + item.Path);
            // File ancestors are never overwritten to create directories.
            for (var dir = Path.GetDirectoryName(target); dir != null && !string.Equals(dir, root, StringComparison.OrdinalIgnoreCase); dir = Path.GetDirectoryName(dir))
                if (File.Exists(dir)) throw new InvalidDataException("Unmanaged file ancestor");
        }
    }
    public static void VerifyPreflight(string root, PortablePackage old, PortablePackage incoming) => Preflight(root, old, incoming);

    static void CopyDurable(string source, string destination, ManagedUpdateFile file)
    {
        VerifyFile(source, file); UpdatePaths.NoReparse(destination);
        Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
        using (var from = File.OpenRead(source)) using (var to = new FileStream(destination, FileMode.CreateNew, FileAccess.Write, FileShare.None))
        { from.CopyTo(to); to.Flush(flushToDisk: true); }
        VerifyFile(destination, file);
    }
    public static void CopyInventorySubset(string root, string destination, PortablePackage package, Func<string, bool> include)
    {
        foreach (var file in package.AllFiles.Values.Where(f => include(f.Path))) CopyDurable(FileAt(root, file.Path), FileAt(destination, file.Path), file);
    }

    [StructLayout(LayoutKind.Sequential)] struct FileInfoNative
    {
        public uint Attributes, CreatedLow, CreatedHigh, AccessLow, AccessHigh, WriteLow, WriteHigh, Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetFileInformationByHandle(SafeFileHandle handle, out FileInfoNative info);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern uint GetFinalPathNameByHandleW(SafeFileHandle handle, StringBuilder path, uint length, uint flags);
    static string Identity(FileStream stream, string path)
    {
        if (!GetFileInformationByHandle(stream.SafeFileHandle, out var info) || info.Links != 1 || (info.Attributes & 0x400) != 0) throw new InvalidDataException("Linked or unverifiable update file");
        var finalPath = new StringBuilder(32768);
        uint len = GetFinalPathNameByHandleW(stream.SafeFileHandle, finalPath, (uint)finalPath.Capacity, 0);
        if (len == 0 || len >= finalPath.Capacity || !string.Equals(finalPath.ToString(), "\\\\?\\"+Path.GetFullPath(path), StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("Update handle path mismatch");
        return $"{info.Volume:x8}-{info.IndexHigh:x8}{info.IndexLow:x8}";
    }
    static string Identity(string path) { using var f=File.OpenRead(path); return Identity(f,path); }
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern SafeFileHandle CreateFileW(string path,uint access,uint share,IntPtr security,uint disposition,uint flags,IntPtr template);
    [StructLayout(LayoutKind.Sequential)] struct DeleteDisposition { [MarshalAs(UnmanagedType.Bool)] public bool DeleteFile; }
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool SetFileInformationByHandle(SafeFileHandle handle,int infoClass,ref DeleteDisposition disposition,uint size);
    static void DeleteVerified(string target, ManagedUpdateFile expected, string? journalStage=null)
    {
        UpdatePaths.NoReparse(target);
        using var handle=CreateFileW(target,0x80010000,1,IntPtr.Zero,3,0x00200000,IntPtr.Zero); // READ|DELETE; no write/delete sharing; no reparse traversal
        if(handle.IsInvalid) throw new IOException("Managed file could not be locked for deletion");
        using var stream=new FileStream(handle,FileAccess.Read);
        string identity=Identity(stream,target);
        if(journalStage!=null){var rec=JsonSerializer.Deserialize<AppliedIdentity>(ReadSmallFile(JournalFile(journalStage,expected.Path),4096)) ?? throw new InvalidDataException("Missing update identity");if(rec.Path!=expected.Path || rec.Identity!=identity)throw new InvalidDataException("Unproven recovery target");}
        if(stream.Length!=expected.Size || Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant()!=expected.Sha256)throw new InvalidDataException("Managed deletion differs from inventory");
        var disposition=new DeleteDisposition{DeleteFile=true};
        if(!SetFileInformationByHandle(handle,4,ref disposition,(uint)Marshal.SizeOf<DeleteDisposition>()))throw new IOException("Managed deletion refused");
    }
    static string JournalFile(string stage, string relative) => Path.Combine(stage,"applied",Hash(Encoding.UTF8.GetBytes(relative)) + ".json");
    sealed record AppliedIdentity(string Path, string Identity);
    static void RecordIntent(string stage, string relative, string temporary)
    {
        string dest=JournalFile(stage,relative), dir=Path.GetDirectoryName(dest)!;
        UpdatePaths.NoReparse(dir); Directory.CreateDirectory(dir);
        string temp=dest+".tmp-"+Guid.NewGuid().ToString("N");
        using(var stream=new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None))
        { stream.Write(JsonSerializer.SerializeToUtf8Bytes(new AppliedIdentity(relative,Identity(temporary)))); stream.Flush(true); }
        File.Move(temp,dest,overwrite:false);
    }
    static void RequireApplied(string stage, ManagedUpdateFile item, string target)
    {
        var rec=JsonSerializer.Deserialize<AppliedIdentity>(ReadSmallFile(JournalFile(stage,item.Path),4096)) ?? throw new InvalidDataException("Missing update identity");
        if(rec.Path!=item.Path || rec.Identity!=Identity(target)) throw new InvalidDataException("Unproven recovery target; backup retained");
        VerifyFile(target,item);
    }
    static void AtomicCopy(string source, string target, ManagedUpdateFile file, ManagedUpdateFile? replaceExpected = null, string? journalStage = null, string? replaceJournalStage = null, Action? beforeReplace = null)
    {
        UpdatePaths.NoReparse(target);
        Directory.CreateDirectory(Path.GetDirectoryName(target)!);
        string temp = Path.Combine(Path.GetDirectoryName(target)!, ".mango-update-" + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            CopyDurable(source, temp, file);
            if (journalStage != null) RecordIntent(journalStage, file.Path, temp);
            beforeReplace?.Invoke(); // synthetic race injection only
            UpdatePaths.NoReparse(target);
            // Delete only the verified, locked former managed file. Never use
            // overwrite rename: a new file arriving at this name must survive.
            if (replaceExpected != null) DeleteVerified(target, replaceExpected, replaceJournalStage);
            File.Move(temp, target, overwrite: false);
        }
        finally { if (File.Exists(temp)) File.Delete(temp); }
    }
    static void WriteMarker(string root, string stage)
    {
        string marker = Path.Combine(root, UpdatePaths.Marker);
        UpdatePaths.NoReparse(marker);
        string temp = Path.Combine(root,".mango-update-marker-"+Guid.NewGuid().ToString("N")+".tmp");
        using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
        { byte[] bytes = Encoding.UTF8.GetBytes(stage); stream.Write(bytes); stream.Flush(flushToDisk: true); }
        File.Move(temp, marker, overwrite:false);
    }
    static void RequireMarker(string root, string stage)
    {
        var bytes = ReadSmallFile(Path.Combine(root, UpdatePaths.Marker), 4096);
        if (new UTF8Encoding(false, true).GetString(bytes) != stage) throw new InvalidDataException("Recovery stage marker mismatch");
    }
    static void ClearMarker(string root, string stage)
    {
        RequireMarker(root, stage);
        File.Delete(Path.Combine(root, UpdatePaths.Marker));
    }

    /// Called only after the parent process and original launcher have exited.
    /// `beforeMutation` is used exclusively by synthetic fault-injection tests.
    public static void Apply(string root, string stage, string incomingRoot, PortablePackage old, PortablePackage incoming, Action<int>? beforeMutation = null, Action? ensureIdle = null, Action<string>? beforeReplace = null)
    {
        root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        stage = Path.TrimEndingDirectorySeparator(Path.GetFullPath(stage));
        string backup = Path.Combine(stage, "backup");
        UpdatePaths.NoReparse(root); UpdatePaths.NoReparse(stage);
        if (Directory.Exists(backup)) throw new InvalidDataException("Backup directory already exists; recover rather than overwrite");
        if (File.Exists(Path.Combine(root, UpdatePaths.Marker))) throw new InvalidDataException("Pending update must be recovered first");
        Preflight(root, old, incoming); VerifyFiles(incomingRoot, incoming);
        Directory.CreateDirectory(backup); CopyInventorySubset(root, backup, old, _ => true);
        VerifyFiles(backup, old); // all backup bytes durable and checked before touching root
        ensureIdle?.Invoke();
        WriteMarker(root, stage);
        bool mutated = false;
        try
        {
            ensureIdle?.Invoke(); // marker now prevents new launcher invocations
            Preflight(root, old, incoming);
            int index = 0;
            foreach (var item in incoming.AllFiles.Values.OrderBy(f => f.Path.Equals("MANGOnotes.exe", StringComparison.OrdinalIgnoreCase) ? 1 : 0))
            {
                beforeMutation?.Invoke(++index);
                string target = FileAt(root, item.Path);
                bool known = old.AllFiles.TryGetValue(item.Path, out var previous);
                if (known) VerifyFile(target, previous!);
                else if (File.Exists(target) || Directory.Exists(target)) throw new InvalidDataException("Unexpected update collision");
                mutated = true;
                AtomicCopy(FileAt(incomingRoot, item.Path), target, item, replaceExpected: known ? previous : null, journalStage: stage, beforeReplace: beforeReplace == null ? null : () => beforeReplace(item.Path));
            }
            foreach (var item in old.AllFiles.Values.Where(f => !incoming.AllFiles.ContainsKey(f.Path)))
            {
                beforeMutation?.Invoke(++index);
                mutated = true;
                string target = FileAt(root, item.Path); DeleteVerified(target, item);
            }
            VerifyFiles(root, incoming);
            ClearMarker(root, stage);
        }
        catch
        {
            // Never attempt another destructive operation on an unknown file;
            // preserve marker+backups if recovery itself cannot be verified.
            if (mutated) Rollback(root, stage, old, incoming);
            else ClearMarker(root, stage);
            throw;
        }
    }

    public static void Rollback(string root, string stage, PortablePackage old, PortablePackage incoming)
    {
        root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        stage = Path.TrimEndingDirectorySeparator(Path.GetFullPath(stage));
        RequireMarker(root, stage);
        string backup = Path.Combine(stage, "backup");
        VerifyFiles(backup, old);
        // Reject unrelated replacements before writing anything, including a
        // user file created after an interrupted transaction.
        foreach (var item in old.AllFiles.Values)
        {
            string target = FileAt(root, item.Path); UpdatePaths.NoReparse(target);
            if (Directory.Exists(target)) throw new InvalidDataException("Recovery target collision");
            if (!File.Exists(target)) continue;
            string hash = UpdateTrust.FileSha256(target);
            if (hash == item.Sha256) continue;
            if (!incoming.AllFiles.TryGetValue(item.Path, out var newer) || hash != newer.Sha256)
                throw new InvalidDataException("Unexpected recovery target; backup retained");
            RequireApplied(stage, newer, target);
        }
        foreach (var item in incoming.AllFiles.Values.Where(f => !old.AllFiles.ContainsKey(f.Path)))
        {
            string target = FileAt(root, item.Path); UpdatePaths.NoReparse(target);
            if (Directory.Exists(target)) throw new InvalidDataException("Unexpected recovery directory");
            if (File.Exists(target)) RequireApplied(stage, item, target);
        }
        foreach (var item in old.AllFiles.Values.OrderBy(f => f.Path.Equals("MANGOnotes.exe", StringComparison.OrdinalIgnoreCase) ? 1 : 0))
        {
            string target = FileAt(root, item.Path);
            if (!File.Exists(target)) AtomicCopy(FileAt(backup, item.Path), target, item);
            else if (UpdateTrust.FileSha256(target) != item.Sha256)
            {
                if (!incoming.AllFiles.TryGetValue(item.Path, out var newer)) throw new InvalidDataException("Unknown recovery target");
                AtomicCopy(FileAt(backup, item.Path), target, item, replaceExpected: newer, replaceJournalStage: stage);
            }
        }
        foreach (var item in incoming.AllFiles.Values.Where(f => !old.AllFiles.ContainsKey(f.Path)))
        {
            string target = FileAt(root, item.Path); if (File.Exists(target)) DeleteVerified(target, item, stage);
        }
        VerifyFiles(root, old); ClearMarker(root, stage);
    }
}
