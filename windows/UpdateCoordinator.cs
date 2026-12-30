using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Folio;

internal sealed record UpdateArm(string Nonce, string PlanSha256, long ExpiresTicks);
internal sealed record PortableUpdatePlan(string Root, string Profile, string Asset, string ManifestBase64,
    string SignatureBase64, string KeyId, string CurrentTag, int ParentPid, long ParentStartedTicks, string? ManualConsentNonce);

/// The Flutter caller may request validation/staging, but never chooses an
/// install root or verification key. Application is armed only by successful
/// normal shutdown; a separate helper process waits for all app binaries to
/// be unlocked before touching managed files.
internal sealed class UpdateCoordinator
{
    const string PlanFile = "windows-update-plan.json";
    static readonly Regex StageName = new("^[A-Za-z0-9_-]{16,128}$", RegexOptions.CultureInvariant);
    readonly string root, profile;
    readonly bool portable, disabled;
    readonly SetupLayout? setup;
    readonly object gate = new();
    string? pendingStage, pendingConsentNonce;
    Version? pendingVersion;
    bool staging;
    int generation;

    public UpdateCoordinator(string root, string profile, bool portable, bool disabled)
    {
        this.root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        this.profile = Path.TrimEndingDirectorySeparator(Path.GetFullPath(profile));
        this.portable = portable;
        this.disabled = disabled;
        setup = !portable && !disabled ? SetupLayout.Resolve(this.root) : null;
    }
    public bool HasReady { get { lock (gate) return pendingStage != null; } }
    public static string CacheRoot => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MANGOnotes", "update");
    public string CacheDirectory()
    {
        if (disabled) throw new InvalidOperationException("Update cache unavailable in QA");
        string cache = CacheRoot; UpdatePaths.NoReparse(cache); Directory.CreateDirectory(cache); UpdatePaths.NoReparse(cache); return cache;
    }
    public static bool VerifyManifest(JsonElement args)
    {
        try
        {
            using var trust = UpdateTrust.Embedded();
            if (trust == null) return false;
            return trust.Verify(UpdateTrust.ManifestBytes(Required(args, "manifestBase64")), UpdateTrust.SignatureBytes(Required(args, "signatureBase64")), Required(args, "keyId"), UpdateTrust.ManifestMax);
        }
        catch { return false; }
    }
    static string Required(JsonElement obj, string name) => obj.GetProperty(name).GetString() ?? throw new InvalidDataException("Missing update value");
    static bool SamePath(string a, string b) => string.Equals(Path.TrimEndingDirectorySeparator(Path.GetFullPath(a)), Path.TrimEndingDirectorySeparator(Path.GetFullPath(b)), StringComparison.OrdinalIgnoreCase);
    static void ValidateRoot(string root, string profile, bool checkMarker)
    {
        if (!Directory.Exists(root) || SamePath(root, Path.GetPathRoot(root)!) || root.StartsWith("\\\\", StringComparison.Ordinal) || !SamePath(profile, Path.Combine(root, "portable-data")))
            throw new InvalidDataException("Manual update required for this installation/profile");
        var drive = new DriveInfo(Path.GetPathRoot(root)!);
        if (!drive.IsReady || drive.DriveType != DriveType.Fixed || !string.Equals(drive.DriveFormat, "NTFS", StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Manual update required on this volume");
        UpdatePaths.NoReparse(root); UpdatePaths.NoReparse(profile);
        UpdatePaths.NoReparse(Path.Combine(root, "portable.mode"));
        if (!File.Exists(Path.Combine(root, "portable.mode")) || (checkMarker && File.Exists(Path.Combine(root, UpdatePaths.Marker))))
            throw new InvalidDataException("Manual update required for unknown/in-progress package");
    }
    internal static string ValidateStage(string assetPath,string expectedAsset=UpdateTrust.PortableAsset)
    {
        string ready = Path.Combine(CacheRoot, "ready");
        string full = Path.GetFullPath(assetPath);
        string rel = Path.GetRelativePath(ready, full);
        var parts = rel.Split(Path.DirectorySeparatorChar);
        if (parts.Length != 2 || !StageName.IsMatch(parts[0]) || !parts[0].StartsWith("payload-stage-", StringComparison.Ordinal) || parts[1] != expectedAsset)
            throw new InvalidDataException("Unexpected update cache path");
        string stage = Path.Combine(ready, parts[0]);
        if (!full.StartsWith(Path.TrimEndingDirectorySeparator(Path.GetFullPath(ready)) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) || !File.Exists(full))
            throw new InvalidDataException("Update file outside ready cache");
        UpdatePaths.NoReparse(full); UpdatePaths.NoReparse(stage);
        return stage;
    }
    public object Capability()
    {
        string platform = portable ? "windows-portable" : "windows-setup";
        if (disabled || (!portable && setup==null)) return new { supported = false, platform, reason = "manualRequired" };
        try
        {
            if(setup!=null){SetupUpdate.Capability(setup,profile);return new{supported=true,platform,reason=""};}
            ValidateRoot(root, profile, checkMarker: true);
            using var trust = UpdateTrust.Embedded();
            if (trust == null) return new { supported = false, platform, reason = "publisherUnavailable" };
            // Quick local check; the stage operation verifies every old file.
            _ = PortableUpdate.Current(trust, root, verifyFiles: false);
            return new { supported = true, platform, reason = "" };
        }
        catch { return new { supported = false, platform, reason = "manualRequired" }; }
    }
    static void WriteDurable(string path, byte[] bytes)
    {
        UpdatePaths.NoReparse(path);
        using var f = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.Read);
        f.Write(bytes); f.Flush(flushToDisk: true);
    }
    public async Task<object> StageAsync(JsonElement args)
    {
        if (disabled || (!portable && setup==null)) return new { ready = false, reason = "manualRequired" };
        Version authorizedVersion;
        string consentNonce;
        try {
            authorizedVersion = UpdateTrust.ParseVersion(Required(args, "versionName"));
            consentNonce = Required(args, "manualConsentNonce");
            if (!UpdateConsent.Authorized(profile, authorizedVersion, consentNonce)) return new { ready = false, reason = "manualRequired" };
        } catch { return new { ready = false, reason = "manualRequired" }; }
        int token;
        lock (gate)
        {
            if (staging || pendingStage != null) return new { ready = false, reason = "alreadyPending" };
            staging = true; token = ++generation;
        }
        try
        {
            // Clone before crossing to a worker: the Flutter JSON document is
            // scoped to the original native message.
            var request = args.Clone();
            string stage = await Task.Run(() => Prepare(request));
            lock (gate)
            {
                if (token != generation || !UpdateConsent.Authorized(profile, authorizedVersion, consentNonce)) return new { ready = false, reason = "cancelled" };
                pendingStage = stage; pendingVersion = authorizedVersion; pendingConsentNonce = consentNonce;
            }
            return new { ready = true, reason = "" };
        }
        catch { return new { ready = false, reason = "verificationFailed" }; }
        finally { lock (gate) staging = false; }
    }
    public bool Cancel()
    {
        lock (gate) { ++generation; pendingStage = null; pendingVersion = null; pendingConsentNonce = null; return true; }
    }
    string Prepare(JsonElement args)
    {
        if(setup!=null)return SetupUpdate.Prepare(setup,profile,args);
        if (Required(args, "platform") != "windows-portable") throw new InvalidDataException("Unsupported platform");
        ValidateRoot(root, profile, checkMarker: true);
        using var trust = UpdateTrust.Embedded() ?? throw new CryptographicException("Publisher unavailable");
        string asset = Path.GetFullPath(Required(args, "stagedPath")); string stage = ValidateStage(asset);
        string manifest64 = Required(args, "manifestBase64"), signature64 = Required(args, "signatureBase64"), keyId = Required(args, "keyId");
        SignedUpdate release = trust.ParseRelease(UpdateTrust.ManifestBytes(manifest64), UpdateTrust.SignatureBytes(signature64), keyId, "windows-portable");
        // Never trust the caller's copies of signed metadata.
        if (Required(args, "sha256") != release.Asset.Sha256 || args.GetProperty("size").GetInt64() != release.Asset.Size ||
            UpdateTrust.ParseVersion(Required(args, "versionName")) != release.Version || args.GetProperty("databaseSchema").GetInt32() != release.DatabaseSchema ||
            Required(args, "packageManifestSha256") != release.Asset.PackageManifestSha256) throw new InvalidDataException("Update metadata mismatch");
        var current = PortableUpdate.Current(trust, root);
        var next = PortableUpdate.ReadArchive(trust, release, asset);
        PortableUpdate.Compatible(current, next, release);
        if (!UpdateConsent.Authorized(profile, release.Version, Required(args, "manualConsentNonce"), current.Inventory.DatabaseSchema)) throw new InvalidDataException("Manual authorization/schema mismatch");
        PortableUpdate.VerifyPreflight(root, current, next);
        long needed = checked(current.AllFiles.Values.Sum(f => f.Size) + next.AllFiles.Values.Sum(f => f.Size) + current.AllFiles.Values.Where(f => f.Path.StartsWith("runtime/", StringComparison.Ordinal)).Sum(f=>f.Size) + 128L*1024*1024);
        if (new DriveInfo(Path.GetPathRoot(stage)!).AvailableFreeSpace < needed || new DriveInfo(Path.GetPathRoot(root)!).AvailableFreeSpace < next.AllFiles.Values.Max(f=>f.Size) + 64L*1024*1024)
            throw new IOException("Insufficient space for verified backup");
        string helper = Path.Combine(stage, "helper");
        if (Directory.Exists(helper)) throw new InvalidDataException("Helper staging already exists");
        Directory.CreateDirectory(helper);
        // A separate runtime is necessary because the original runtime itself
        // is managed and may be replaced. Copy only files verified against the
        // current signed inventory, never user notes/settings.
        PortableUpdate.CopyInventorySubset(root, helper, current, path => path.StartsWith("runtime/", StringComparison.Ordinal) ||
            (!path.Contains('/') && (path.EndsWith(".dll", StringComparison.OrdinalIgnoreCase) || path is "MANGOnotes.deps.json" or "MANGOnotes.runtimeconfig.json")));
        using var self = Process.GetCurrentProcess();
        var plan = new PortableUpdatePlan(root, profile, asset, manifest64, signature64, keyId, current.Inventory.Tag, self.Id, self.StartTime.ToUniversalTime().Ticks, Required(args, "manualConsentNonce"));
        WriteDurable(Path.Combine(stage, PlanFile), JsonSerializer.SerializeToUtf8Bytes(plan));
        WriteDurable(Path.Combine(stage, "RECOVERY.txt"), Encoding.UTF8.GetBytes("If an interrupted update leaves MANGOnotes-update.pending in the portable folder, close all Mango windows. Run the recovery command below from this private cache. It restores only previously signed managed application files; portable-data is never modified. Never remove this stage while the pending marker exists. After a successful verified update and normal launch of the updated application, with no pending marker, this completed stage may be removed manually.\r\n\r\n\"" + Path.Combine(helper, "runtime", "dotnet.exe") + "\" \"" + Path.Combine(helper, "MANGOnotes.dll") + "\" --recover-update-plan \"" + stage + "\"\r\n"));
        return stage;
    }

    /// Called only when the WindowManager completed all safe flushes and closed
    /// every Flutter window on an ordinary user exit. No installer is launched
    /// while the app is running and no process is terminated by this code.
    public bool LaunchAfterFlushedExit()
    {
        string? stage, consentNonce;
        Version? authorizedVersion;
        lock (gate) { stage = pendingStage; consentNonce = pendingConsentNonce; authorizedVersion = pendingVersion; pendingStage = null; pendingConsentNonce = null; pendingVersion = null; ++generation; }
        if (stage == null || disabled || authorizedVersion == null || !UpdateConsent.Authorized(profile, authorizedVersion, consentNonce)) return false;
        try
        {
            UpdatePaths.NoReparse(stage);
            string helper = Path.Combine(stage, "helper");
            using var trust = UpdateTrust.Embedded() ?? throw new CryptographicException("Publisher unavailable");
            if(setup!=null){if(!SetupUpdate.VerifyBeforeLaunch(setup,profile,stage,trust,authorizedVersion,consentNonce))return false;}
            else
            {
                var current = PortableUpdate.Current(trust, root);
                var plan = JsonSerializer.Deserialize<PortableUpdatePlan>(PortableUpdate.ReadSmallFile(Path.Combine(stage, PlanFile),128*1024)) ?? throw new InvalidDataException("Missing update plan");
                var release = trust.ParseRelease(UpdateTrust.ManifestBytes(plan.ManifestBase64), UpdateTrust.SignatureBytes(plan.SignatureBase64), plan.KeyId, "windows-portable");
                if (!SamePath(plan.Root,root) || !SamePath(plan.Profile,profile) || !SamePath(plan.Asset,Path.Combine(stage,UpdateTrust.PortableAsset)) || plan.CurrentTag != current.Inventory.Tag || release.Version != authorizedVersion || plan.ManualConsentNonce != consentNonce || !UpdateConsent.Authorized(profile, release.Version, plan.ManualConsentNonce, current.Inventory.DatabaseSchema)) return false;
                foreach (var file in current.AllFiles.Values.Where(f => f.Path.StartsWith("runtime/", StringComparison.Ordinal) || (!f.Path.Contains('/') && (f.Path.EndsWith(".dll", StringComparison.OrdinalIgnoreCase) || f.Path is "MANGOnotes.deps.json" or "MANGOnotes.runtimeconfig.json"))))
                    PortableUpdate.VerifyFile(Path.Combine(helper, file.Path.Replace('/', Path.DirectorySeparatorChar)), file);
            }
            var start = new ProcessStartInfo(Path.Combine(helper, "runtime", "dotnet.exe")) { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = helper, WindowStyle = ProcessWindowStyle.Hidden };
            start.ArgumentList.Add(Path.Combine(helper, "MANGOnotes.dll"));
            string nonce = Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
            string planHash = UpdateTrust.FileSha256(Path.Combine(stage, setup!=null?SetupUpdate.PlanFile:PlanFile));
            WriteDurable(Path.Combine(stage, "armed.json"), JsonSerializer.SerializeToUtf8Bytes(new UpdateArm(nonce, planHash, DateTime.UtcNow.AddMinutes(5).Ticks)));
            start.ArgumentList.Add("--apply-update-plan"); start.ArgumentList.Add(stage); start.ArgumentList.Add(nonce);
            foreach (string name in start.Environment.Keys.Where(k => k.StartsWith("DOTNET_", StringComparison.OrdinalIgnoreCase) || k.StartsWith("CORECLR_", StringComparison.OrdinalIgnoreCase) || k.StartsWith("COR_", StringComparison.OrdinalIgnoreCase)).ToArray()) start.Environment.Remove(name);
            start.Environment["DOTNET_ROOT"] = Path.Combine(helper, "runtime");
            start.Environment["DOTNET_ROOT_X64"] = Path.Combine(helper, "runtime");
            start.Environment["DOTNET_MULTILEVEL_LOOKUP"] = "0";
            using var process = Process.Start(start);
            return process != null;
        }
        catch { return false; }
    }

    internal static bool RootBusy(string root)
    {
        foreach (var name in new[] { "MANGOnotes", "dotnet" })
        {
            foreach (var process in Process.GetProcessesByName(name))
            {
                using (process)
                {
                    if (process.Id == Environment.ProcessId || process.HasExited) continue;
                    try
                    {
                        string? path = process.MainModule?.FileName;
                        if (path == null) return true;
                        if (SamePath(path, Path.Combine(root,"MANGOnotes.exe")) || SamePath(path, Path.Combine(root,"runtime","dotnet.exe")) || Path.GetFullPath(path).StartsWith(Path.Combine(root,"versions")+Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase)) return true;
                    }
                    catch { if (!process.HasExited) return true; }
                }
            }
        }
        return false;
    }
    internal static void WaitForParent(string root,int parentPid,long parentStartedTicks)
    {
        try
        {
            using var parent = Process.GetProcessById(parentPid);
            if (parent.StartTime.ToUniversalTime().Ticks == parentStartedTicks && !parent.WaitForExit(60000)) throw new IOException("Mango is still running");
        }
        catch (ArgumentException) { }
        // The root Rust launcher waits for the managed host and may still hold
        // its own executable open for a brief interval. Never kill it.
        var deadline = DateTime.UtcNow.AddSeconds(15);
        while (RootBusy(root)) { if (DateTime.UtcNow >= deadline) throw new IOException("Mango binaries are still in use"); Thread.Sleep(250); }
    }
    internal static void WriteStatus(string stage, string status)
    {
        // Best effort, diagnostic state only (no note paths/content/credentials).
        try { WriteDurable(Path.Combine(stage, "status-"+Guid.NewGuid().ToString("N")+".txt"), Encoding.UTF8.GetBytes(status)); }
        catch { }
    }
    internal static void ConsumeArm(string stage, string? nonce, byte[] planBytes)
    {
        if (nonce == null || nonce.Length != 64) throw new InvalidDataException("Missing update authority");
        string armed = Path.Combine(stage, "armed.json"), consumed = Path.Combine(stage, "consumed.json");
        UpdatePaths.NoReparse(armed); UpdatePaths.NoReparse(consumed);
        var arm = JsonSerializer.Deserialize<UpdateArm>(PortableUpdate.ReadSmallFile(armed, 1024)) ?? throw new InvalidDataException("Missing update authority");
        if (arm.Nonce != nonce || arm.ExpiresTicks < DateTime.UtcNow.Ticks || arm.ExpiresTicks > DateTime.UtcNow.AddMinutes(5).Ticks || arm.PlanSha256 != Convert.ToHexString(SHA256.HashData(planBytes)).ToLowerInvariant())
            throw new InvalidDataException("Stale or mismatched update authority");
        File.Move(armed, consumed, overwrite: false); // exactly one helper may consume
    }
    public static int RunHelper(string stageArg, bool recover, string? nonce)
    {
        string? stage = null;
        try
        {
            string candidateStage = Path.GetFullPath(stageArg);
            if(File.Exists(Path.Combine(candidateStage,SetupUpdate.PlanFile)))return SetupUpdate.RunHelper(candidateStage,recover,nonce);
            stage = ValidateStage(Path.Combine(candidateStage, UpdateTrust.PortableAsset));
            if (!SamePath(stage, candidateStage)) throw new InvalidDataException("Invalid stage");
            var planBytes = PortableUpdate.ReadSmallFile(Path.Combine(stage, PlanFile), 128*1024);
            if (!recover) ConsumeArm(stage, nonce, planBytes);
            var plan = JsonSerializer.Deserialize<PortableUpdatePlan>(planBytes) ?? throw new InvalidDataException("Missing update plan");
            if (!SamePath(plan.Asset, Path.Combine(stage, UpdateTrust.PortableAsset))) throw new InvalidDataException("Invalid plan artifact");
            ValidateRoot(plan.Root, plan.Profile, checkMarker: !recover);
            using var trust = UpdateTrust.Embedded() ?? throw new CryptographicException("Publisher unavailable");
            var release = trust.ParseRelease(UpdateTrust.ManifestBytes(plan.ManifestBase64), UpdateTrust.SignatureBytes(plan.SignatureBase64), plan.KeyId, "windows-portable");
            WaitForParent(plan.Root,plan.ParentPid,plan.ParentStartedTicks);
            using var rootLease = UpdateRootLease.Acquire(plan.Root, exclusive: true);
            Action ensureIdle = () => { if (RootBusy(plan.Root)) throw new IOException("Mango binaries in use"); };
            if (recover)
            {
                var old = PortableUpdate.Current(trust, Path.Combine(stage, "backup"));
                var next = PortableUpdate.ReadArchive(trust, release, plan.Asset);
                if (old.Inventory.Tag != plan.CurrentTag) throw new InvalidDataException("Old recovery version mismatch");
                PortableUpdate.Compatible(old, next, release); ensureIdle();
                PortableUpdate.Rollback(plan.Root, stage, old, next);
                WriteStatus(stage, "recovered");
            }
            else
            {
                if (!UpdateConsent.Authorized(plan.Profile, release.Version, plan.ManualConsentNonce)) throw new InvalidDataException("Manual update not authorized");
                var old = PortableUpdate.Current(trust, plan.Root);
                if (old.Inventory.Tag != plan.CurrentTag) throw new InvalidDataException("Current version changed");
                string incoming = Path.Combine(stage, "incoming-" + Guid.NewGuid().ToString("N"));
                var next = PortableUpdate.ReadArchive(trust, release, plan.Asset, incoming);
                PortableUpdate.Compatible(old, next, release);
                if (!UpdateConsent.Authorized(plan.Profile, release.Version, plan.ManualConsentNonce, old.Inventory.DatabaseSchema)) throw new InvalidDataException("Manual update not authorized or schema mismatch");
                PortableUpdate.Apply(plan.Root, stage, incoming, old, next, ensureIdle: ensureIdle);
                WriteStatus(stage, "installed");
            }
            return 0;
        }
        catch { if (stage != null) WriteStatus(stage, "manual recovery or retry required; no profile changed"); return 1; }
    }
}
