import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import '../models.dart';

class AttachmentMeta {
  final String id;
  final String noteId;
  final String name;
  final String mime;
  final int sizeBytes;
  final String relPath;
  final String sha256Hex;
  final int createdAt;

  const AttachmentMeta({
    required this.id,
    required this.noteId,
    required this.name,
    required this.mime,
    required this.sizeBytes,
    required this.relPath,
    required this.sha256Hex,
    required this.createdAt,
  });
}

/// Manages local binary attachment files stored under `<data-dir>/attachments/`.
class AttachmentStore {
  final String rootDir;

  AttachmentStore(this.rootDir);

  Directory get _dir => Directory('$rootDir/attachments');

  static final _managedPath = RegExp(r'^attachments/[a-z0-9]+\.bin$');
  static final _managedFileName = RegExp(r'^[a-z0-9]+\.bin$');
  static final _managedTempName = RegExp(r'^[a-z0-9]+\.bin\.tmp$');

  File fileFor(String relPath) {
    if (!_managedPath.hasMatch(relPath)) {
      throw const FormatException('Invalid managed attachment path.');
    }
    return File('$rootDir/$relPath');
  }

  Future<AttachmentMeta> saveBase64({
    required String noteId,
    required String name,
    required String base64Data,
    String? existingId,
  }) async {
    final bytes = base64Decode(base64Data);
    return saveBytes(
      noteId: noteId,
      name: name,
      bytes: bytes,
      existingId: existingId,
    );
  }

  Future<AttachmentMeta> saveBytes({
    required String noteId,
    required String name,
    required Uint8List bytes,
    String? existingId,
  }) async {
    await _dir.create(recursive: true);
    final hash = sha256.convert(bytes).toString();
    var id = existingId ?? uid();
    var relPath = 'attachments/$id.bin';
    var target = fileFor(relPath);
    final reuse =
        existingId != null &&
        await target.exists() &&
        await target.length() == bytes.length &&
        (await sha256.bind(target.openRead()).first).toString() == hash;
    if (!reuse) {
      // Never overwrite bytes still referenced by a committed note.
      id = uid();
      relPath = 'attachments/$id.bin';
      target = fileFor(relPath);
      final tmp = File('${target.path}.tmp');
      try {
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(target.path);
      } finally {
        if (await tmp.exists()) await tmp.delete();
      }
    }
    return AttachmentMeta(
      id: id,
      noteId: noteId,
      name: name,
      mime: guessMime(name),
      sizeBytes: bytes.length,
      relPath: relPath,
      sha256Hex: hash,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  Future<Uint8List?> readBytes(String relPath) async {
    final f = fileFor(relPath);
    if (!await f.exists()) return null;
    return f.readAsBytes();
  }

  Future<String?> readBase64(String relPath) async {
    final bytes = await readBytes(relPath);
    return bytes == null ? null : base64Encode(bytes);
  }

  Future<void> deleteFile(String relPath) async {
    final f = fileFor(relPath);
    if (await f.exists()) {
      await f.delete();
    }
  }

  /// Removes managed `.bin` files not present in [keepRelPaths] and any
  /// leftover `.bin.tmp` staging files. Call only while holding an exclusive
  /// SQLite write transaction (`BEGIN IMMEDIATE`) so no concurrent writer can
  /// be in the middle of creating a new attachment file.
  Future<int> deleteUnreferenced(Set<String> keepRelPaths) async {
    if (!await _dir.exists()) return 0;
    int removed = 0;
    await for (final entity in _dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isEmpty
          ? ''
          : entity.uri.pathSegments.last;
      if (_managedTempName.hasMatch(name)) {
        await entity.delete();
        removed++;
        continue;
      }
      if (_managedFileName.hasMatch(name)) {
        final rel = 'attachments/$name';
        if (!keepRelPaths.contains(rel)) {
          await entity.delete();
          removed++;
        }
      }
    }
    return removed;
  }

  static String guessMime(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.bmp')) return 'image/bmp';
    if (lower.endsWith('.pdf')) return 'application/pdf';
    if (lower.endsWith('.txt')) return 'text/plain';
    if (lower.endsWith('.md')) return 'text/markdown';
    if (lower.endsWith('.html') || lower.endsWith('.htm')) return 'text/html';
    if (lower.endsWith('.rtf')) return 'application/rtf';
    if (lower.endsWith('.mp3')) return 'audio/mpeg';
    if (lower.endsWith('.wav')) return 'audio/wav';
    if (lower.endsWith('.m4a')) return 'audio/mp4';
    if (lower.endsWith('.ogg')) return 'audio/ogg';
    if (lower.endsWith('.mp4')) return 'video/mp4';
    if (lower.endsWith('.mov')) return 'video/quicktime';
    if (lower.endsWith('.zip')) return 'application/zip';
    return 'application/octet-stream';
  }
}
