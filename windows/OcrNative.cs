using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

namespace Folio;

/// Native offline Windows OCR via WinRT Windows.Media.Ocr + Windows.Graphics.Imaging
/// COM interop (zero NuGet dependencies, compiles cleanly on plain net10.0-windows).
internal static class OcrNative
{
    static readonly Guid IidBitmapDecoderStatics = new("438CCB26-BCEF-4E95-BAD6-23A822E58D01");
    static readonly Guid IidBitmapFrameWithSoftwareBitmap = new("FE287C9A-420C-4963-87AD-691436E08383");
    static readonly Guid IidOcrEngineStatics = new("5BFFA85A-3384-3540-9940-699120D428A8");
    static readonly Guid IidLanguageFactory = new("9B0252AC-0C27-44F8-B792-9793FB66C63E");
    static readonly Guid IidLanguage = new("EA79A752-F7C2-4265-B1BD-C4DEC4E4F080");
    static readonly Guid IidRandomAccessStream = new("905A0FE1-BC53-11DF-8C49-001E4FC686DA");
    static readonly Guid IidAsyncInfo = new("00000036-0000-0000-C000-000000000046");
    static readonly Guid IidClosable = new("30D5A829-7FA4-4026-83BB-D75BAE4EA99E");

    [DllImport("combase.dll", CharSet = CharSet.Unicode)]
    static extern int WindowsCreateString(string value, uint length, out IntPtr text);

    [DllImport("combase.dll")]
    static extern int WindowsDeleteString(IntPtr text);

    [DllImport("combase.dll")]
    static extern IntPtr WindowsGetStringRawBuffer(IntPtr text, out uint length);

    [DllImport("combase.dll")]
    static extern int RoGetActivationFactory(IntPtr name, ref Guid iid, out IntPtr factory);

    [DllImport("ole32.dll")]
    static extern int CreateStreamOnHGlobal(IntPtr hGlobal, [MarshalAs(UnmanagedType.Bool)] bool deleteOnRelease, out IStream stream);

    [DllImport("shcore.dll")]
    static extern int CreateRandomAccessStreamOverStream(
        [MarshalAs(UnmanagedType.Interface)] IStream stream,
        int options,
        ref Guid riid,
        out IntPtr ppv);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int PtrArgOutPtrDelegate(IntPtr self, IntPtr arg, out IntPtr result);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int OutPtrDelegate(IntPtr self, out IntPtr result);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int OutIntDelegate(IntPtr self, out int value);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int VoidCallDelegate(IntPtr self);

    static T Method<T>(IntPtr obj, int slot) where T : Delegate =>
        Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(obj), slot * IntPtr.Size));

    static IntPtr MakeHString(string s)
    {
        Marshal.ThrowExceptionForHR(WindowsCreateString(s, (uint)s.Length, out var hs));
        return hs;
    }

    static string FromHString(IntPtr hs)
    {
        if (hs == IntPtr.Zero) return "";
        try
        {
            var raw = WindowsGetStringRawBuffer(hs, out uint len);
            if (raw == IntPtr.Zero || len == 0) return "";
            return Marshal.PtrToStringUni(raw, (int)len) ?? "";
        }
        finally
        {
            WindowsDeleteString(hs);
        }
    }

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
                Marshal.ThrowExceptionForHR(Method<OutIntDelegate>(info, 7)(info, out status));
                if (status == 0) await Task.Delay(12).ConfigureAwait(false);
            } while (status == 0);

            if (status != 1)
            {
                int errHr = unchecked((int)0x80004005);
                try { Method<OutIntDelegate>(info, 8)(info, out errHr); } catch { }
                throw new InvalidOperationException($"OCR async operation failed (status={status}, hr=0x{errHr:X8}).");
            }
        }
        finally
        {
            if (info != IntPtr.Zero) Marshal.Release(info);
        }
    }

    static IntPtr CreateMemoryRas(byte[] initialBytes, out IStream comStream)
    {
        Marshal.ThrowExceptionForHR(CreateStreamOnHGlobal(IntPtr.Zero, true, out comStream));
        if (initialBytes.Length > 0)
        {
            comStream.Write(initialBytes, initialBytes.Length, IntPtr.Zero);
            comStream.Seek(0, 0, IntPtr.Zero);
        }
        var iid = IidRandomAccessStream;
        Marshal.ThrowExceptionForHR(CreateRandomAccessStreamOverStream(comStream, 0, ref iid, out var ras));
        return ras;
    }

    static IntPtr TryCreateLanguage(string tag)
    {
        IntPtr hClass = IntPtr.Zero;
        IntPtr factory = IntPtr.Zero;
        IntPtr hTag = IntPtr.Zero;
        try
        {
            hClass = MakeHString("Windows.Globalization.Language");
            var iid = IidLanguageFactory;
            if (RoGetActivationFactory(hClass, ref iid, out factory) != 0 || factory == IntPtr.Zero)
                return IntPtr.Zero;
            hTag = MakeHString(tag);
            if (Method<PtrArgOutPtrDelegate>(factory, 6)(factory, hTag, out var lang) != 0)
                return IntPtr.Zero;
            return lang;
        }
        catch
        {
            return IntPtr.Zero;
        }
        finally
        {
            if (hTag != IntPtr.Zero) WindowsDeleteString(hTag);
            if (factory != IntPtr.Zero) Marshal.Release(factory);
            if (hClass != IntPtr.Zero) WindowsDeleteString(hClass);
        }
    }

    static string GetEngineLanguageTag(IntPtr engine)
    {
        IntPtr lang = IntPtr.Zero;
        IntPtr langIf = IntPtr.Zero;
        try
        {
            if (Method<OutPtrDelegate>(engine, 7)(engine, out lang) != 0 || lang == IntPtr.Zero)
                return "";
            var iid = IidLanguage;
            if (Marshal.QueryInterface(lang, in iid, out langIf) != 0 || langIf == IntPtr.Zero)
                return "";
            if (Method<OutPtrDelegate>(langIf, 6)(langIf, out var hTag) == 0 && hTag != IntPtr.Zero)
                return FromHString(hTag);
            return "";
        }
        catch
        {
            return "";
        }
        finally
        {
            if (langIf != IntPtr.Zero) Marshal.Release(langIf);
            if (lang != IntPtr.Zero) Marshal.Release(lang);
        }
    }

    static IntPtr TryCreateEngine(IntPtr ocrFactory, string? preferredLang)
    {
        IntPtr engine = IntPtr.Zero;
        if (!string.IsNullOrWhiteSpace(preferredLang))
        {
            var lang = TryCreateLanguage(preferredLang.Trim());
            if (lang != IntPtr.Zero)
            {
                try
                {
                    if (Method<PtrArgOutPtrDelegate>(ocrFactory, 9)(ocrFactory, lang, out engine) == 0 && engine != IntPtr.Zero)
                        return engine;
                }
                finally
                {
                    Marshal.Release(lang);
                }
            }
        }
        // Default: user's preferred Windows profile language(s).
        if (Method<OutPtrDelegate>(ocrFactory, 10)(ocrFactory, out engine) == 0 && engine != IntPtr.Zero)
            return engine;

        // Fallbacks: try Russian and English language packs if installed.
        foreach (var fallbackTag in new[] { "ru", "en-US", "en" })
        {
            var lang = TryCreateLanguage(fallbackTag);
            if (lang == IntPtr.Zero) continue;
            try
            {
                if (Method<PtrArgOutPtrDelegate>(ocrFactory, 9)(ocrFactory, lang, out engine) == 0 && engine != IntPtr.Zero)
                    return engine;
            }
            finally
            {
                Marshal.Release(lang);
            }
        }
        return IntPtr.Zero;
    }

    static async Task<string> RunEngineOnBitmapAsync(IntPtr engine, IntPtr softwareBitmap)
    {
        IntPtr asyncOp = IntPtr.Zero;
        IntPtr ocrResult = IntPtr.Zero;
        try
        {
            // IOcrEngine::RecognizeAsync = slot 6
            Marshal.ThrowExceptionForHR(Method<PtrArgOutPtrDelegate>(engine, 6)(engine, softwareBitmap, out asyncOp));
            await WaitAsyncOperation(asyncOp).ConfigureAwait(false);
            Marshal.ThrowExceptionForHR(Method<OutPtrDelegate>(asyncOp, 8)(asyncOp, out ocrResult));
            if (ocrResult == IntPtr.Zero) return "";
            // IOcrResult::get_Text = slot 8
            Marshal.ThrowExceptionForHR(Method<OutPtrDelegate>(ocrResult, 8)(ocrResult, out var hText));
            return FromHString(hText).Trim();
        }
        finally
        {
            if (ocrResult != IntPtr.Zero) Marshal.Release(ocrResult);
            if (asyncOp != IntPtr.Zero) Marshal.Release(asyncOp);
        }
    }

    static int ScoreText(string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return 0;
        int score = 0;
        var words = text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        foreach (var raw in words)
        {
            string w = raw.Trim('.', ',', ':', ';', '!', '?', '(', ')', '[', ']', '"', '\'', '-', '—');
            if (w.Length == 0) continue;
            int cyr = 0, lat = 0, dig = 0, weirdCase = 0, mixedAlphaDig = 0;
            for (int i = 0; i < w.Length; i++)
            {
                char c = w[i];
                if ((c >= 'А' && c <= 'я') || c == 'Ё' || c == 'ё') cyr++;
                else if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) lat++;
                else if (char.IsDigit(c)) dig++;
                if (i > 0)
                {
                    char prev = w[i - 1];
                    if (char.IsLetter(prev) && char.IsDigit(c)) mixedAlphaDig++;
                    if (char.IsDigit(prev) && char.IsLetter(c)) mixedAlphaDig++;
                    if (char.IsLower(prev) && char.IsUpper(c)) weirdCase++;
                }
            }
            bool allUpper = w.All(c => !char.IsLetter(c) || char.IsUpper(c));
            bool allLower = w.All(c => !char.IsLetter(c) || char.IsLower(c));
            bool titleCase = w.Length > 1 && char.IsUpper(w[0]) && w.Skip(1).All(c => !char.IsLetter(c) || char.IsLower(c));

            if ((cyr > 0 && lat == 0 && dig == 0) || (lat > 0 && cyr == 0 && dig == 0))
            {
                if (allLower || titleCase || allUpper)
                    score += w.Length * 4 + 4;
                else
                    score += w.Length * 2 - weirdCase * 8;
            }
            else if (dig > 0 && cyr == 0 && lat == 0)
            {
                score += w.Length * 2;
            }
            else
            {
                score += (cyr + lat) - mixedAlphaDig * 10 - weirdCase * 8;
                if (cyr > 0 && lat > 0) score -= 12;
            }
        }
        return score;
    }

    public static async Task<object> RecognizeBytesAsync(byte[] imageBytes, string? preferredLang = null)
    {
        if (imageBytes == null || imageBytes.Length == 0)
            return new { text = "", lang = "" };

        IntPtr ras = IntPtr.Zero;
        IStream? comStream = null;
        IntPtr hDecoderClass = IntPtr.Zero;
        IntPtr decoderFactory = IntPtr.Zero;
        IntPtr decodeOp = IntPtr.Zero;
        IntPtr decoder = IntPtr.Zero;
        IntPtr frameWithBitmap = IntPtr.Zero;
        IntPtr bmpOp = IntPtr.Zero;
        IntPtr softwareBitmap = IntPtr.Zero;
        IntPtr hOcrClass = IntPtr.Zero;
        IntPtr ocrFactory = IntPtr.Zero;
        IntPtr primaryEngine = IntPtr.Zero;
        IntPtr altEngine = IntPtr.Zero;

        try
        {
            ras = CreateMemoryRas(imageBytes, out comStream);

            // 1. Decode image into WinRT SoftwareBitmap via BitmapDecoder
            hDecoderClass = MakeHString("Windows.Graphics.Imaging.BitmapDecoder");
            var decoderIid = IidBitmapDecoderStatics;
            Marshal.ThrowExceptionForHR(RoGetActivationFactory(hDecoderClass, ref decoderIid, out decoderFactory));
            // IBitmapDecoderStatics::CreateAsync = slot 14
            Marshal.ThrowExceptionForHR(Method<PtrArgOutPtrDelegate>(decoderFactory, 14)(decoderFactory, ras, out decodeOp));
            await WaitAsyncOperation(decodeOp).ConfigureAwait(false);
            Marshal.ThrowExceptionForHR(Method<OutPtrDelegate>(decodeOp, 8)(decodeOp, out decoder));

            var frameIid = IidBitmapFrameWithSoftwareBitmap;
            Marshal.ThrowExceptionForHR(Marshal.QueryInterface(decoder, in frameIid, out frameWithBitmap));
            // IBitmapFrameWithSoftwareBitmap::GetSoftwareBitmapAsync = slot 6
            Marshal.ThrowExceptionForHR(Method<OutPtrDelegate>(frameWithBitmap, 6)(frameWithBitmap, out bmpOp));
            await WaitAsyncOperation(bmpOp).ConfigureAwait(false);
            Marshal.ThrowExceptionForHR(Method<OutPtrDelegate>(bmpOp, 8)(bmpOp, out softwareBitmap));

            // 2. Create Windows.Media.Ocr.OcrEngine
            hOcrClass = MakeHString("Windows.Media.Ocr.OcrEngine");
            var ocrIid = IidOcrEngineStatics;
            Marshal.ThrowExceptionForHR(RoGetActivationFactory(hOcrClass, ref ocrIid, out ocrFactory));

            primaryEngine = TryCreateEngine(ocrFactory, preferredLang);
            if (primaryEngine == IntPtr.Zero)
                return new { text = "", lang = "" };

            string primaryLang = GetEngineLanguageTag(primaryEngine);
            string bestText = await RunEngineOnBitmapAsync(primaryEngine, softwareBitmap).ConfigureAwait(false);
            string bestLang = primaryLang;

            // If no explicit language was requested, also try the complementary RU/EN pack when available
            // so bilingual notes recognize Cyrillic and Latin accurately.
            if (string.IsNullOrWhiteSpace(preferredLang))
            {
                string altTag = primaryLang.StartsWith("ru", StringComparison.OrdinalIgnoreCase) ? "en-US" : "ru";
                var altLangObj = TryCreateLanguage(altTag);
                if (altLangObj != IntPtr.Zero)
                {
                    try
                    {
                        if (Method<PtrArgOutPtrDelegate>(ocrFactory, 9)(ocrFactory, altLangObj, out altEngine) == 0 && altEngine != IntPtr.Zero)
                        {
                            string altText = await RunEngineOnBitmapAsync(altEngine, softwareBitmap).ConfigureAwait(false);
                            if (ScoreText(altText) > ScoreText(bestText))
                            {
                                bestText = altText;
                                bestLang = GetEngineLanguageTag(altEngine);
                            }
                        }
                    }
                    finally
                    {
                        Marshal.Release(altLangObj);
                    }
                }
            }

            return new { text = bestText, lang = bestLang };
        }
        finally
        {
            if (altEngine != IntPtr.Zero) Marshal.Release(altEngine);
            if (primaryEngine != IntPtr.Zero) Marshal.Release(primaryEngine);
            if (ocrFactory != IntPtr.Zero) Marshal.Release(ocrFactory);
            if (hOcrClass != IntPtr.Zero) WindowsDeleteString(hOcrClass);
            SafeCloseAndRelease(softwareBitmap);
            if (bmpOp != IntPtr.Zero) Marshal.Release(bmpOp);
            if (frameWithBitmap != IntPtr.Zero) Marshal.Release(frameWithBitmap);
            if (decoder != IntPtr.Zero) Marshal.Release(decoder);
            if (decodeOp != IntPtr.Zero) Marshal.Release(decodeOp);
            if (decoderFactory != IntPtr.Zero) Marshal.Release(decoderFactory);
            if (hDecoderClass != IntPtr.Zero) WindowsDeleteString(hDecoderClass);
            SafeCloseAndRelease(ras);
            if (comStream != null) Marshal.ReleaseComObject(comStream);
        }
    }
}
