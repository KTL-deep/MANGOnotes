using System.Runtime.InteropServices;

namespace Folio;

/// The external helper independently reads the one device-local opt-in bit.
/// No notes, credentials, or other records are read; DB is opened read-only.
internal static class UpdateConsent
{
    const string Key = "automaticUpdateEnabled";
    const int SQLITE_OPEN_READONLY = 1, SQLITE_ROW = 100;
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)]
    static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)] string file, out IntPtr db, int flags, IntPtr vfs);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_close(IntPtr db);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_busy_timeout(IntPtr db, int ms);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)]
    static extern int sqlite3_prepare_v2(IntPtr db, [MarshalAs(UnmanagedType.LPUTF8Str)] string sql, int length, out IntPtr statement, IntPtr tail);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_step(IntPtr statement);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern IntPtr sqlite3_column_text(IntPtr statement, int column);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_finalize(IntPtr statement);
    public static bool Enabled(string profile, int? expectedSchema = null)
    {
        IntPtr db=IntPtr.Zero, statement=IntPtr.Zero;
        try
        {
            string path=Path.Combine(profile,"folio.sqlite"); UpdatePaths.NoReparse(path);
            if(!File.Exists(path) || sqlite3_open_v2(path,out db,SQLITE_OPEN_READONLY,IntPtr.Zero)!=0 || db==IntPtr.Zero) return false;
            if(sqlite3_busy_timeout(db,1000)!=0) return false;
            if(sqlite3_prepare_v2(db,"SELECT value FROM settings WHERE id='"+Key+"'",-1,out statement,IntPtr.Zero)!=0) return false;
            if(sqlite3_step(statement)!=SQLITE_ROW) return false;
            if (!string.Equals(Marshal.PtrToStringUTF8(sqlite3_column_text(statement,0)),"true",StringComparison.Ordinal)) return false;
            if (expectedSchema == null) return true;
            sqlite3_finalize(statement); statement = IntPtr.Zero;
            if(sqlite3_prepare_v2(db,"PRAGMA user_version",-1,out statement,IntPtr.Zero)!=0 || sqlite3_step(statement)!=SQLITE_ROW) return false;
            return int.TryParse(Marshal.PtrToStringUTF8(sqlite3_column_text(statement,0)), out int actual) && actual == expectedSchema;
        }
        catch {return false;}
        finally {if(statement!=IntPtr.Zero)sqlite3_finalize(statement);if(db!=IntPtr.Zero)sqlite3_close(db);}
    }
}

// A separately acknowledged, nonce-bound primary UI decision is mandatory.
// A legacy or late close reply is never authority for installation.
internal static class UpdateCloseAuthorization
{
    public static bool Matches(System.Text.Json.JsonElement reply, string token) =>
        reply.TryGetProperty("updateCloseToken", out var value) && value.ValueKind == System.Text.Json.JsonValueKind.String && value.GetString() == token;
    public static bool Allows(System.Text.Json.JsonElement reply, string token) =>
        Matches(reply, token) && reply.TryGetProperty("ready", out var ready) && ready.ValueKind == System.Text.Json.JsonValueKind.True &&
        reply.TryGetProperty("allowAutomaticUpdate", out var allowed) && allowed.ValueKind == System.Text.Json.JsonValueKind.True;
}
