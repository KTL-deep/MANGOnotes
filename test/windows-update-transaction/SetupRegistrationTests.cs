using Folio;
using System.Runtime.InteropServices;

// Pure synthetic registration checks: never open the user's registry or .lnk.
internal static class SetupRegistrationTests
{
    public static int Run()
    {
        string root=Path.Combine(Path.GetTempPath(),"Synthetic Mango Setup");
        string u=Path.Combine(root,"unins000.exe");
        var reg=new SetupRegistration.Snapshot(root+"\\","1.12.7",$"\"{u}\"",$"\"{u}\" /SILENT");
        var link=new SetupRegistration.Shortcut(Path.Combine(root,"MANGOnotes.exe"),"",Path.Combine(root,SetupLayout.RootIcon),0,"MANGOnotes.App");
        int passed=0;
        void Require(bool ok){if(!ok)throw new Exception("Unexpected Setup registration acceptance/result");passed++;}
        void Reject(Action action){try{action();}catch(InvalidDataException){passed++;return;}throw new Exception("Unexpected Setup registration acceptance");}
        void Bad(SetupRegistration.Snapshot r,SetupRegistration.Shortcut s,string tag="v1.12.7")=>Reject(()=>SetupRegistration.ValidateSnapshot(root,tag,r,s));
        Require(SetupRegistration.ValidateSnapshot(root,"v1.12.7",reg,link)==u);
        Bad(reg with{Location="C:\\Other"},link);Bad(reg with{Version="1.12.6"},link);
        Bad(reg with{Uninstall=$"\"{u}\" /SILENT"},link);Bad(reg with{QuietUninstall=$"\"{u}\" /SILENT /DIR=x"},link);
        Bad(reg with{Uninstall="\"C:\\Else\\unins000.exe\""},link);Bad(reg with{Uninstall=$"\"{root}\\evil.exe\""},link);
        Bad(reg with{QuietUninstall=$"\"{root}\\unins001.exe\" /SILENT"},link);
        Bad(reg,link with{Target="C:\\Else\\MANGOnotes.exe"});Bad(reg,link with{Arguments="--qa"});
        Bad(reg,link with{Icon="C:\\Else\\icon.ico"});Bad(reg,link with{IconIndex=1});Bad(reg,link with{AppId="Other"});Bad(reg,link,"v1.12.7-rc");
        IntPtr bstr=Marshal.StringToBSTR("MANGOnotes.App"), lp=Marshal.StringToCoTaskMemUni("MANGOnotes.App");
        IntPtr embedded=Marshal.StringToBSTR("MANGOnotes.App\0Other");
        try
        {
            Require(SetupRegistration.DecodeAppId(8,bstr)=="MANGOnotes.App");
            Require(SetupRegistration.DecodeAppId(31,lp)=="MANGOnotes.App");
            Bad(reg,link with{AppId=SetupRegistration.DecodeAppId(8,embedded)});
            Reject(()=>SetupRegistration.DecodeAppId(3,lp));Reject(()=>SetupRegistration.DecodeAppId(8,IntPtr.Zero));
        }
        finally {Marshal.FreeBSTR(bstr);Marshal.FreeCoTaskMem(lp);Marshal.FreeBSTR(embedded);}
        SetupRegistration.ValidateRepairSnapshot(root,Array.Empty<string>(),null,null);passed++;
        SetupRegistration.ValidateRepairSnapshot(root,new[]{root,root+"\\"},link,link);passed++;
        SetupRegistration.ValidateRepairSnapshot(root,new[]{root},null,link);passed++;
        SetupRegistration.ValidateRepairSnapshot(root,Array.Empty<string>(),link,null);passed++;
        Reject(()=>SetupRegistration.ValidateRepairSnapshot(root,new[]{root,"C:\\Other"},link,null));
        Reject(()=>SetupRegistration.ValidateRepairSnapshot(root,new[]{""},null,null));
        Reject(()=>SetupRegistration.ValidateRepairSnapshot(root,Array.Empty<string>(),link with{Target="C:\\Other\\MANGOnotes.exe"},null));
        Reject(()=>SetupRegistration.ValidateRepairSnapshot(root,new[]{root},link,link with{Target="C:\\Other\\MANGOnotes.exe"}));
        Reject(()=>SetupRegistration.ValidateRepairSnapshot(root,new[]{root},link,link with{Arguments="--qa"}));
        Console.WriteLine($"{passed} synthetic read-only Setup registration cases passed");return passed;
    }
}
