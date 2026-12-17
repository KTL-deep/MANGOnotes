import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'platform.dart';

typedef _OpenN = Int32 Function(Pointer<Utf8>, Pointer<Pointer<Void>>);
typedef _OpenD = int Function(Pointer<Utf8>, Pointer<Pointer<Void>>);
typedef _ExecN =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Pointer<Utf8>>,
    );
typedef _ExecD =
    int Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Pointer<Utf8>>,
    );
typedef _PrepareN =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Int32,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Utf8>>,
    );
typedef _PrepareD =
    int Function(
      Pointer<Void>,
      Pointer<Utf8>,
      int,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Utf8>>,
    );
typedef _StepN = Int32 Function(Pointer<Void>);
typedef _StepD = int Function(Pointer<Void>);
typedef _TextN = Pointer<Utf8> Function(Pointer<Void>, Int32);
typedef _TextD = Pointer<Utf8> Function(Pointer<Void>, int);
typedef _ErrmsgN = Pointer<Utf8> Function(Pointer<Void>);
typedef _ErrmsgD = Pointer<Utf8> Function(Pointer<Void>);

/// SQLite on Windows uses the OS library; Android uses SQLiteDatabase through
/// the same native bridge as the file picker. Neither platform needs a server.
class NoteDatabase {
  Pointer<Void> _db = nullptr;
  late DynamicLibrary _lib;
  late _ExecD _exec;
  late _PrepareD _prepare;
  late _StepD _step, _finalize, _extErr;
  late _TextD _text;
  late _ErrmsgD _errmsg;
  String _directory = '';
  String get directory => _directory;
  String get dbFilePath =>
      Platform.isWindows ? '$_directory\\folio.sqlite' : '$_directory/folio.sqlite';

  static String quote(String s) => "'${s.replaceAll("'", "''")}'";

  String _describeError(String op, int rc, [String? sql]) {
    if (!Platform.isWindows || _db == nullptr) {
      return '$op ($rc).';
    }
    final ext = _extErr(_db);
    final msgPtr = _errmsg(_db);
    final msg = msgPtr == nullptr ? '' : msgPtr.toDartString();
    final sqlHint = sql == null
        ? ''
        : ' [${sql.length > 60 ? '${sql.substring(0, 60)}…' : sql}]';
    if (rc == 10 || rc == 5) {
      final isShmOrLock = const {
        4618, // SQLITE_IOERR_SHMOPEN
        4874, // SQLITE_IOERR_SHMSIZE
        5130, // SQLITE_IOERR_SHMLOCK
        5386, // SQLITE_IOERR_SHMMAP
        3850, // SQLITE_IOERR_LOCK
        1546, // SQLITE_IOERR_UNLOCK
        1802, // SQLITE_IOERR_RDLOCK
      }.contains(ext);
      final lockHint = isShmOrLock || rc == 5
          ? '\nAnother instance may be holding a lock on $dbFilePath (close other open windows and click Retry, or use --portable).'
          : '';
      return '$op (rc=$rc, ext=$ext: $msg)$sqlHint$lockHint';
    }
    return '$op (rc=$rc, ext=$ext: $msg)$sqlHint';
  }

  bool _searchOnly = false;
  bool get _native => Platform.isWindows || (_searchOnly && Platform.isLinux);

  Future<void> open(String directory, {bool searchOnly = false}) async {
    _searchOnly = searchOnly;
    _directory = directory;
    if (!searchOnly) await Directory(directory).create(recursive: true);
    if (_native) {
      _lib = DynamicLibrary.open(Platform.isWindows ? 'winsqlite3.dll' : 'libsqlite3.so.0');
      _exec = _lib.lookupFunction<_ExecN, _ExecD>('sqlite3_exec');
      _prepare = _lib.lookupFunction<_PrepareN, _PrepareD>(
        'sqlite3_prepare_v2',
      );
      _step = _lib.lookupFunction<_StepN, _StepD>('sqlite3_step');
      _finalize = _lib.lookupFunction<_StepN, _StepD>('sqlite3_finalize');
      _extErr = _lib.lookupFunction<_StepN, _StepD>('sqlite3_extended_errcode');
      _text = _lib.lookupFunction<_TextN, _TextD>('sqlite3_column_text');
      _errmsg = _lib.lookupFunction<_ErrmsgN, _ErrmsgD>('sqlite3_errmsg');
      final path = (searchOnly ? ":memory:" : dbFilePath).toNativeUtf8();
      final out = calloc<Pointer<Void>>();
      final result = _lib.lookupFunction<_OpenN, _OpenD>('sqlite3_open')(
        path,
        out,
      );
      _db = out.value;
      calloc.free(path);
      calloc.free(out);
      if (result != 0) {
        throw StateError(_describeError('Cannot open the local note database', result));
      }
    } else {
      await Native.call(searchOnly ? 'searchDbOpen' : 'dbOpen');
    }
    if (searchOnly) {
      await execute('PRAGMA temp_store=MEMORY');
      return;
    }
    await execute('PRAGMA busy_timeout=5000');
    await _configureJournalMode();
    await execute('PRAGMA secure_delete=ON');
    await execute(
      'CREATE TABLE IF NOT EXISTS records (id TEXT PRIMARY KEY, kind TEXT NOT NULL, payload TEXT NOT NULL)',
    );
    await execute(
      'CREATE TABLE IF NOT EXISTS settings (id TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
  }

  Future<void> _configureJournalMode() async {
    try {
      await execute('PRAGMA journal_mode=WAL');
    } on StateError {
      // Brief retry in case another window/process is transitioning WAL state.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      try {
        await execute('PRAGMA journal_mode=WAL');
      } on StateError {
        // Only fall back to DELETE journal when there is no pending -wal file
        // (e.g. FAT32/exFAT/network drive without SHM support). Never ignore an
        // existing -wal file so user data is never skipped.
        final walFile = File('$dbFilePath-wal');
        if (!await walFile.exists() || await walFile.length() == 0) {
          await execute('PRAGMA journal_mode=DELETE');
        } else {
          rethrow;
        }
      }
    }
  }

  Future<void> execute(String sql) async {
    if (!_native) {
      await Native.call(_searchOnly ? 'searchDbExec' : 'dbExec', {'sql': sql});
      return;
    }
    final ptr = sql.toNativeUtf8();
    try {
      final result = _exec(_db, ptr, nullptr, nullptr, nullptr);
      if (result != 0) {
        throw StateError(_describeError('SQLite operation failed', result, sql));
      }
    } finally {
      calloc.free(ptr);
    }
  }

  Future<List<String>> query(String sql) async {
    if (!_native) {
      return List<String>.from(await Native.call(_searchOnly ? 'searchDbQuery' : 'dbQuery', {'sql': sql}));
    }
    final ptr = sql.toNativeUtf8();
    final out = calloc<Pointer<Void>>();
    Pointer<Void> stmt = nullptr;
    try {
      final result = _prepare(_db, ptr, -1, out, nullptr);
      stmt = out.value;
      if (result != 0) {
        throw StateError(_describeError('SQLite query failed', result, sql));
      }
      final rows = <String>[];
      int status;
      while ((status = _step(stmt)) == 100) {
        final value = _text(stmt, 0);
        rows.add(value == nullptr ? '' : value.toDartString());
      }
      if (status != 101) {
        throw StateError(_describeError('SQLite read failed', status, sql));
      }
      return rows;
    } finally {
      if (stmt != nullptr) _finalize(stmt);
      calloc.free(ptr);
      calloc.free(out);
    }
  }

  Future<void> put(
    String id,
    String kind,
    Map<String, dynamic> payload,
  ) => execute(
    'INSERT OR REPLACE INTO records VALUES (${quote(id)},${quote(kind)},${quote(jsonEncode(payload))})',
  );
  Future<void> setting(String id, String value) => execute(
    'INSERT OR REPLACE INTO settings VALUES (${quote(id)},${quote(value)})',
  );
  Future<void> removeSetting(String id) =>
      execute('DELETE FROM settings WHERE id=${quote(id)}');

  Future<String?> getSetting(String id) async {
    final rows = await query(
      'SELECT value FROM settings WHERE id=${quote(id)}',
    );
    return rows.isEmpty ? null : rows.first;
  }

  void close() {
    if (_native && _db != nullptr) {
      _lib.lookupFunction<_StepN, _StepD>('sqlite3_close')(_db);
      _db = nullptr;
    } else if (_searchOnly && Platform.isAndroid) {
      unawaited(Native.call('searchDbClose').then<void>((_) {}, onError: (Object _) {}));
    }
  }
}
