using System.Runtime.InteropServices;

namespace Folio;

// WinRT desktop interop, bound to our HWND. The ordinary UWP verification API
// requires a CoreWindow and is not appropriate for a Win32 Flutter host.
// Interface layouts/GUIDs are defined by the Windows SDK headers
// UserConsentVerifierInterop.h and windows.security.credentials.ui.h.
internal static class Hello {
    [DllImport("combase.dll",CharSet=CharSet.Unicode)]static extern int WindowsCreateString(string value,uint length,out IntPtr text);
    [DllImport("combase.dll")]static extern int WindowsDeleteString(IntPtr text);
    [DllImport("combase.dll")]static extern int RoGetActivationFactory(IntPtr name,ref Guid iid,out IntPtr factory);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]delegate int Request(IntPtr self,IntPtr hwnd,IntPtr message,ref Guid iid,out IntPtr operation);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]delegate int Check(IntPtr self,out IntPtr operation);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]delegate int GetInt(IntPtr self,out int value);
    static T Method<T>(IntPtr obj,int slot)where T:Delegate=>Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(obj),slot*IntPtr.Size));
    static IntPtr Factory(Guid iid){
        const string name="Windows.Security.Credentials.UI.UserConsentVerifier";
        Marshal.ThrowExceptionForHR(WindowsCreateString(name,(uint)name.Length,out var text));
        try{Marshal.ThrowExceptionForHR(RoGetActivationFactory(text,ref iid,out var factory));return factory;}
        finally{WindowsDeleteString(text);}
    }
    static async Task<int> Result(IntPtr operation){
        var iid=new Guid("00000036-0000-0000-c000-000000000046");
        IntPtr info=IntPtr.Zero;
        try{
            Marshal.ThrowExceptionForHR(Marshal.QueryInterface(operation,in iid,out info));
            int status;
            do{Marshal.ThrowExceptionForHR(Method<GetInt>(info,7)(info,out status));if(status==0)await Task.Delay(60);}while(status==0);
            if(status!=1)throw new OperationCanceledException("Windows Hello verification was cancelled or failed.");
            Marshal.ThrowExceptionForHR(Method<GetInt>(operation,8)(operation,out var result));return result;
        }finally{if(info!=IntPtr.Zero)Marshal.Release(info);Marshal.Release(operation);}
    }
    internal static async Task<bool> Verify(IntPtr hwnd){
        var factory=Factory(new Guid("39E050C3-4E74-441A-8DC0-B81104DF949C"));
        const string message="Verify your identity to access this note";
        Marshal.ThrowExceptionForHR(WindowsCreateString(message,(uint)message.Length,out var text));
        try{
            var iid=new Guid("fd596ffd-2318-558f-9dbe-d21df43764a5");
            Marshal.ThrowExceptionForHR(Method<Request>(factory,6)(factory,hwnd,text,ref iid,out var operation));
            return await Result(operation)==0;
        }finally{WindowsDeleteString(text);Marshal.Release(factory);}
    }
    internal static async Task<int> Availability(){
        var factory=Factory(new Guid("af4f3f91-564c-4ddc-b8b5-973447627c65"));
        try{Marshal.ThrowExceptionForHR(Method<Check>(factory,6)(factory,out var operation));return await Result(operation);}
        finally{Marshal.Release(factory);}
    }
}
