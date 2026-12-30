using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Security.Principal;
using System.Text.RegularExpressions;

namespace Folio;

internal sealed record SetupUpdatePlan(string Root,string Profile,string CurrentTag,string TargetTag,string UninstallerName,
    string ManifestBase64,string SignatureBase64,string KeyId,string RecoveryManifestBase64,string RecoverySignatureBase64,string RecoveryKeyId,
    int ParentPid,long ParentStartedTicks,string? ManualConsentNonce);

/// The Inno installer creates an immutable new version; only the external
/// verified helper may switch the stable launch pointer. Old payloads and
/// unknown files are never deleted or overwritten by recovery.
internal static class SetupUpdate
{
    public const string PlanFile="setup-update-plan.json";
    const string TargetInventory="target-inventory.json", RecoveryInventory="recovery-inventory.json";
    static string Required(JsonElement obj,string name)=>obj.GetProperty(name).GetString()??throw new InvalidDataException("Missing Setup update value");
    static string AssetPath(string stage)=>Path.Combine(stage,UpdateTrust.SetupAsset);
    static string RecoveryPath(string stage)=>Path.Combine(stage,"recovery",UpdateTrust.SetupAsset);
    static string Hash(byte[] bytes)=>Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
    static ManagedUpdateFile AssetFile(SignedUpdate release)=>new(release.Asset.Name,release.Asset.Size,release.Asset.Sha256);
    static string EmbeddedInventory(string root,string tag)=>Path.Combine(SetupLayout.VersionPath(root,tag),SetupLayout.InventoryName);
    static string Relative(string root,string path)=>Path.GetRelativePath(root,path).Replace(Path.DirectorySeparatorChar,'/');
    static bool IsElevated(){using var identity=WindowsIdentity.GetCurrent();return new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);}

    public static void ValidateRoot(string root,string profile,bool checkMarker)
    {
        if(IsElevated()||!Directory.Exists(root)||SetupLayout.SamePath(root,Path.GetPathRoot(root)!)||root.StartsWith("\\\\",StringComparison.Ordinal)||
           !SetupLayout.SamePath(profile,Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),"Folio")))
            throw new InvalidDataException("Setup automatic update requires current-user install/profile");
        var drive=new DriveInfo(Path.GetPathRoot(root)!);
        if(!drive.IsReady||drive.DriveType!=DriveType.Fixed||!string.Equals(drive.DriveFormat,"NTFS",StringComparison.OrdinalIgnoreCase))throw new InvalidDataException("Setup update requires fixed NTFS");
        UpdatePaths.NoReparse(root);UpdatePaths.NoReparse(profile);UpdatePaths.NoReparse(Path.Combine(root,"versions"));
        SetupRegistration.RejectMachineRegistration();
        string portable=Path.Combine(root,"portable.mode"),portableData=Path.Combine(root,"portable-data");UpdatePaths.NoReparse(portable);UpdatePaths.NoReparse(portableData);
        if(File.Exists(portable)||Directory.Exists(portable)||File.Exists(portableData)||Directory.Exists(portableData))throw new InvalidDataException("Portable and Setup roots must be distinct");
        if(!File.Exists(Path.Combine(root,".mango-update-root.lock"))||!File.Exists(Path.Combine(root,SetupLayout.PointerName))||
           (checkMarker&&(File.Exists(Path.Combine(root,UpdatePaths.Marker))||Directory.Exists(Path.Combine(root,UpdatePaths.Marker)))))throw new InvalidDataException("Versioned Setup not ready");
    }
    public static void Capability(SetupLayout layout,string profile)
    {
        ValidateRoot(layout.Root,profile,true);SetupRegistration.Validate(layout.Root,layout.Tag);
        if(!File.Exists(EmbeddedInventory(layout.Root,layout.Tag)))throw new InvalidDataException("Signed Setup inventory unavailable");
        using var trust=UpdateTrust.Embedded()??throw new CryptographicException("Publisher unavailable");
    }
    static SignedUpdate ParseArgs(UpdateTrust trust,JsonElement args)
    {
        if(Required(args,"platform")!="windows-setup")throw new InvalidDataException("Wrong Setup platform");
        var release=trust.ParseRelease(UpdateTrust.ManifestBytes(Required(args,"manifestBase64")),UpdateTrust.SignatureBytes(Required(args,"signatureBase64")),Required(args,"keyId"),"windows-setup");
        if(Required(args,"sha256")!=release.Asset.Sha256||args.GetProperty("size").GetInt64()!=release.Asset.Size||UpdateTrust.ParseVersion(Required(args,"versionName"))!=release.Version||args.GetProperty("databaseSchema").GetInt32()!=release.DatabaseSchema||Required(args,"packageManifestSha256")!=release.Asset.PackageManifestSha256)throw new InvalidDataException("Setup signed metadata mismatch");
        return release;
    }
    public static void VerifyInstalled(string root,ManagedUpdateInventory inventory,byte[] inventoryBytes)
    {
        string payload=SetupLayout.VersionPath(root,inventory.Tag);UpdatePaths.NoReparse(payload);
        if(!PortableUpdate.ReadSmallFile(EmbeddedInventory(root,inventory.Tag),1024*1024).SequenceEqual(inventoryBytes))throw new InvalidDataException("Embedded Setup inventory differs");
        foreach(var file in inventory.Files.Values)PortableUpdate.VerifyFile(UpdatePaths.Under(root,file.Path),file);
        // Immutable payload is exhaustive. Do not touch unrelated legacy root files.
        var pending=new Stack<string>();pending.Push(payload);
        var seen=new HashSet<string>(StringComparer.OrdinalIgnoreCase);int visited=0;
        while(pending.Count>0)
        {
            string dir=pending.Pop();UpdatePaths.NoReparse(dir);
            foreach(string path in Directory.EnumerateFileSystemEntries(dir))
            {
                if(++visited>24000||Relative(root,path).Length>600)throw new InvalidDataException("Oversized Setup payload tree");
                UpdatePaths.NoReparse(path);
                if(Directory.Exists(path)){pending.Push(path);continue;}
                if(SetupLayout.SamePath(path,EmbeddedInventory(root,inventory.Tag)))continue;
                string rel=Relative(root,path);
                if(!inventory.Files.TryGetValue(rel,out var file)||file.Path!=rel||!seen.Add(rel))throw new InvalidDataException("Unknown file in immutable Setup payload");
            }
        }
        if(seen.Count!=inventory.Files.Count-2)throw new InvalidDataException("Incomplete Setup payload");
    }
    internal static void Compatible(ManagedUpdateInventory old,ManagedUpdateInventory next,SignedUpdate release)
    {
        if(old.Version>=next.Version||old.Version<release.MinimumUpdater||old.DatabaseSchema!=next.DatabaseSchema)throw new InvalidDataException("Setup version/schema requires manual update");
        foreach(string path in new[]{"MANGOnotes.exe",SetupLayout.RootIcon})
        {var a=old.Files[path];var b=next.Files[path];if(a.Sha256!=b.Sha256||a.Size!=b.Size)throw new InvalidDataException("Stable launcher/icon changed; manual update required");}
    }
    static IEnumerable<(ManagedUpdateFile File,string Relative)> HelperFiles(ManagedUpdateInventory old)
    {
        string prefix="versions/"+old.Tag+"/";
        foreach(var file in old.Files.Values.Where(f=>f.Path.StartsWith(prefix,StringComparison.Ordinal)))
        {
            string rel=file.Path[prefix.Length..];
            if(rel.StartsWith("runtime/",StringComparison.Ordinal)||(!rel.Contains('/')&&(rel.EndsWith(".dll",StringComparison.OrdinalIgnoreCase)||rel is "MANGOnotes.deps.json" or "MANGOnotes.runtimeconfig.json")))yield return(file,rel);
        }
    }
    static void CopyVerified(string source,string destination,ManagedUpdateFile expected)
    {
        PortableUpdate.VerifyFile(source,expected);UpdatePaths.NoReparse(destination);Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
        using(var input=File.OpenRead(source))using(var output=new FileStream(destination,FileMode.CreateNew,FileAccess.Write,FileShare.None)){input.CopyTo(output);output.Flush(true);}
        PortableUpdate.VerifyFile(destination,expected);
    }
    static void WriteNew(string path,byte[] bytes){UpdatePaths.NoReparse(path);using var f=new FileStream(path,FileMode.CreateNew,FileAccess.Write,FileShare.None);f.Write(bytes);f.Flush(true);}
    static byte[] ReadInventory(string stage,string name)=>PortableUpdate.ReadSmallFile(Path.Combine(stage,name),1024*1024);
    internal static void RequireFreshVersion(string root,string tag)
    {
        string path=SetupLayout.VersionPath(root,tag);UpdatePaths.NoReparse(path);
        try{_ = File.GetAttributes(path);throw new InvalidDataException("Candidate Setup path already exists; manual repair required");}
        catch(FileNotFoundException){}catch(DirectoryNotFoundException){}
    }
    public static string Prepare(SetupLayout layout,string profile,JsonElement args)
    {
        ValidateRoot(layout.Root,profile,true);string uninstaller=SetupRegistration.Validate(layout.Root,layout.Tag);
        using var trust=UpdateTrust.Embedded()??throw new CryptographicException("Publisher unavailable");
        var target=ParseArgs(trust,args);var recoveryArgs=args.GetProperty("recovery");var previous=ParseArgs(trust,recoveryArgs);
        if(previous.Tag!=layout.Tag)throw new InvalidDataException("Recovery Setup not exact installed release");
        string asset=Path.GetFullPath(Required(args,"stagedPath"));string stage=UpdateCoordinator.ValidateStage(asset,UpdateTrust.SetupAsset);
        string oldAsset=Path.GetFullPath(Required(recoveryArgs,"stagedPath"));var recoveryStage=UpdateCoordinator.ValidateStage(oldAsset,UpdateTrust.SetupAsset);
        if(SetupLayout.SamePath(stage,recoveryStage))throw new InvalidDataException("Recovery and target staging must differ");
        var targetBytes=UpdateTrust.SetupInventoryBytes(Required(args,"setupInventoryBase64"));var previousBytes=UpdateTrust.SetupInventoryBytes(Required(recoveryArgs,"setupInventoryBase64"));
        var old=trust.ParseSetupInventory(previousBytes,previous);var next=trust.ParseSetupInventory(targetBytes,target);
        Compatible(old,next,target);VerifyInstalled(layout.Root,old,previousBytes);RequireFreshVersion(layout.Root,next.Tag);
        if(!UpdateConsent.Authorized(profile,target.Version,Required(args,"manualConsentNonce"),old.DatabaseSchema))throw new InvalidDataException("Manual authorization/schema mismatch");
        PortableUpdate.VerifyFile(asset,AssetFile(target));PortableUpdate.VerifyFile(oldAsset,AssetFile(previous));
        long needed=checked(HelperFiles(old).Sum(x=>x.File.Size)+previous.Asset.Size+128L*1024*1024);
        if(new DriveInfo(Path.GetPathRoot(stage)!).AvailableFreeSpace<needed||new DriveInfo(Path.GetPathRoot(layout.Root)!).AvailableFreeSpace<next.Files.Values.Sum(f=>f.Size)+128L*1024*1024)throw new IOException("Insufficient space for Setup and recovery");
        string helper=Path.Combine(stage,"helper");if(Directory.Exists(helper))throw new InvalidDataException("Helper staging exists");Directory.CreateDirectory(helper);
        foreach(var (file,rel) in HelperFiles(old))CopyVerified(UpdatePaths.Under(layout.Root,file.Path),UpdatePaths.Under(helper,rel),file);
        CopyVerified(oldAsset,RecoveryPath(stage),AssetFile(previous));WriteNew(Path.Combine(stage,TargetInventory),targetBytes);WriteNew(Path.Combine(stage,RecoveryInventory),previousBytes);
        using var self=Process.GetCurrentProcess();var plan=new SetupUpdatePlan(layout.Root,profile,old.Tag,next.Tag,uninstaller,Required(args,"manifestBase64"),Required(args,"signatureBase64"),Required(args,"keyId"),Required(recoveryArgs,"manifestBase64"),Required(recoveryArgs,"signatureBase64"),Required(recoveryArgs,"keyId"),self.Id,self.StartTime.ToUniversalTime().Ticks,Required(args,"manualConsentNonce"));
        WriteNew(Path.Combine(stage,PlanFile),JsonSerializer.SerializeToUtf8Bytes(plan));
        WriteNew(Path.Combine(stage,"RECOVERY.txt"),Encoding.UTF8.GetBytes("If a Setup update was interrupted, close all Mango windows. Recovery repairs only the exact previously signed Setup registration and keeps all previous version payloads and notes. If Setup is still running, wait; never force-close the installer. An unknown launch journal requires manual assistance. Never remove this stage while the pending marker exists. After a verified successful update and normal launch of the updated app, with no pending marker, this completed stage may be removed manually. Run:\r\n\r\n\""+Path.Combine(helper,"runtime","dotnet.exe")+"\" \""+Path.Combine(helper,"MANGOnotes.dll")+"\" --recover-update-plan \""+stage+"\"\r\n"));
        return stage;
    }
    sealed record VerifiedPlan(SetupUpdatePlan Plan,SignedUpdate Target,SignedUpdate Previous,ManagedUpdateInventory Old,ManagedUpdateInventory Next,byte[] OldBytes,byte[] NewBytes);
    static VerifiedPlan VerifyPlan(string stage,byte[] planBytes,UpdateTrust trust)
    {
        var p=JsonSerializer.Deserialize<SetupUpdatePlan>(planBytes)??throw new InvalidDataException("Missing Setup plan");
        var target=trust.ParseRelease(UpdateTrust.ManifestBytes(p.ManifestBase64),UpdateTrust.SignatureBytes(p.SignatureBase64),p.KeyId,"windows-setup");
        var previous=trust.ParseRelease(UpdateTrust.ManifestBytes(p.RecoveryManifestBase64),UpdateTrust.SignatureBytes(p.RecoverySignatureBase64),p.RecoveryKeyId,"windows-setup");
        var oldBytes=ReadInventory(stage,RecoveryInventory);var newBytes=ReadInventory(stage,TargetInventory);var old=trust.ParseSetupInventory(oldBytes,previous);var next=trust.ParseSetupInventory(newBytes,target);
        if(p.CurrentTag!=old.Tag||p.TargetTag!=next.Tag)throw new InvalidDataException("Setup plan identity mismatch");Compatible(old,next,target);
        PortableUpdate.VerifyFile(AssetPath(stage),AssetFile(target));PortableUpdate.VerifyFile(RecoveryPath(stage),AssetFile(previous));
        return new(p,target,previous,old,next,oldBytes,newBytes);
    }
    public static bool VerifyBeforeLaunch(SetupLayout layout,string profile,string stage,UpdateTrust trust,Version authorizedVersion,string? consentNonce)
    {
        var v=VerifyPlan(stage,PortableUpdate.ReadSmallFile(Path.Combine(stage,PlanFile),256*1024),trust);
        if(!SetupLayout.SamePath(layout.Root,v.Plan.Root)||!SetupLayout.SamePath(profile,v.Plan.Profile)||layout.Tag!=v.Old.Tag||v.Target.Version!=authorizedVersion||v.Plan.ManualConsentNonce!=consentNonce||!UpdateConsent.Authorized(profile,v.Target.Version,v.Plan.ManualConsentNonce,v.Old.DatabaseSchema))return false;
        ValidateRoot(layout.Root,profile,true);RequireUninstaller(layout.Root,layout.Tag,v.Plan.UninstallerName);VerifyInstalled(layout.Root,v.Old,v.OldBytes);RequireFreshVersion(layout.Root,v.Next.Tag);
        foreach(var(file,rel)in HelperFiles(v.Old))PortableUpdate.VerifyFile(UpdatePaths.Under(Path.Combine(stage,"helper"),rel),file);
        return true;
    }
    static void WriteMarker(string root,string stage)
    {string path=Path.Combine(root,UpdatePaths.Marker),temp=Path.Combine(root,".mango-update-marker-"+Guid.NewGuid().ToString("N")+".tmp");WriteNew(temp,Encoding.UTF8.GetBytes(stage));File.Move(temp,path,overwrite:false);}
    static void RequireMarker(string root,string stage)
    {if(new UTF8Encoding(false,true).GetString(PortableUpdate.ReadSmallFile(Path.Combine(root,UpdatePaths.Marker),4096))!=stage)throw new InvalidDataException("Setup marker mismatch");}
    static void ClearMarker(string root,string stage){RequireMarker(root,stage);File.Delete(Path.Combine(root,UpdatePaths.Marker));}
    internal sealed record InstallerIntent(string Token,string Mode,long CreatedTicks);
    internal sealed record InstallerStarted(string Token,int Pid,long StartTicks);
    internal sealed record InstallerFinished(string Token,int ExitCode);
    static readonly Regex FlightToken=new("^[0-9a-f]{32}$",RegexOptions.CultureInvariant);
    static string FlightPath(string stage,string token,string state)=>Path.Combine(stage,"installer-flight-"+token+"."+state+".json");
    static void RequireNoSetupMutex()
    {
        foreach(string name in new[]{"MANGOnotes.Setup.Versioned",@"Global\MANGOnotes.Setup.Versioned"})
        {
            if(Mutex.TryOpenExisting(name,out var mutex)){mutex.Dispose();throw new IOException("Setup installer still running");}
        }
    }
    internal static void RequireNoInstallerInFlight(string stage,Action? checkMutex=null)
    {
        checkMutex??=RequireNoSetupMutex;checkMutex();
        foreach(var file in Directory.EnumerateFiles(stage,"installer-flight-*.intent.json",SearchOption.TopDirectoryOnly))
        {
            var intent=JsonSerializer.Deserialize<InstallerIntent>(PortableUpdate.ReadSmallFile(file,4096))??throw new InvalidDataException("Invalid Setup launch journal");
            if(!FlightToken.IsMatch(intent.Token)||!SetupLayout.SamePath(file,FlightPath(stage,intent.Token,"intent"))||intent.Mode is not ("setup" or "repair"))throw new InvalidDataException("Unknown Setup launch journal");
            string finished=FlightPath(stage,intent.Token,"finished");
            string started=FlightPath(stage,intent.Token,"started");
            // A crash between CreateProcess and the durable PID write is not
            // evidence that nothing launched. Keep the marker; never guess.
            if(!File.Exists(started))throw new InvalidDataException("Unknown interrupted Setup launch; manual recovery required");
            var live=JsonSerializer.Deserialize<InstallerStarted>(PortableUpdate.ReadSmallFile(started,4096));
            if(live?.Token!=intent.Token||live.Pid<=0||live.StartTicks<=0)throw new InvalidDataException("Invalid Setup process journal");
            try{using var process=Process.GetProcessById(live.Pid);if(!process.HasExited&&process.StartTime.ToUniversalTime().Ticks==live.StartTicks)throw new IOException("Recorded Setup process still running");}
            catch(ArgumentException){}
            if(File.Exists(finished)){var done=JsonSerializer.Deserialize<InstallerFinished>(PortableUpdate.ReadSmallFile(finished,4096));if(done?.Token!=intent.Token)throw new InvalidDataException("Invalid Setup completion journal");continue;}
            // An orphaned Inno internal child holds the installer mutex. A
            // short grace period also covers wrapper-to-child startup.
            if(DateTime.UtcNow.Ticks-live.StartTicks<TimeSpan.FromSeconds(60).Ticks)throw new IOException("Interrupted Setup launch still settling; retry recovery later");
            checkMutex();
        }
        checkMutex();
    }
    static int RunInstaller(string stage,string root,string file,SignedUpdate release,bool repair,string expectedPointer)
    {
        RequireNoInstallerInFlight(stage);
        PortableUpdate.VerifyFile(file,AssetFile(release));
        // Keep exact signed executable locked against writes/deletion through execution.
        using var locked=new FileStream(file,FileMode.Open,FileAccess.Read,FileShare.Read);
        if(locked.Length!=release.Asset.Size||Convert.ToHexString(SHA256.HashData(locked)).ToLowerInvariant()!=release.Asset.Sha256)throw new CryptographicException("Setup installer bytes changed");
        string log=Path.Combine(stage,(repair?"repair-":"setup-")+Guid.NewGuid().ToString("N")+".log");
        var start=new ProcessStartInfo(file){UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=stage,WindowStyle=ProcessWindowStyle.Hidden};
        foreach(string arg in new[]{"/CURRENTUSER","/VERYSILENT","/SUPPRESSMSGBOXES","/SP-","/NORESTART","/NOCLOSEAPPLICATIONS","/NORESTARTAPPLICATIONS","/DIR="+root,"/LOG="+log,repair?"/MANGO_METADATA_ONLY=1":"/MANGO_AUTOUPDATE=1","/MANGO_EXPECT_ACTIVE="+expectedPointer})start.ArgumentList.Add(arg);
        string token=Guid.NewGuid().ToString("N");
        WriteNew(FlightPath(stage,token,"intent"),JsonSerializer.SerializeToUtf8Bytes(new InstallerIntent(token,repair?"repair":"setup",DateTime.UtcNow.Ticks)));
        using var process=Process.Start(start)??throw new IOException("Setup launch failed");
        WriteNew(FlightPath(stage,token,"started"),JsonSerializer.SerializeToUtf8Bytes(new InstallerStarted(token,process.Id,process.StartTime.ToUniversalTime().Ticks)));
        process.WaitForExit(); // never kill an installer in progress
        int code=process.ExitCode;
        WriteNew(FlightPath(stage,token,"finished"),JsonSerializer.SerializeToUtf8Bytes(new InstallerFinished(token,code)));
        RequireNoInstallerInFlight(stage);
        return code;
    }
    internal sealed record PointerIntent(string Token,string Expected,string Target);
    static string PointerTemp(string root,string token)=>Path.Combine(root,".mango-active-version-"+token+".tmp");
    static string PointerBackup(string root,string token)=>Path.Combine(root,".mango-active-version-"+token+".bak");
    internal static void RequirePointerJournals(string root,string stage)
    {
        string active=SetupLayout.ReadPointer(root);
        foreach(var file in Directory.EnumerateFiles(stage,"pointer-flight-*.json",SearchOption.TopDirectoryOnly))
        {
            var intent=JsonSerializer.Deserialize<PointerIntent>(PortableUpdate.ReadSmallFile(file,4096))??throw new InvalidDataException("Invalid pointer journal");
            if(!FlightToken.IsMatch(intent.Token)||!SetupLayout.SamePath(file,Path.Combine(stage,"pointer-flight-"+intent.Token+".json")))throw new InvalidDataException("Unknown pointer journal");
            _=UpdateTrust.ParseVersion(intent.Expected,true);_=UpdateTrust.ParseVersion(intent.Target,true);
            string backup=PointerBackup(root,intent.Token);UpdatePaths.NoReparse(backup);
            if(File.Exists(backup))
            {if(new UTF8Encoding(false,true).GetString(PortableUpdate.ReadSmallFile(backup,64))!=intent.Expected)throw new InvalidDataException("Unexpected overwritten Setup pointer; backup and marker retained");}
            else if(active!=intent.Expected)throw new InvalidDataException("Unproven Setup pointer switch; marker retained");
        }
    }
    internal static void SwitchPointer(string root,string expected,string target,string? stage=null,Action? beforeReplace=null)
    {
        if(SetupLayout.ReadPointer(root)!=expected)throw new InvalidDataException("Setup active pointer changed");
        string token=Guid.NewGuid().ToString("N"),pointer=Path.Combine(root,SetupLayout.PointerName),temp=PointerTemp(root,token),backup=PointerBackup(root,token);
        if(stage!=null)WriteNew(Path.Combine(stage,"pointer-flight-"+token+".json"),JsonSerializer.SerializeToUtf8Bytes(new PointerIntent(token,expected,target)));
        WriteNew(temp,Encoding.UTF8.GetBytes(target));UpdatePaths.NoReparse(pointer);
        beforeReplace?.Invoke(); // deterministic synthetic conflict test
        File.Replace(temp,pointer,backup,ignoreMetadataErrors:false);
        if(new UTF8Encoding(false,true).GetString(PortableUpdate.ReadSmallFile(backup,64))!=expected||SetupLayout.ReadPointer(root)!=target)throw new InvalidDataException("Setup pointer changed during activation; backup retained");
        // Preserve the tiny exact prior pointer rather than deleting an unproven concurrent replacement.
    }
    static void RequireUninstaller(string root,string tag,string original)
    {if(!string.Equals(SetupRegistration.Validate(root,tag),original,StringComparison.OrdinalIgnoreCase))throw new InvalidDataException("Inno uninstaller stem changed; marker retained");}
    static void Repair(string stage,VerifiedPlan v)
    {
        string root=v.Plan.Root;RequireMarker(root,stage);RequireNoInstallerInFlight(stage);RequirePointerJournals(root,stage);SetupRegistration.ValidateRepairScope(root);SetupRegistration.ValidateRepairUninstaller(root,v.Plan.UninstallerName);VerifyInstalled(root,v.Old,v.OldBytes);
        string active=SetupLayout.ReadPointer(root);if(active!=v.Old.Tag&&active!=v.Next.Tag)throw new InvalidDataException("Unrelated Setup active pointer");
        string candidate=SetupLayout.VersionPath(root,v.Next.Tag);UpdatePaths.NoReparse(candidate);
        if((File.Exists(candidate)||Directory.Exists(candidate))&&!Directory.EnumerateFiles(stage,"installer-flight-*.intent.json",SearchOption.TopDirectoryOnly).Any())throw new InvalidDataException("Candidate exists without a recorded Setup launch; marker retained");
        if(active==v.Next.Tag&&!Directory.EnumerateFiles(stage,"pointer-flight-*.json",SearchOption.TopDirectoryOnly).Any())throw new InvalidDataException("Active target has no recorded activation; marker retained");
        // A crash after a fully verified switch only needs to clear its gate.
        if(active==v.Old.Tag){try{RequireUninstaller(root,v.Old.Tag,v.Plan.UninstallerName);ClearMarker(root,stage);return;}catch{}}
        if(active==v.Next.Tag)
        {try{VerifyInstalled(root,v.Next,v.NewBytes);RequireUninstaller(root,v.Next.Tag,v.Plan.UninstallerName);ClearMarker(root,stage);return;}catch{}}
        if(RunInstaller(stage,root,RecoveryPath(stage),v.Previous,true,active)!=0)throw new IOException("Previous Setup metadata repair failed");
        VerifyInstalled(root,v.Old,v.OldBytes);RequireUninstaller(root,v.Old.Tag,v.Plan.UninstallerName);
        if(active!=v.Old.Tag)SwitchPointer(root,active,v.Old.Tag,stage);
        RequirePointerJournals(root,stage);
        ClearMarker(root,stage); // leave incomplete candidate for explicit manual inspection, never recursively delete
    }
    public static int RunHelper(string stage,bool recover,string? nonce)
    {
        bool validated=false;
        try
        {
            stage=UpdateCoordinator.ValidateStage(AssetPath(stage),UpdateTrust.SetupAsset);validated=true;
            var planBytes=PortableUpdate.ReadSmallFile(Path.Combine(stage,PlanFile),256*1024);if(!recover)UpdateCoordinator.ConsumeArm(stage,nonce,planBytes);
            using var trust=UpdateTrust.Embedded()??throw new CryptographicException("Publisher unavailable");var v=VerifyPlan(stage,planBytes,trust);var p=v.Plan;
            ValidateRoot(p.Root,p.Profile,!recover);UpdateCoordinator.WaitForParent(p.Root,p.ParentPid,p.ParentStartedTicks);
            using var lease=UpdateRootLease.Acquire(p.Root,exclusive:true);
            if(recover){Repair(stage,v);UpdateCoordinator.WriteStatus(stage,"recovered");return 0;}
            if(!UpdateConsent.Authorized(p.Profile,v.Target.Version,p.ManualConsentNonce,v.Old.DatabaseSchema)||SetupLayout.ReadPointer(p.Root)!=v.Old.Tag)throw new InvalidDataException("Setup manual authorization/version changed");
            RequireUninstaller(p.Root,v.Old.Tag,p.UninstallerName);VerifyInstalled(p.Root,v.Old,v.OldBytes);RequireFreshVersion(p.Root,v.Next.Tag);
            WriteMarker(p.Root,stage);
            try
            {
                if(UpdateCoordinator.RootBusy(p.Root)||!UpdateConsent.Authorized(p.Profile,v.Target.Version,p.ManualConsentNonce,v.Old.DatabaseSchema))throw new InvalidDataException("Setup busy or no consent");
                if(new DriveInfo(Path.GetPathRoot(p.Root)!).AvailableFreeSpace<v.Next.Files.Values.Sum(f=>f.Size)+128L*1024*1024)throw new IOException("Insufficient space for Setup immediately before install");
                if(RunInstaller(stage,p.Root,AssetPath(stage),v.Target,false,v.Old.Tag)!=0)throw new IOException("Setup installer did not complete");
                VerifyInstalled(p.Root,v.Next,v.NewBytes);VerifyInstalled(p.Root,v.Old,v.OldBytes);RequireUninstaller(p.Root,v.Next.Tag,p.UninstallerName);
                SwitchPointer(p.Root,v.Old.Tag,v.Next.Tag,stage);RequirePointerJournals(p.Root,stage);ClearMarker(p.Root,stage);UpdateCoordinator.WriteStatus(stage,"installed");return 0;
            }
            catch{Repair(stage,v);UpdateCoordinator.WriteStatus(stage,"recovered");return 1;}
        }
        catch{if(validated)UpdateCoordinator.WriteStatus(stage,"Setup manual recovery or retry required; no profile changed");return 1;}
    }
}
