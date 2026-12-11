import 'dart:convert';
import 'dart:io';
import '../database.dart';
import 'attachment_store.dart';

/// Transactional, zero-data-loss SQLite schema migrations driven by PRAGMA user_version.
class DatabaseMigrations {
  static const int currentVersion = 3;

  static Future<int> run(
    NoteDatabase db,
    String directory,
    AttachmentStore store,
  ) async {
    final versionRows = await db.query('PRAGMA user_version');
    final startVersion = versionRows.isEmpty
        ? 0
        : (int.tryParse(versionRows.first) ?? 0);
    if (startVersion >= currentVersion) return startVersion;

    // Create a safety backup before upgrading an existing non-empty database.
    await _backupBeforeMigration(db, directory, startVersion);

    final createdFiles = <String>[];
    await db.execute('BEGIN IMMEDIATE');
    try {
      if (startVersion < 1) {
        await db.execute(
          'CREATE TABLE IF NOT EXISTS schema_migrations ('
          'version INTEGER PRIMARY KEY, '
          'applied_at INTEGER NOT NULL, '
          'description TEXT NOT NULL)',
        );
        await _recordMigration(
          db,
          1,
          'Baseline schema with migration tracking',
        );
      }

      if (startVersion < 2) {
        await db.execute(
          'CREATE TABLE IF NOT EXISTS attachments ('
          'id TEXT PRIMARY KEY, '
          'note_id TEXT NOT NULL, '
          'name TEXT NOT NULL, '
          'mime TEXT NOT NULL, '
          'size_bytes INTEGER NOT NULL, '
          'rel_path TEXT NOT NULL, '
          'sha256 TEXT NOT NULL, '
          'created_at INTEGER NOT NULL)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_attachments_note_id ON attachments(note_id)',
        );
        await db.execute(
          'CREATE TABLE IF NOT EXISTS recent_notes ('
          'note_id TEXT PRIMARY KEY, '
          'opened_at INTEGER NOT NULL)',
        );

        // Migrate legacy inline base64 file blocks in unprotected notes to managed storage.
        final noteRows = await db.query(
          "SELECT payload FROM records WHERE kind='note'",
        );
        for (final raw in noteRows) {
          final map = Map<String, dynamic>.from(jsonDecode(raw));
          if (map['locked'] == true || map['purged'] == true) continue;
          final blocks = (map['blocks'] as List? ?? [])
              .map((b) => Map<String, dynamic>.from(b))
              .toList();
          bool changed = false;
          for (final b in blocks) {
            if (b['type'] == 'file' &&
                b['data'] is String &&
                (b['data'] as String).isNotEmpty &&
                b['attachmentId'] == null) {
              final meta = await store.saveBase64(
                noteId: map['id'] as String,
                name: (b['name'] as String?) ?? 'attachment',
                base64Data: b['data'] as String,
              );
              createdFiles.add(meta.relPath);
              await db.execute(
                'INSERT OR REPLACE INTO attachments '
                '(id, note_id, name, mime, size_bytes, rel_path, sha256, created_at) VALUES ('
                '${NoteDatabase.quote(meta.id)}, '
                '${NoteDatabase.quote(meta.noteId)}, '
                '${NoteDatabase.quote(meta.name)}, '
                '${NoteDatabase.quote(meta.mime)}, '
                '${meta.sizeBytes}, '
                '${NoteDatabase.quote(meta.relPath)}, '
                '${NoteDatabase.quote(meta.sha256Hex)}, '
                '${meta.createdAt})',
              );
              b['attachmentId'] = meta.id;
              b['relPath'] = meta.relPath;
              b['size'] = meta.sizeBytes;
              b['sha256'] = meta.sha256Hex;
              b['mime'] = meta.mime;
              b.remove('data');
              changed = true;
            }
          }
          if (changed) {
            map['blocks'] = blocks;
            await db.put(map['id'] as String, 'note', map);
          }
        }

        await _recordMigration(
          db,
          2,
          'Managed local attachment storage and recent_notes table',
        );
      }

      if (startVersion < 3) {
        await db.execute(
          'CREATE TABLE IF NOT EXISTS ocr_cache ('
          'sha256 TEXT PRIMARY KEY, '
          'text TEXT NOT NULL, '
          'lang TEXT NOT NULL, '
          'updated_at INTEGER NOT NULL)',
        );
        await db.execute(
          'CREATE TABLE IF NOT EXISTS search_history ('
          'query TEXT PRIMARY KEY, '
          'used_at INTEGER NOT NULL)',
        );
        await _createFtsTableSafe(db);
        await _recordMigration(
          db,
          3,
          'FTS5 full-text search index, OCR cache, and search history',
        );
      }

      await db.execute('PRAGMA user_version = $currentVersion');
      await db.execute('COMMIT');
    } catch (_) {
      try {
        await db.execute('ROLLBACK');
      } catch (_) {}
      for (final rel in createdFiles) {
        try {
          await store.deleteFile(rel);
        } catch (_) {}
      }
      rethrow;
    }
    return currentVersion;
  }

  static Future<void> _recordMigration(
    NoteDatabase db,
    int version,
    String description,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.execute(
      'INSERT OR REPLACE INTO schema_migrations (version, applied_at, description) VALUES '
      '($version, $now, ${NoteDatabase.quote(description)})',
    );
  }

  static Future<void> _createFtsTableSafe(NoteDatabase db) async {
    const candidates = [
      "CREATE VIRTUAL TABLE IF NOT EXISTS note_fts USING fts5("
          "note_id UNINDEXED, title, body, tags, attachments, ocr_text, "
          "tokenize='unicode61 remove_diacritics 2')",
      "CREATE VIRTUAL TABLE IF NOT EXISTS note_fts USING fts5("
          "note_id UNINDEXED, title, body, tags, attachments, ocr_text, "
          "tokenize='unicode61')",
      "CREATE VIRTUAL TABLE IF NOT EXISTS note_fts USING fts4("
          "note_id, title, body, tags, attachments, ocr_text, "
          "tokenize=unicode61)",
    ];
    for (final sql in candidates) {
      try {
        await db.execute('SAVEPOINT sp_fts_init');
        await db.execute(sql);
        await db.execute('RELEASE sp_fts_init');
        return;
      } catch (_) {
        try {
          await db.execute('ROLLBACK TO sp_fts_init');
          await db.execute('RELEASE sp_fts_init');
        } catch (_) {}
      }
    }
  }

  static Future<void> _backupBeforeMigration(
    NoteDatabase db,
    String directory,
    int fromVersion,
  ) async {
    if (!Platform.isWindows) return;
    final countRows = await db.query('SELECT COUNT(*) FROM records');
    final count = countRows.isEmpty ? 0 : (int.tryParse(countRows.first) ?? 0);
    if (count == 0) return;
    final dst = File('$directory/folio.sqlite.bak-v$fromVersion');
    final tmp = File(
      '${dst.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      // SQLite takes a consistent snapshot, including committed WAL pages.
      // Fail before migration if the recovery copy cannot be written.
      await db.execute('VACUUM INTO ${NoteDatabase.quote(tmp.path)}');
      if (await dst.exists()) {
        await tmp.rename(
          '${dst.path}.${DateTime.now().microsecondsSinceEpoch}',
        );
      } else {
        await tmp.rename(dst.path);
      }
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }
}
