using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

namespace Folio;

/// Native Windows PDF rendering via WinRT Windows.Data.Pdf COM interop
/// (zero NuGet dependencies, compiles cleanly on plain net10.0-windows).
internal static class PdfNative
{
    static readonly Guid IidPdfDocumentStatics = new("433A0B5F-C007-4788-90F2-08143D922599");
    static readonly Guid IidPdfPageRenderOptions = new("3C98056F-B7CF-4C29-9A04-52D90267F425");
    static readonly Guid IidRandomAccessStream = new("905A0FE1-BC53-11DF-8C49-001E4FC686DA");
    static readonly Guid IidAsyncInfo = new("00000036-0000-0000-C000-000000000046");
    static readonly Guid IidClosable = new("30D5A829-7FA4-4026-83BB-D75BAE4EA99E");

    [StructLayout(LayoutKind.Sequential)]
    struct WinRtSize
    {
        public float Width;
        public float Height;
    }

    [DllImport("combase.dll", CharSet = CharSet.Unicode)]
    static extern int WindowsCreateString(string value, uint length, out IntPtr text);

    [DllImport("combase.dll")]
    static extern int WindowsDeleteString(IntPtr text);

    [DllImport("combase.dll")]
    static extern int RoGetActivationFactory(IntPtr name, ref Guid iid, out IntPtr factory);

    [DllImport("combase.dll")]
    static extern int RoActivateInstance(IntPtr name, out IntPtr instance);

    [DllImport("ole32.dll")]
    static extern int CreateStreamOnHGlobal(IntPtr hGlobal, [MarshalAs(UnmanagedType.Bool)] bool deleteOnRelease, out IStream stream);

    [DllImport("shcore.dll")]
    static extern int CreateRandomAccessStreamOverStream(
        [MarshalAs(UnmanagedType.Interface)] IStream stream,
        int options,
        ref Guid riid,
        out IntPtr ppv);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int LoadFromStreamAsyncDelegate(IntPtr self, IntPtr stream, out IntPtr asyncOp);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetPageDelegate(IntPtr self, uint index, out IntPtr page);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetUIntDelegate(IntPtr self, out uint value);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetByteDelegate(IntPtr self, out byte value);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetIntDelegate(IntPtr self, out int value);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetPtrDelegate(IntPtr self, out IntPtr value);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetSizeDelegate(IntPtr self, out WinRtSize size);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int RenderWithOptionsDelegate(IntPtr self, IntPtr stream, IntPtr options, out IntPtr asyncAction);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int PutUIntDelegate(IntPtr self, uint value);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int VoidCallDelegate(IntPtr self);

    static T Method<T>(IntPtr obj, int slot) where T : Delegate =>
        Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(obj), slot * IntPtr.Size));

    static void SafeCloseAndRelease(IntPtr ptr)
    {
        if (ptr == IntPtr.Zero) return;
        try
        {
            var iid = IidClosable;
            if (Marshal.QueryInterface(ptr, in iid, out var closable) == 0 && closable != IntPtr.Zero)
            {
                try { Method<VoidCallDelegate>(closable, 6)(closable); }
                finally { Marshal.Release(closable); }
            }
        }
        catch { }
        try { Marshal.Release(ptr); } catch { }
    }

    static IntPtr CreateMemoryRas(byte[]? initialBytes, out IStream comStream)
    {
        Marshal.ThrowExceptionForHR(CreateStreamOnHGlobal(IntPtr.Zero, true, out comStream));
        if (initialBytes != null && initialBytes.Length > 0)
        {
            comStream.Write(initialBytes, initialBytes.Length, IntPtr.Zero);
            comStream.Seek(0, 0, IntPtr.Zero); // STREAM_SEEK_SET
        }
        var iid = IidRandomAccessStream;
        Marshal.ThrowExceptionForHR(CreateRandomAccessStreamOverStream(comStream, 0, ref iid, out var ras));
        return ras;
    }

    static byte[] ReadAllStreamBytes(IStream comStream)
    {
        comStream.Stat(out var stat, 1); // STATFLAG_NONAME
        long length = stat.cbSize;
        if (length <= 0) return Array.Empty<byte>();
        comStream.Seek(0, 0, IntPtr.Zero);
        var buf = new byte[length];
        int offset = 0;
        IntPtr readPtr = Marshal.AllocCoTaskMem(sizeof(int));
        try
        {
            while (offset < length)
            {
                int toRead = (int)Math.Min(65536, length - offset);
                var chunk = new byte[toRead];
                comStream.Read(chunk, toRead, readPtr);
                int got = Marshal.ReadInt32(readPtr);
                if (got <= 0) break;
                Buffer.BlockCopy(chunk, 0, buf, offset, got);
                offset += got;
            }
        }
        finally
        {
            Marshal.FreeCoTaskMem(readPtr);
        }
        if (offset == buf.Length) return buf;
        var trimmed = new byte[offset];
        Buffer.BlockCopy(buf, 0, trimmed, 0, offset);
        return trimmed;
    }

    static async Task WaitAsyncOperation(IntPtr operation)
    {
        var iid = IidAsyncInfo;
        IntPtr info = IntPtr.Zero;
        try
        {
            Marshal.ThrowExceptionForHR(Marshal.QueryInterface(operation, in iid, out info));
            int status;
            do
            {
                Marshal.ThrowExceptionForHR(Method<GetIntDelegate>(info, 7)(info, out status));
                if (status == 0) await Task.Delay(12).ConfigureAwait(false);
            } while (status == 0);

            if (status != 1)
            {
                int errHr = unchecked((int)0x80004005);
                try { Method<GetIntDelegate>(info, 8)(info, out errHr); } catch { }
                throw new InvalidOperationException($"PDF operation failed (status={status}, hr=0x{errHr:X8}).");
            }
        }
        finally
        {
            if (info != IntPtr.Zero) Marshal.Release(info);
        }
    }

    static async Task<(IntPtr pdfDoc, IStream inputStream, IntPtr inputRas)> LoadDocumentAsync(byte[] pdfBytes)
    {
        var inputRas = CreateMemoryRas(pdfBytes, out var inputStream);
        const string className = "Windows.Data.Pdf.PdfDocument";
        Marshal.ThrowExceptionForHR(WindowsCreateString(className, (uint)className.Length, out var hstr));
        IntPtr factory = IntPtr.Zero;
        IntPtr asyncOp = IntPtr.Zero;
        try
        {
            var iid = IidPdfDocumentStatics;
            Marshal.ThrowExceptionForHR(RoGetActivationFactory(hstr, ref iid, out factory));
            Marshal.ThrowExceptionForHR(Method<LoadFromStreamAsyncDelegate>(factory, 8)(factory, inputRas, out asyncOp));
            await WaitAsyncOperation(asyncOp).ConfigureAwait(false);
            Marshal.ThrowExceptionForHR(Method<GetPtrDelegate>(asyncOp, 8)(asyncOp, out var pdfDoc));
            return (pdfDoc, inputStream, inputRas);
        }
        catch
        {
            if (inputRas != IntPtr.Zero) Marshal.Release(inputRas);
            Marshal.ReleaseComObject(inputStream);
            throw;
        }
        finally
        {
            if (asyncOp != IntPtr.Zero) Marshal.Release(asyncOp);
            if (factory != IntPtr.Zero) Marshal.Release(factory);
            WindowsDeleteString(hstr);
        }
    }

    internal static async Task<object> GetInfoAsync(byte[] pdfBytes)
    {
        IStream? inputStream = null;
        IntPtr inputRas = IntPtr.Zero;
        IntPtr pdfDoc = IntPtr.Zero;
        try
        {
            (pdfDoc, inputStream, inputRas) = await LoadDocumentAsync(pdfBytes).ConfigureAwait(false);
            Marshal.ThrowExceptionForHR(Method<GetUIntDelegate>(pdfDoc, 7)(pdfDoc, out uint count));
            Marshal.ThrowExceptionForHR(Method<GetByteDelegate>(pdfDoc, 8)(pdfDoc, out byte isProtected));
            var sizes = new List<object>((int)Math.Min(count, 200));
            uint sampleLimit = Math.Min(count, 200u);
            for (uint i = 0; i < sampleLimit; i++)
            {
                IntPtr page = IntPtr.Zero;
                try
                {
                    Marshal.ThrowExceptionForHR(Method<GetPageDelegate>(pdfDoc, 6)(pdfDoc, i, out page));
                    Marshal.ThrowExceptionForHR(Method<GetSizeDelegate>(page, 10)(page, out var sz));
                    sizes.Add(new { width = sz.Width, height = sz.Height });
                }
                finally
                {
                    SafeCloseAndRelease(page);
                }
            }
            return new
            {
                pageCount = (int)count,
                isPasswordProtected = isProtected != 0,
                sizes,
            };
        }
        finally
        {
            SafeCloseAndRelease(pdfDoc);
            if (inputRas != IntPtr.Zero) Marshal.Release(inputRas);
            if (inputStream != null) Marshal.ReleaseComObject(inputStream);
        }
    }

    internal static async Task<object> RenderPageAsync(byte[] pdfBytes, int pageIndex, int targetWidth)
    {
        IStream? inputStream = null;
        IntPtr inputRas = IntPtr.Zero;
        IntPtr pdfDoc = IntPtr.Zero;
        IntPtr page = IntPtr.Zero;
        IntPtr rawOptions = IntPtr.Zero;
        IntPtr options = IntPtr.Zero;
        IStream? outStream = null;
        IntPtr outRas = IntPtr.Zero;
        IntPtr renderAction = IntPtr.Zero;
        try
        {
            (pdfDoc, inputStream, inputRas) = await LoadDocumentAsync(pdfBytes).ConfigureAwait(false);
            Marshal.ThrowExceptionForHR(Method<GetUIntDelegate>(pdfDoc, 7)(pdfDoc, out uint count));
            if (count == 0) throw new InvalidOperationException("PDF document has no pages.");
            uint clampedIndex = (uint)Math.Clamp(pageIndex, 0, (int)count - 1);
            Marshal.ThrowExceptionForHR(Method<GetPageDelegate>(pdfDoc, 6)(pdfDoc, clampedIndex, out page));
            Marshal.ThrowExceptionForHR(Method<GetSizeDelegate>(page, 10)(page, out var sz));

            uint destW = (uint)Math.Clamp(targetWidth, 120, 2400);
            double aspect = sz.Width > 0 ? (sz.Height / (double)sz.Width) : 1.414;
            uint destH = (uint)Math.Clamp((int)Math.Round(destW * aspect), 120, 3600);

            const string optName = "Windows.Data.Pdf.PdfPageRenderOptions";
            Marshal.ThrowExceptionForHR(WindowsCreateString(optName, (uint)optName.Length, out var optStr));
            try
            {
                Marshal.ThrowExceptionForHR(RoActivateInstance(optStr, out rawOptions));
                var optIid = IidPdfPageRenderOptions;
                Marshal.ThrowExceptionForHR(Marshal.QueryInterface(rawOptions, in optIid, out options));
            }
            finally
            {
                WindowsDeleteString(optStr);
            }

            // put_DestinationWidth (slot 9), put_DestinationHeight (slot 11), put_BackgroundColor (slot 13, solid white)
            Marshal.ThrowExceptionForHR(Method<PutUIntDelegate>(options, 9)(options, destW));
            Marshal.ThrowExceptionForHR(Method<PutUIntDelegate>(options, 11)(options, destH));
            Marshal.ThrowExceptionForHR(Method<PutUIntDelegate>(options, 13)(options, 0xFFFFFFFFu));

            outRas = CreateMemoryRas(null, out outStream);
            Marshal.ThrowExceptionForHR(Method<RenderWithOptionsDelegate>(page, 7)(page, outRas, options, out renderAction));
            await WaitAsyncOperation(renderAction).ConfigureAwait(false);
            Marshal.ThrowExceptionForHR(Method<VoidCallDelegate>(renderAction, 8)(renderAction));

            var pngBytes = ReadAllStreamBytes(outStream);
            return new
            {
                data = Convert.ToBase64String(pngBytes),
                width = (int)destW,
                height = (int)destH,
                pageCount = (int)count,
            };
        }
        finally
        {
            if (renderAction != IntPtr.Zero) Marshal.Release(renderAction);
            if (outRas != IntPtr.Zero) Marshal.Release(outRas);
            if (outStream != null) Marshal.ReleaseComObject(outStream);
            if (options != IntPtr.Zero) Marshal.Release(options);
            if (rawOptions != IntPtr.Zero) Marshal.Release(rawOptions);
            SafeCloseAndRelease(page);
            SafeCloseAndRelease(pdfDoc);
            if (inputRas != IntPtr.Zero) Marshal.Release(inputRas);
            if (inputStream != null) Marshal.ReleaseComObject(inputStream);
        }
    }
}

/// Windows WIA scanner acquisition (COM late-binding to WIA.CommonDialog).
internal static class ScanNative
{
    internal static object? AcquireFromScanner()
    {
        var wiaType = Type.GetTypeFromProgID("WIA.CommonDialog");
        if (wiaType == null)
        {
            throw new InvalidOperationException("Windows Image Acquisition (WIA) is unavailable on this system.");
        }
        object? dialog = null;
        object? imageFile = null;
        try
        {
            dialog = Activator.CreateInstance(wiaType);
            if (dialog == null) return null;
            // ShowAcquireImage(DeviceType=0 Unspecified, Intent=0 Unspecified, Bias=0x10000 MaximizeQuality,
            // FormatID="{B96B3CAE-0728-11D3-9D7B-0000F81EF32E}" JPEG, AlwaysSelectDevice=false, UseCommonUI=true, CancelError=false)
            imageFile = wiaType.InvokeMember(
                "ShowAcquireImage",
                System.Reflection.BindingFlags.InvokeMethod,
                null,
                dialog,
                new object[] { 0, 0, 0x10000, "{B96B3CAE-0728-11D3-9D7B-0000F81EF32E}", false, true, false });
            if (imageFile == null) return null;

            string tempPath = Path.Combine(Path.GetTempPath(), $"mango_scan_{Guid.NewGuid():N}.img");
            try
            {
                imageFile.GetType().InvokeMember(
                    "SaveFile",
                    System.Reflection.BindingFlags.InvokeMethod,
                    null,
                    imageFile,
                    new object[] { tempPath });
                using var bmp = Image.FromFile(tempPath);
                using var ms = new MemoryStream();
                bmp.Save(ms, ImageFormat.Jpeg);
                return new
                {
                    name = $"scan_{DateTime.Now:yyyyMMdd_HHmmss}.jpg",
                    data = Convert.ToBase64String(ms.ToArray()),
                };
            }
            finally
            {
                try { if (File.Exists(tempPath)) File.Delete(tempPath); } catch { }
            }
        }
        catch (COMException ex)
        {
            // WIA_S_NO_DEVICE_AVAILABLE = 0x80210015
            if (unchecked((uint)ex.ErrorCode) == 0x80210015)
            {
                throw new InvalidOperationException("No WIA scanner or camera device was detected. Connect a scanner or import a photo instead.");
            }
            throw new InvalidOperationException($"Scanner error (0x{unchecked((uint)ex.ErrorCode):X8}): {ex.Message}");
        }
        finally
        {
            if (imageFile != null && Marshal.IsComObject(imageFile)) Marshal.ReleaseComObject(imageFile);
            if (dialog != null && Marshal.IsComObject(dialog)) Marshal.ReleaseComObject(dialog);
        }
    }
}
