using Microsoft.Win32;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;

namespace Folio;

/// Read-only verification of the existing current-user Inno registration and
/// stable Start Menu link. Unknown/ambiguous state is never repaired here.
internal static class SetupRegistration
{
    const string AppKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\{8F6C1B5D-4A2E-4E8B-9D31-6F0E4F9C2B10}_is1";
    static readonly RegistryView[] Views = { RegistryView.Registry64, RegistryView.Registry32 };
    internal sealed record Snapshot(string Location, string Version, string Uninstall, string QuietUninstall);
    internal sealed record Shortcut(string Target, string Arguments, string Icon, int IconIndex, string AppId);

    static void Require(bool condition, string message)
    { if (!condition) throw new InvalidDataException(message); }
    static string Canonical(string path)
    {
        Require(!string.IsNullOrWhiteSpace(path) && Path.IsPathFullyQualified(path) &&
            !path.StartsWith(@"\\", StringComparison.Ordinal) && path.IndexOf('\0') < 0,
            "Invalid Setup registration path");
        return Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
    }
    static bool Same(string a, string b) => string.Equals(Canonical(a), Canonical(b), StringComparison.OrdinalIgnoreCase);
    static void RequireUnelevated()
    {
        using var id = WindowsIdentity.GetCurrent();
        Require(!new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator) && !id.IsSystem,
            "Automatic Setup requires the ordinary current-user token");
    }
    public static void RejectMachineRegistration()
    {
        RequireUnelevated();
        foreach (var view in Views)
        {
            using var hive = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, view);
            using var key = hive.OpenSubKey(AppKey, writable: false);
            Require(key == null, "Machine-wide or ambiguous Setup registration");
        }
    }
    static Snapshot? ReadUser(RegistryView view)
    {
        using var hive = RegistryKey.OpenBaseKey(RegistryHive.CurrentUser, view);
        using var key = hive.OpenSubKey(AppKey, writable: false);
        if (key == null) return null;
        string Text(string name) => key.GetValueKind(name) == RegistryValueKind.String &&
            key.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames) is string s && s.Length <= 32768
            ? s : throw new InvalidDataException("Invalid Setup registration field: " + name);
        return new Snapshot(Text("InstallLocation"),Text("DisplayVersion"),Text("UninstallString"),Text("QuietUninstallString"));
    }
    static string Uninstaller(string command, string root, bool quiet)
    {
        // Inno emits a quoted absolute path; never parse or execute arbitrary
        // registry command-line syntax (including environment variables).
        var match = Regex.Match(command, quiet ? "^\"([^\"\r\n]+)\" /SILENT$" : "^\"([^\"\r\n]+)\"$", RegexOptions.CultureInvariant);
        Require(match.Success && match.Length == command.Length, "Unexpected Inno uninstaller command");
        string path = Canonical(match.Groups[1].Value);
        Require(Same(Path.GetDirectoryName(path)!,root) && Regex.IsMatch(Path.GetFileName(path), @"^unins[0-9]{3}\.exe$", RegexOptions.CultureInvariant|RegexOptions.IgnoreCase), "Uninstaller outside Setup root");
        return path;
    }
    /// Pure/injectable validation supports disposable CI fixture tests without
    /// opening the real application registry key or COM shortcut.
    internal static string ValidateSnapshot(string root,string tag,Snapshot registration,Shortcut shortcut)
    {
        root=Canonical(root);
        var expected=UpdateTrust.ParseVersion(tag,requireTag:true);
        Require(tag=="v"+expected.ToString() && registration.Version==expected.ToString(),"Setup registration version mismatch");
        Require(Same(registration.Location,root),"Setup registration root mismatch");
        string uninstaller=Uninstaller(registration.Uninstall,root,false);
        Require(Same(uninstaller,Uninstaller(registration.QuietUninstall,root,true)),"Mismatched Inno uninstaller");
        Require(Same(shortcut.Target,Path.Combine(root,"MANGOnotes.exe")) && shortcut.Arguments.Length==0 &&
            Same(shortcut.Icon,Path.Combine(root,SetupLayout.RootIcon)) && shortcut.IconIndex==0 &&
            shortcut.AppId=="MANGOnotes.App", "Setup Start Menu shortcut differs from stable launcher");
        return uninstaller;
    }
    // During recovery DisplayVersion and uninstaller metadata may be incomplete,
    // but no existing registration or shortcut may belong to another root.
    internal static void ValidateRepairSnapshot(string root,IEnumerable<string> locations,Shortcut? start,Shortcut? desktop)
    {
        root=Canonical(root);
        foreach(string location in locations)
            Require(Same(location,root),"Recovery would overwrite unrelated Setup registration");
        foreach(var shortcut in new[]{start,desktop})
            if(shortcut!=null)
                Require(Same(shortcut.Target,Path.Combine(root,"MANGOnotes.exe")) && shortcut.Arguments.Length==0,
                    "Recovery would overwrite unrelated Setup shortcut");
    }
    static string? ReadUserLocation(RegistryView view)
    {
        using var hive=RegistryKey.OpenBaseKey(RegistryHive.CurrentUser,view);
        using var key=hive.OpenSubKey(AppKey,writable:false);
        if(key==null)return null;
        // Missing key is repairable, unidentified existing registration is not.
        Require(key.GetValueKind("InstallLocation")==RegistryValueKind.String,"Unknown Setup registration location");
        return key.GetValue("InstallLocation",null,RegistryValueOptions.DoNotExpandEnvironmentNames) is string s && s.Length<=32768
            ? s : throw new InvalidDataException("Invalid Setup registration location");
    }
    static bool LinkPresent(string path)
    {
        UpdatePaths.NoReparse(path);
        try
        {
            var attr=File.GetAttributes(path);
            Require((attr&(FileAttributes.Directory|FileAttributes.ReparsePoint))==0,"Invalid or ambiguous Setup shortcut");
            return true;
        }
        catch(FileNotFoundException){return false;}
        catch(DirectoryNotFoundException){return false;}
    }
    static Shortcut? OptionalLink(Environment.SpecialFolder folder,bool machine)
    {
        string dir=Environment.GetFolderPath(folder);
        Require(!string.IsNullOrWhiteSpace(dir),"Setup shortcut location unavailable");
        string link=Path.Combine(dir,"MANGOnotes.lnk");
        if(!LinkPresent(link))return null;
        Require(!machine,"Ambiguous machine Setup shortcut");
        return ReadShortcut(link);
    }
    public static void ValidateRepairScope(string root)
    {
        root=Canonical(root);UpdatePaths.NoReparse(root);RejectMachineRegistration();
        var locations=Views.Select(ReadUserLocation).Where(x=>x!=null).Cast<string>().ToArray();
        _=OptionalLink(Environment.SpecialFolder.CommonPrograms,true);
        _=OptionalLink(Environment.SpecialFolder.CommonDesktopDirectory,true);
        ValidateRepairSnapshot(root,locations,OptionalLink(Environment.SpecialFolder.Programs,false),
            OptionalLink(Environment.SpecialFolder.DesktopDirectory,false));
    }
    static void ExistingFile(string path)
    { UpdatePaths.NoReparse(path); Require(File.Exists(path),"Required Setup registration file missing"); }
    public static string Validate(string root,string tag)
    {
        root=Canonical(root); UpdatePaths.NoReparse(root);
        ValidateRepairScope(root);
        // HKCU uninstall may be reflected/shared across views; accept only
        // identical snapshots, not conflicting separate registrations.
        var entries=Views.Select(ReadUser).Where(x=>x!=null).Cast<Snapshot>().Distinct().ToArray();
        Require(entries.Length==1,"Missing or ambiguous current-user Setup registration");
        string start=Environment.GetFolderPath(Environment.SpecialFolder.Programs);
        string common=Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms);
        Require(!string.IsNullOrWhiteSpace(start) && !string.IsNullOrWhiteSpace(common),"Start Menu location unavailable");
        string link=Path.Combine(start,"MANGOnotes.lnk");
        string machineLink=Path.Combine(common,"MANGOnotes.lnk");
        Require(!File.Exists(machineLink)&&!Directory.Exists(machineLink),"Ambiguous machine Start Menu shortcut");
        ExistingFile(link);
        string uninstaller=ValidateSnapshot(root,tag,entries[0],ReadShortcut(link));
        ValidateUninstallerFiles(root,Path.GetFileName(uninstaller));
        ExistingFile(Path.Combine(root,"MANGOnotes.exe")); ExistingFile(Path.Combine(root,SetupLayout.RootIcon));
        return Path.GetFileName(uninstaller);
    }

    // The prior Inno log is the trusted ownership record for installed files.
    // Metadata-only repair cannot reconstruct a lost/ambiguous log safely.
    internal static void ValidateUninstallerFiles(string root,string name)
    {
        root=Canonical(root);Require(Regex.IsMatch(name,@"^unins[0-9]{3}\.exe$",RegexOptions.CultureInvariant|RegexOptions.IgnoreCase),"Invalid original uninstaller basename");
        string exe=Path.Combine(root,name),dat=Path.ChangeExtension(exe,".dat");
        foreach(string path in new[]{exe,dat})
        {
            ExistingFile(path);var info=new FileInfo(path);Require(info.Length>0,"Original Inno uninstall log or executable is empty");
            // File handle verification also rejects hardlinks/reparse paths.
            PortableUpdate.VerifyFile(path,new ManagedUpdateFile(Path.GetFileName(path),info.Length,UpdateTrust.FileSha256(path)));
        }
        var candidates=Directory.EnumerateFiles(root,"unins*",SearchOption.TopDirectoryOnly).Where(p=>Regex.IsMatch(Path.GetFileName(p),@"^unins[0-9]{3}\.(exe|dat)$",RegexOptions.CultureInvariant|RegexOptions.IgnoreCase)).ToArray();
        Require(candidates.Length==2&&candidates.Any(p=>Same(p,exe))&&candidates.Any(p=>Same(p,dat)),"Ambiguous original Inno uninstall logs; manual recovery required");
    }
    public static void ValidateRepairUninstaller(string root,string name)
    {
        ValidateUninstallerFiles(root,name);
        string expected=Path.Combine(root,name);
        foreach(var view in Views)
        {
            using var hive=RegistryKey.OpenBaseKey(RegistryHive.CurrentUser,view);using var key=hive.OpenSubKey(AppKey,writable:false);
            if(key==null)continue; // a missing registration can be recreated by the same signed installer
            foreach(var field in new[]{"UninstallString","QuietUninstallString"})
            {
                var value=key.GetValue(field,null,RegistryValueOptions.DoNotExpandEnvironmentNames);
                if(value==null)continue;
                Require(key.GetValueKind(field)==RegistryValueKind.String&&value is string,"Invalid existing Inno uninstall command");
                Require(Same(Uninstaller((string)value,root,field=="QuietUninstallString"),expected),"Existing Inno uninstaller stem changed; manual recovery required");
            }
        }
    }

    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellLinkW
    {
        [PreserveSig] int GetPath([Out,MarshalAs(UnmanagedType.LPWStr)] StringBuilder file,int count,IntPtr findData,uint flags);
        [PreserveSig] int GetIDList(out IntPtr pidl);
        [PreserveSig] int SetIDList(IntPtr pidl);
        [PreserveSig] int GetDescription([Out,MarshalAs(UnmanagedType.LPWStr)] StringBuilder name,int count);
        [PreserveSig] int SetDescription([MarshalAs(UnmanagedType.LPWStr)] string name);
        [PreserveSig] int GetWorkingDirectory([Out,MarshalAs(UnmanagedType.LPWStr)] StringBuilder dir,int count);
        [PreserveSig] int SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string dir);
        [PreserveSig] int GetArguments([Out,MarshalAs(UnmanagedType.LPWStr)] StringBuilder args,int count);
        [PreserveSig] int SetArguments([MarshalAs(UnmanagedType.LPWStr)] string args);
        [PreserveSig] int GetHotkey(out short key);
        [PreserveSig] int SetHotkey(short key);
        [PreserveSig] int GetShowCmd(out int show);
        [PreserveSig] int SetShowCmd(int show);
        [PreserveSig] int GetIconLocation([Out,MarshalAs(UnmanagedType.LPWStr)] StringBuilder icon,int count,out int index);
    }
    [StructLayout(LayoutKind.Sequential)] struct PropertyKey { public Guid fmtid; public uint pid; }
    [StructLayout(LayoutKind.Explicit)] struct PropVariant
    { [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public IntPtr pointer; [FieldOffset(16)] public IntPtr pad; }
    [ComImport,Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index,out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key,out PropVariant value);
    }
    [DllImport("ole32.dll")] static extern int PropVariantClear(ref PropVariant variant);
    static void Check(int hr) { if(hr!=0) throw new COMException("Unable to verify Start Menu link",hr); }
    internal static string DecodeAppId(ushort variantType,IntPtr pointer)
    {
        Require(pointer!=IntPtr.Zero,"Start Menu link AppID missing");
        // Inno actually returns VT_BSTR; Shell can also use VT_LPWSTR.
        // Match the native taskbar test and decode BSTR by its length prefix.
        return variantType switch
        {
            8 => Marshal.PtrToStringBSTR(pointer),
            31 => Marshal.PtrToStringUni(pointer) ?? "",
            _ => throw new InvalidDataException("Invalid Start Menu link AppID type")
        };
    }
    static Shortcut ReadShortcut(string path)
    {
        if (Thread.CurrentThread.GetApartmentState()==ApartmentState.STA)
            return ReadShortcutSta(path);
        // StageAsync runs on a thread-pool MTA. Shell COM stays confined to
        // a dedicated STA and only immutable strings cross apartment boundaries.
        var result=new TaskCompletionSource<Shortcut>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread=new Thread(()=>
        {
            try { result.TrySetResult(ReadShortcutSta(path)); }
            catch(Exception e) { result.TrySetException(e); }
        }) { IsBackground=true, Name="MANGOnotes Setup shortcut verification" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        // This read-only operation cannot authorize a stage after timing out.
        // A stalled COM read cannot keep the process alive or mutate the link.
        return result.Task.WaitAsync(TimeSpan.FromSeconds(15)).GetAwaiter().GetResult();
    }
    static Shortcut ReadShortcutSta(string path)
    {
        // COM runs in STA and is read-only. Never Resolve() (which
        // may search network locations), launch the link, or save properties.
        var value=Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("00021401-0000-0000-C000-000000000046"),true)!)!;
        try
        {
            ((IPersistFile)value).Load(path,0); // STGM_READ
            var link=(IShellLinkW)value;
            var target=new StringBuilder(32768); var arguments=new StringBuilder(32768); var icon=new StringBuilder(32768);
            Check(link.GetPath(target,target.Capacity,IntPtr.Zero,4)); // SLGP_RAWPATH
            Check(link.GetArguments(arguments,arguments.Capacity));
            Check(link.GetIconLocation(icon,icon.Capacity,out int index));
            var propKey=new PropertyKey{fmtid=new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"),pid=5};
            Check(((IPropertyStore)value).GetValue(ref propKey,out var pv));
            try
            {
                Require(pv.pointer!=IntPtr.Zero,"Start Menu link AppID missing");
                return new(target.ToString(),arguments.ToString(),icon.ToString(),index,DecodeAppId(pv.vt,pv.pointer));
            }
            finally { PropVariantClear(ref pv); }
        }
        finally { Marshal.FinalReleaseComObject(value); }
    }
}