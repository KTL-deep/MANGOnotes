import 'dart:convert';

import 'notes_backup.dart';
import 'webdav_blob_resume.dart';
import 'webdav_incremental.dart';

/// File-only preview. Protected rows are counted, but never passed to a note
/// parser, sync transport, or the output. The original archive is untouched.
class ShardedDavSeed {
  ShardedDavSeed._(this.records, this.blobs, this.counts);
  final Map<String, DavRecord> records;
  final Map<String, List<int>> blobs;
  final Map<String, int> counts;

  factory ShardedDavSeed.parse(String file) {
    final raw = jsonDecode(file);
    if (raw is! Map<String, dynamic> || raw['notes'] is! List) {
      throw const FormatException('Unsupported Mango archive.');
    }
    final ids = <String>{};
    final unprotected = <Map<String, dynamic>>[];
    var excluded = 0;
    for (final entry in raw['notes'] as List) {
      if (entry is! Map<String, dynamic> || entry['id'] is! String ||
          (entry['id'] as String).isEmpty || !ids.add(entry['id'] as String)) {
        throw const FormatException('Missing or duplicate note ID.');
      }
      final locked = entry['locked'];
      if (locked != null && locked is! bool) {
        throw const FormatException('Invalid protection flag.');
      }
      if (locked == true) {
        excluded++;
      } else {
        unprotected.add(entry);
      }
    }
    final rawFolders = raw['folders'];
    if (rawFolders is! List || rawFolders.any((f) =>
        f is! Map<String, dynamic> || f['id'] is! String ||
        (f['id'] as String).isEmpty || !ids.add(f['id'] as String))) {
      throw const FormatException('Missing or duplicate folder ID.');
    }
    final archive = NotesBackup.parse({...raw, 'notes': unprotected});
    final rows = archive.webDavMigrationRows();
    final index = <String, DavRecord>{};
    final blobs = <String, List<int>>{};
    final counts = <String, int>{
      'activeNotes': 0, 'trashedNotes': 0, 'tombstones': 0,
      'conflictCopies': 0, 'folders': rows.folders.length,
      'removedFolders': 0, 'attachmentReferences': 0,
      'protectedSkipped': excluded,
    };
    void count(String key) => counts[key] = (counts[key] ?? 0) + 1;
    for (final n in rows.notes) {
      final id = n['id'] as String;
      if (n['purged'] == true) {
        count('tombstones');
      } else {
        count(n['deleted'] == null ? 'activeNotes' : 'trashedNotes');
        if (id.startsWith('conflict-')) count('conflictCopies');
        final data = (n['blocks'] as List).map((obj) {
          final b = Map<String, dynamic>.from(obj as Map);
          if (b['type'] == 'file') {
            final bytes = base64Decode(b['data'] as String);
            if (bytes.length > DavBlobResume.maxBytes) {
              throw const FormatException('Archive contains an attachment over the preview limit.');
            }
            final hash = davDigest(bytes);
            b['sha256'] = hash;
            blobs[hash] = bytes;
            count('attachmentReferences');
          }
          return b;
        }).toList();
        n['blocks'] = data;
      }
      index['n:$id'] = portableNote(n);
    }
    for (final f in rows.folders) {
      if (f['removed'] == true) count('removedFolders');
      index['f:${f["id"]}'] = f;
    }
    counts['uniqueAttachments'] = blobs.length;
    return ShardedDavSeed._(index, blobs, counts);
  }

  /// Initialize a fresh destination only. No overwrite of an existing
  /// profile even if the backup appears newer. Then read it back through an
  /// independent engine and verify the authoritative record index and blobs.
  Future<void> uploadAndVerify(DavTransport transport) async {
    final result = await IncrementalWebDav(transport, sharded: true).sync(
      local: records, protected: const {}, baseline: const {},
      readAttachment: (hash) async => blobs[hash]!,
      requireEmpty: true,
    );
    final check = await IncrementalWebDav(transport, sharded: true).sync(
      local: const {}, protected: const {}, baseline: const {},
      readAttachment: (_) async => throw StateError('Expected a read-only verification.'),
      readOnly: true,
    );
    if (!sameDav(result.baseline, check.baseline) ||
        check.notes.length + check.folders.length != records.length) {
      throw StateError('Destination differs from the migrated archive.');
    }
  }
}
