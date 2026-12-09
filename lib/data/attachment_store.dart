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

  File fileFor(String relPath) => File('$rootDir/$relPath');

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
    final id = existingId ?? uid();
    final relPath = 'attachments/$id.bin';
    final target = fileFor(relPath);
    final hash = sha256.convert(bytes).toString();
    if (!await target.exists() || await target.length() != bytes.length) {
      final tmp = File('${target.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      if (await target.exists()) {
        await target.delete();
      }
      await tmp.rename(target.path);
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
      try {
        await f.delete();
      } catch (_) {}
    }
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
