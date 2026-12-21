import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart';

typedef RangeReader = Future<void> Function(
    int offset, Future<void> Function(HttpClientResponse) consume);

/// Disk staging only for immutable objects. Never applies partial content.
class DavBlobResume {
  DavBlobResume(this.directory, {this.timeout = const Duration(seconds: 20)});
  final Directory directory;
  final Duration timeout;
  static const maxBytes = 128 * 1024 * 1024;
  static final _hash = RegExp(r'^[a-f0-9]{64}$');
  static final _range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$');

  Future<bool> _exists(File file) async => await file.exists();
  Future<void> _discard(File file) async {
    if (await _exists(file)) await file.delete();
  }

  Future<List<int>> read(String expected, RangeReader read) async {
    if (!_hash.hasMatch(expected)) throw const FormatException('Invalid attachment checksum.');
    await directory.create(recursive: true);
    final part = File('${directory.path}/$expected.part');
    final gate = await File('${directory.path}/$expected.lock').open(mode: FileMode.append);
    try {
      await gate.lock(FileLock.blockingExclusive);
      for (var attempt = 0; attempt < 2; attempt++) {
        final size = await _exists(part) ? await part.length() : 0;
        if (size > maxBytes) await _discard(part);
        final offset = size > maxBytes ? 0 : size;
        var restart = false;
        try {
          await read(offset, (response) async {
            final code = response.statusCode;
            if (code == 416 && offset > 0) {
              await response.drain<void>().timeout(timeout);
              await _discard(part);
              restart = true;
              return;
            }
            final encoded = response.headers.value('Content-Encoding');
            if (encoded != null && encoded.toLowerCase() != 'identity') {
              throw const FormatException('Unexpected encoding for immutable bytes.');
            }
            int? total;
            var bytes = code == 200 ? 0 : offset;
            if (code == 206) {
              final match = _range.firstMatch(response.headers.value('Content-Range') ?? '');
              final start = int.tryParse(match?.group(1) ?? '');
              final end = int.tryParse(match?.group(2) ?? '');
              total = int.tryParse(match?.group(3) ?? '');
              if (offset == 0 || start == null || start != offset || end == null || total == null ||
                  end != total - 1 || start > end ||
                  (response.contentLength >= 0 && response.contentLength != end - offset + 1)) {
                await _discard(part);
                restart = true;
                return;
              }
            } else if (response.contentLength >= 0) {
              total = response.contentLength;
            }
            if (total != null && total > maxBytes) {
              throw const FormatException('Attachment exceeds separate-sync size limit.');
            }
            final output = await part.open(mode: code == 200 ? FileMode.write : FileMode.append);
            try {
              await for (final chunk in response.timeout(timeout)) {
                bytes += chunk.length;
                if (bytes > maxBytes || (total != null && bytes > total)) {
                  throw const FormatException('Response exceeded the declared attachment size.');
                }
                await output.writeFrom(chunk);
              }
            } finally {
              await output.close();
            }
            if (total != null && bytes != total) {
              throw const SocketException('Attachment transfer ended early.');
            }
          });
        } catch (e) {
          if (e is FormatException) await _discard(part);
          if (attempt == 0 && (e is SocketException || e is HttpException || e is TimeoutException)) {
            continue;
          }
          rethrow;
        }
        if (restart) continue;
        final check = await sha256.bind(part.openRead()).first;
        if (check.toString() != expected) {
          await _discard(part);
          if (offset > 0 && attempt == 0) continue;
          throw const FormatException('WebDAV attachment checksum does not match.');
        }
        final result = await part.readAsBytes();
        await _discard(part);
        return result;
      }
      throw const FormatException('Server could not provide a complete attachment.');
    } finally {
      await gate.close();
      // Keep the lock pathname for cross-window lock identity. It is empty.
    }
  }
}
