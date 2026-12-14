using System.Runtime.InteropServices;
using System.Text;

namespace Folio;

/// <summary>
/// Windows native editing helpers:
/// - Windows Spell Checking COM API (ISpellCheckerFactory / ISpellChecker)
/// - Windows Voice Typing dictation trigger (Win+H)
/// - Rich HTML clipboard read/write for formatted paste
/// </summary>
internal static class EditorServices
{
    // --- Windows Spell Checking COM interfaces (spellcheck.h) ---
    [ComImport, Guid("8E018A9D-2415-4677-BF08-794EA61F94BB"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISpellCheckerFactory
    {
        int get_SupportedLanguages(out IntPtr value);
        int IsSupported([MarshalAs(UnmanagedType.LPWStr)] string languageTag, [MarshalAs(UnmanagedType.Bool)] out bool value);
        int CreateSpellChecker([MarshalAs(UnmanagedType.LPWStr)] string languageTag, out ISpellChecker value);
    }

    [ComImport, Guid("B6FD0B71-E2BC-4653-8D05-F197E412770B"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISpellChecker
    {
        int get_LanguageTag([MarshalAs(UnmanagedType.LPWStr)] out string value);
        int Check([MarshalAs(UnmanagedType.LPWStr)] string text, out IEnumSpellingError value);
        int Suggest([MarshalAs(UnmanagedType.LPWStr)] string word, out IEnumString value);
        int Add([MarshalAs(UnmanagedType.LPWStr)] string word);
        int Ignore([MarshalAs(UnmanagedType.LPWStr)] string word);
    }

    [ComImport, Guid("803E3BD4-2828-4410-8290-418D1D73C762"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IEnumSpellingError
    {
        [PreserveSig]
        int Next(out ISpellingError? value);
    }

    [ComImport, Guid("B7C82D61-FBE8-4B47-9B27-6C0D2E0DE0A3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISpellingError
    {
        int get_StartIndex(out uint value);
        int get_Length(out uint value);
        int get_CorrectiveAction(out int value);
        int get_Replacement([MarshalAs(UnmanagedType.LPWStr)] out string value);
    }

    [ComImport, Guid("00000101-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IEnumString
    {
        [PreserveSig]
        int Next(uint celt, [Out, MarshalAs(UnmanagedType.LPArray, ArraySubType = UnmanagedType.LPWStr, SizeParamIndex = 0)] string[] rgelt, out uint pceltFetched);
    }

    static readonly Guid ClsidSpellCheckerFactory = new("7AB36653-1796-484B-BDFA-E74F1DB7C1DC");

    static ISpellChecker? CreateChecker(string languageTag)
    {
        try
        {
            var type = Type.GetTypeFromCLSID(ClsidSpellCheckerFactory);
            if (type == null) return null;
            if (Activator.CreateInstance(type) is not ISpellCheckerFactory factory) return null;
            factory.IsSupported(languageTag, out bool supported);
            if (!supported) return null;
            factory.CreateSpellChecker(languageTag, out var checker);
            return checker;
        }
        catch
        {
            return null;
        }
    }

    static bool HasCyrillic(string text)
    {
        foreach (char ch in text)
        {
            if (ch >= 0x0400 && ch <= 0x04FF) return true;
        }
        return false;
    }

    static bool HasLatin(string text)
    {
        foreach (char ch in text)
        {
            if ((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z')) return true;
        }
        return false;
    }

    static bool ShouldSkipWord(string text, int start, int len, string word, HashSet<string> customWords)
    {
        if (len <= 1) return true;
        if (customWords.Contains(word.ToLowerInvariant())) return true;
        // Skip hashtags (#tag)
        if (start > 0 && text[start - 1] == '#') return true;
        // Skip words containing digits, URLs, emails, or paths
        foreach (char ch in word)
        {
            if (char.IsDigit(ch) || ch == '@' || ch == '/' || ch == '\\' || ch == ':' || ch == '_') return true;
        }
        if (start > 0 && (text[start - 1] == '@' || text[start - 1] == '/')) return true;
        // Skip ALL-CAPS acronyms (API, PDF, HTML, SQL)
        bool hasLetter = false;
        bool allUpper = true;
        int internalUpper = 0;
        for (int i = 0; i < word.Length; i++)
        {
            char ch = word[i];
            if (char.IsLetter(ch))
            {
                hasLetter = true;
                if (!char.IsUpper(ch)) allUpper = false;
                else if (i > 0) internalUpper++;
            }
        }
        if (!hasLetter || (allUpper && len >= 2)) return true;
        // Skip CamelCase identifiers (Nextcloud, GitHub, MANGOnotes)
        if (internalUpper > 0 && !allUpper) return true;
        return false;
    }

    static void CollectErrors(
        ISpellChecker checker,
        string text,
        bool expectCyrillic,
        HashSet<string> customWords,
        SortedDictionary<int, (int start, int length, string word, List<string> suggestions)> merged)
    {
        try
        {
            checker.Check(text, out var errors);
            if (errors == null) return;
            int guard = 0;
            while (errors.Next(out var err) == 0 && err != null && guard++ < 150)
            {
                err.get_StartIndex(out uint start);
                err.get_Length(out uint len);
                err.get_CorrectiveAction(out int action);
                if (start + len > (uint)text.Length || len == 0) continue;
                int s = (int)start;
                int l = (int)len;
                string word = text.Substring(s, l);
                bool cyr = HasCyrillic(word);
                bool lat = HasLatin(word);
                // Only accept errors for the script that matches this dictionary (never flag Russian with en-US or English with ru-RU).
                if (expectCyrillic && (!cyr || lat)) continue;
                if (!expectCyrillic && (!lat || cyr)) continue;
                if (ShouldSkipWord(text, s, l, word, customWords)) continue;

                var suggestions = new List<string>();
                if (action == 2) // CORRECTIVE_ACTION_REPLACE
                {
                    err.get_Replacement(out var rep);
                    if (!string.IsNullOrEmpty(rep)) suggestions.Add(rep);
                }
                else if (action == 1) // CORRECTIVE_ACTION_GET_SUGGESTIONS
                {
                    checker.Suggest(word, out var enumStr);
                    if (enumStr != null)
                    {
                        var buf = new string[6];
                        enumStr.Next(6, buf, out uint fetched);
                        for (int i = 0; i < fetched; i++)
                        {
                            if (!string.IsNullOrEmpty(buf[i])) suggestions.Add(buf[i]);
                        }
                    }
                }
                else if (action == 0) // NONE
                {
                    continue;
                }

                if (!merged.ContainsKey(s))
                {
                    merged[s] = (s, l, word, suggestions);
                }
            }
        }
        catch
        {
            // Never crash editing if OS spellcheck COM throws.
        }
    }

    internal static List<object> CheckSpelling(string text, string? preferredLang, HashSet<string> customWords)
    {
        var results = new List<object>();
        if (string.IsNullOrWhiteSpace(text)) return results;

        var merged = new SortedDictionary<int, (int start, int length, string word, List<string> suggestions)>();
        if (HasCyrillic(text))
        {
            var ruChecker = CreateChecker("ru-RU");
            if (ruChecker != null)
            {
                CollectErrors(ruChecker, text, expectCyrillic: true, customWords, merged);
            }
        }
        if (HasLatin(text))
        {
            string enTag = (!string.IsNullOrWhiteSpace(preferredLang) && preferredLang.StartsWith("en", StringComparison.OrdinalIgnoreCase))
                ? preferredLang
                : "en-US";
            var enChecker = CreateChecker(enTag) ?? CreateChecker("en-US");
            if (enChecker != null)
            {
                CollectErrors(enChecker, text, expectCyrillic: false, customWords, merged);
            }
        }

        foreach (var item in merged.Values)
        {
            results.Add(new
            {
                start = item.start,
                length = item.length,
                word = item.word,
                suggestions = item.suggestions,
            });
        }
        return results;
    }

    internal static bool AddToOsDictionary(string word, string lang)
    {
        var checker = CreateChecker(lang) ?? CreateChecker("en-US");
        if (checker == null) return false;
        try
        {
            checker.Add(word);
            return true;
        }
        catch
        {
            return false;
        }
    }

    // --- Windows Voice Typing (Win+H) ---
    [StructLayout(LayoutKind.Sequential)]
    struct INPUT
    {
        public uint type;
        public INPUTUNION u;
    }

    [StructLayout(LayoutKind.Explicit)]
    struct INPUTUNION
    {
        [FieldOffset(0)] public KEYBDINPUT ki;
        [FieldOffset(0)] public MOUSEINPUT mi;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct KEYBDINPUT
    {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct MOUSEINPUT
    {
        public int dx, dy;
        public uint mouseData, dwFlags, time;
        public IntPtr dwExtraInfo;
    }

    [DllImport("user32.dll", SetLastError = true)]
    static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

    internal static bool TriggerWindowsDictation()
    {
        const uint INPUT_KEYBOARD = 1;
        const uint KEYEVENTF_KEYUP = 0x0002;
        const ushort VK_LWIN = 0x5B;
        const ushort VK_H = 0x48;

        var inputs = new INPUT[4];
        inputs[0] = new INPUT { type = INPUT_KEYBOARD, u = new INPUTUNION { ki = new KEYBDINPUT { wVk = VK_LWIN } } };
        inputs[1] = new INPUT { type = INPUT_KEYBOARD, u = new INPUTUNION { ki = new KEYBDINPUT { wVk = VK_H } } };
        inputs[2] = new INPUT { type = INPUT_KEYBOARD, u = new INPUTUNION { ki = new KEYBDINPUT { wVk = VK_H, dwFlags = KEYEVENTF_KEYUP } } };
        inputs[3] = new INPUT { type = INPUT_KEYBOARD, u = new INPUTUNION { ki = new KEYBDINPUT { wVk = VK_LWIN, dwFlags = KEYEVENTF_KEYUP } } };
        return SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>()) == inputs.Length;
    }

    // --- Rich HTML Clipboard ---
    internal static object ReadClipboardRich()
    {
        string text = "";
        string? html = null;
        try
        {
            if (Clipboard.ContainsText(TextDataFormat.UnicodeText))
            {
                text = Clipboard.GetText(TextDataFormat.UnicodeText);
            }
            if (Clipboard.ContainsText(TextDataFormat.Html))
            {
                html = Clipboard.GetText(TextDataFormat.Html);
            }
        }
        catch
        {
            // Clipboard may be temporarily locked by another app.
        }
        return new { text, html };
    }

    internal static bool WriteClipboardRich(string plainText, string? htmlFragment)
    {
        try
        {
            var data = new DataObject();
            data.SetText(plainText, TextDataFormat.UnicodeText);
            if (!string.IsNullOrEmpty(htmlFragment))
            {
                data.SetText(BuildCfHtml(htmlFragment), TextDataFormat.Html);
            }
            Clipboard.SetDataObject(data, true, 5, 25);
            return true;
        }
        catch
        {
            return false;
        }
    }

    static string BuildCfHtml(string fragment)
    {
        const string headerTemplate =
            "Version:0.9\r\nStartHTML:{0:D10}\r\nEndHTML:{1:D10}\r\nStartFragment:{2:D10}\r\nEndFragment:{3:D10}\r\n";
        const string prefix = "<html><body><!--StartFragment-->";
        const string suffix = "<!--EndFragment--></body></html>";
        int headerLen = Encoding.UTF8.GetByteCount(string.Format(headerTemplate, 0, 0, 0, 0));
        int prefixLen = Encoding.UTF8.GetByteCount(prefix);
        int fragLen = Encoding.UTF8.GetByteCount(fragment);
        int suffixLen = Encoding.UTF8.GetByteCount(suffix);
        int startHtml = headerLen;
        int startFrag = startHtml + prefixLen;
        int endFrag = startFrag + fragLen;
        int endHtml = endFrag + suffixLen;
        return string.Format(headerTemplate, startHtml, endHtml, startFrag, endFrag) + prefix + fragment + suffix;
    }
}
