namespace Folio;

/// The stable Setup selector owns only a bounded version tag. The version
/// package is immutable; direct starts of inactive payloads are refused.
internal sealed record SetupLayout(string Root, string Payload, string Tag)
{
    public const string PointerName = "active-version.txt";
    public const string InventoryName = "MANGOnotes-setup-package-manifest-v1.json";
    public const string RootIcon = "MANGOnotes-taskbar-outline-v1.ico";
    public static bool SamePath(string a, string b) => string.Equals(Path.TrimEndingDirectorySeparator(Path.GetFullPath(a)), Path.TrimEndingDirectorySeparator(Path.GetFullPath(b)), StringComparison.OrdinalIgnoreCase);
    public static string ReadPointer(string root)
    {
        var bytes = PortableUpdate.ReadSmallFile(Path.Combine(root, PointerName),64);
        var tag = new System.Text.UTF8Encoding(false,true).GetString(bytes);
        _ = UpdateTrust.ParseVersion(tag,requireTag:true);
        return tag;
    }
    public static SetupLayout? Resolve(string payload, bool requireActive=true)
    {
        payload=Path.TrimEndingDirectorySeparator(Path.GetFullPath(payload));
        var versions=Directory.GetParent(payload);var root=versions?.Parent;
        if(versions==null||root==null||versions.Name!="versions")return null;
        string tag=Path.GetFileName(payload);
        try{_ = UpdateTrust.ParseVersion(tag,true);}catch(InvalidDataException){return null;}
        var layout=new SetupLayout(root.FullName,payload,tag);
        UpdatePaths.NoReparse(layout.Root);UpdatePaths.NoReparse(layout.Payload);
        if(requireActive && ReadPointer(layout.Root)!=tag)throw new InvalidDataException("Inactive Setup payload");
        return layout;
    }
    public static string PresentationRoot(string payload)
    {try{return Resolve(payload)?.Root ?? payload;}catch{return payload;}}
    public static string VersionPath(string root,string tag)
    { _=UpdateTrust.ParseVersion(tag,true); return Path.Combine(root,"versions",tag); }
}
