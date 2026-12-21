import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models.dart';

enum BackupRelation { newNote, older, sameTime, newer }

class BackupNotePreview {
  const BackupNotePreview(this.id, this.title, this.relation, this.canCopy);
  final String id;

  /// Null for protected originals; do not expose old titles in preview.
  final String? title;
  final BackupRelation relation;
  final bool canCopy;
}

/// A validated archive, separate from the timestamp-based sync merge. This
/// class has no database access and does not change the active library.
class NotesBackup {
  NotesBackup._(List<Note> notes, List<Folder> folders)
    : _notes = List.unmodifiable(notes),
      _folders = List.unmodifiable(folders);

  final List<Note> _notes;
  final List<Folder> _folders;

  factory NotesBackup.decode(String data) =>
      NotesBackup.parse(_object(jsonDecode(utf8.decode(base64Decode(data)))));

  factory NotesBackup.parse(Map<String, dynamic> data) {
    final rawNotes = data['notes'];
    final rawFolders = data['folders'];
    if (data['format'] != 'folio' ||
        data['version'] != 1 ||
        rawNotes is! List ||
        rawFolders is! List) {
      throw const FormatException('This is not a supported notes backup.');
    }
    final ids = <String>{};
    void validateId(String id) {
      if (id.isEmpty || !ids.add(id)) {
        throw const FormatException(
          'Backup contains missing or duplicate IDs.',
        );
      }
    }

    final notes = <Note>[];
    final folders = <Folder>[];
    try {
      for (final raw in rawNotes) {
        final n = Note.from(_object(raw));
        validateId(n.id);
        for (final block in n.blocks) {
          if (block['type'] != 'file') continue;
          final payload = block['data'];
          if (payload is! String) {
            throw const FormatException('Backup is missing attachment bytes.');
          }
          final bytes = base64Decode(payload);
          final size = block['size'];
          final checksum = block['sha256'];
          if ((size != null && size != bytes.length) ||
              (checksum != null &&
                  checksum != sha256.convert(bytes).toString())) {
            throw const FormatException(
              'Backup attachment content does not match.',
            );
          }
          // Always regenerate local ownership/path metadata from validated bytes.
          block.remove('attachmentId');
          block.remove('relPath');
        }
        // Store protected copies as opaque platform-bound records only.
        if (n.locked) {
          n.title = '';
          n.tags = '';
          n.blocks = [];
        }
        notes.add(n);
      }
      for (final raw in rawFolders) {
        final f = Folder.from(_object(raw));
        validateId(f.id);
        folders.add(f);
      }
    } on TypeError {
      throw const FormatException('Backup contains invalid notes or folders.');
    }
    return NotesBackup._(notes, folders);
  }

  /// A validated, detached snapshot for the isolated WebDAV migration tool.
  /// Its caller excludes protected input before parsing the archive.
  ({List<Map<String, dynamic>> notes, List<Map<String, dynamic>> folders})
      webDavMigrationRows() => (
        notes: [for (final n in _notes) if (!n.locked) n.json()],
        folders: [for (final f in _folders) f.json()],
      );

  static Map<String, dynamic> _object(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Backup contains an invalid record.');
    }
    return value;
  }

  List<BackupNotePreview> preview(Iterable<Note> current) {
    final byId = {for (final n in current) n.id: n};
    return [
      for (final n in _notes)
        if (!n.purged) _previewEntry(n, byId[n.id]),
    ];
  }

  static BackupNotePreview _previewEntry(Note n, Note? current) {
    final protected = n.locked || current?.locked == true;
    final relation = current == null
        ? BackupRelation.newNote
        : n.updated < current.updated
        ? BackupRelation.older
        : n.updated == current.updated
        ? BackupRelation.sameTime
        : BackupRelation.newer;
    return BackupNotePreview(
      n.id,
      protected ? null : n.effectiveTitle,
      relation,
      current != null && !protected,
    );
  }

  /// Generate detached new records only. Recompute available IDs and protection
  /// at apply time, so an out-of-date preview cannot overwrite a current record
  /// or restore a plaintext copy of a note that has since been protected.
  ({List<Note> notes, List<Folder> folders, Set<String> copyIds}) plan({
    required Set<String> occupiedIds,
    required Set<String> protectedIds,
    required Set<String> requestedCopies,
    required Set<String> removedFolders,
  }) {
    final used = {
      ...occupiedIds,
      ..._notes.map((n) => n.id),
      ..._folders.map((f) => f.id),
    };
    final remap = <String, String>{};
    for (final n in _notes) {
      if (!requestedCopies.contains(n.id) ||
          n.purged ||
          n.locked ||
          !occupiedIds.contains(n.id) ||
          protectedIds.contains(n.id)) {
        continue;
      }
      var id = uid();
      while (!used.add(id)) {
        id = uid();
      }
      remap[n.id] = id;
    }

    final folders = [
      for (final f in _folders)
        if (!occupiedIds.contains(f.id)) Folder.from(f.json()),
    ];
    final unavailable = {
      ...removedFolders,
      for (final f in folders)
        if (f.removed) f.id,
    };

    final additions = <Note>[];
    for (final n in _notes) {
      final copyId = remap[n.id];
      if (copyId == null && occupiedIds.contains(n.id)) continue;
      final incoming = Note.from(n.json());
      if (unavailable.contains(incoming.folder)) {
        incoming.folder = SystemFolders.imported;
      }
      if (copyId != null) {
        incoming
          ..id = copyId
          ..folder = SystemFolders.imported
          ..source = 'imported'
          ..updated = DateTime.now().millisecondsSinceEpoch
          ..pinned = false
          ..openedAt = null
          ..deleted = null;
      }
      if (!incoming.locked && remap.isNotEmpty) {
        for (final block in incoming.blocks) {
          _remapInternalLink(block, remap);
        }
      }
      additions.add(incoming);
    }

    return (notes: additions, folders: folders, copyIds: remap.values.toSet());
  }

  static void _remapInternalLink(
    Map<String, dynamic> block,
    Map<String, String> remap,
  ) {
    if (block['type'] == 'link') {
      final id = remap[block['noteId']];
      if (id != null) block['noteId'] = id;
      // Section ID remains valid: the copy keeps the original block IDs.
    }
    if (block['type'] != 'text' && block['type'] != 'check') return;
    final marks = block['marks'];
    if (marks is! List) return;
    block['marks'] = [
      for (final mark in marks)
        if (mark is Map<String, dynamic> && mark['s'] is String)
          {...mark, 's': _remapMark(mark['s'] as String, remap)}
        else
          mark,
    ];
  }

  static String _remapMark(String style, Map<String, String> remap) {
    if (!style.startsWith('note:')) return style;
    final end = style.indexOf(RegExp(r'[#|]'), 5);
    final oldId = end < 0 ? style.substring(5) : style.substring(5, end);
    final id = remap[oldId];
    if (id == null) return style;
    return end < 0 ? 'note:$id' : 'note:$id${style.substring(end)}';
  }
}
