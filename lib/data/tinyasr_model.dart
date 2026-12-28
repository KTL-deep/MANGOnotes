// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart';

/// The only supported model bundle. Both compressed and expanded hashes
/// are pinned. The models are installable data, not note attachments.
class TinyAsrModels {
  static const revision = '7a22af6ecb5b28aab96afb92be6b528b079a4d7d';
  static const specs = <({String name, int compressed, String hash, String expandedHash, int maxExpanded})>[
    (name: 'en-ru-uk.tzf', compressed: 33400935,
      hash: '5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53',
      expandedHash: '78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69',
      maxExpanded: 45 * 1024 * 1024),
    (name: 'silero_vad.onnx', compressed: 1936861,
      hash: '4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13',
      expandedHash: 'f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31',
      maxExpanded: 4 * 1024 * 1024),
  ];
  static const totalBytes = 35337796;
  final Directory directory;
  HttpClient? _http;
  bool _cancelled = false;
  TinyAsrModels(String appDirectory)
      : directory = Directory('$appDirectory${Platform.pathSeparator}tinyasr-model-$revision');
  File _file(Directory dir, String name) =>
      File('${dir.path}${Platform.pathSeparator}$name');
  void _check() {
    if (_cancelled) throw StateError('Cancelled');
  }
  Future<bool> ready() async {
    try {
      for (final s in specs) {
        final file = _file(directory, s.name);
        if (!await file.exists()) return false;
        final n = await file.length();
        if (n <= 0 || n > s.maxExpanded) return false;
        if ((await sha256.bind(file.openRead()).first).toString() != s.expandedHash) return false;
      }
      return true;
    } catch (_) { return false; }
  }
  void cancel() {
    _cancelled = true;
    _http?.close(force: true);
  }
  Future<void> install(void Function(double) progress) async {
    _check();
    if (await ready()) return;
    await directory.parent.create(recursive: true);
    // Each concurrent window installs into a private staging directory. A
    // valid installed bundle is never overwritten or deleted.
    final tmp = await directory.parent.createTemp('tinyasr-install-');
    try {
      final http = HttpClient()..connectionTimeout = const Duration(seconds: 20);
      _http = http;
      int done = 0;
      for (final s in specs) {
        _check();
        final compressed = _file(tmp, '${s.name}.gz');
        final url = Uri.https('huggingface.co',
          '/TelegramMessenger/TinyASR/resolve/$revision/models/${s.name}.gz');
        final response = await _download(http, url);
        if (response.statusCode != 200) throw const HttpException('Model download failed.');
        final sink = compressed.openWrite();
        int received = 0;
        try {
          await for (final chunk in response.timeout(const Duration(seconds: 30))) {
            _check();
            received += chunk.length;
            if (received > s.compressed) throw const FormatException('Model size mismatch.');
            sink.add(chunk);
            progress((done + received) / totalBytes);
          }
          await sink.flush();
        } finally { await sink.close(); }
        if (received != s.compressed ||
            (await sha256.bind(compressed.openRead()).first).toString() != s.hash) {
          throw const FormatException('Model verification failed.');
        }
        final expanded = _file(tmp, s.name);
        final output = expanded.openWrite();
        int bytes = 0;
        try {
          await for (final chunk in gzip.decoder.bind(compressed.openRead())) {
            _check();
            bytes += chunk.length;
            if (bytes > s.maxExpanded) throw const FormatException('Model exceeds safe bounds.');
            output.add(chunk);
          }
          await output.flush();
        } finally { await output.close(); }
        if ((await sha256.bind(expanded.openRead()).first).toString() != s.expandedHash) {
          throw const FormatException('Expanded model verification failed.');
        }
        await compressed.delete();
        done += received;
      }
      _check();
      // The final files become visible as a directory only after all hashes
      // pass. An invalid existing bundle is quarantined, not overwritten.
      if (await ready()) return;
      if (await directory.exists()) {
        await directory.rename('${directory.path}-corrupt-${DateTime.now().microsecondsSinceEpoch}');
      }
      try { await tmp.rename(directory.path); }
      on FileSystemException {
        if (!await ready()) rethrow;
      }
      if (!await ready()) throw const FormatException('Installed model verification failed.');
      progress(1);
    } finally {
      _http?.close(force: true);
      _http = null;
      if (await tmp.exists()) await tmp.delete(recursive: true);
    }
  }

  /// Refuse HTTP downgrades and non-official storage redirects. A fixed
  /// cryptographic content hash remains mandatory regardless of HTTPS.
  Future<HttpClientResponse> _download(HttpClient http, Uri url) async {
    for (var hop = 0; hop < 6; hop++) {
      _check();
      final host = url.host.toLowerCase();
      if (url.scheme != 'https' || url.userInfo.isNotEmpty ||
          !(host == 'huggingface.co' || host.endsWith('.huggingface.co') ||
            host.endsWith('.hf.co') || host.endsWith('.xethub.hf.co'))) {
        throw const HttpException('Unexpected model storage location.');
      }
      final request = await http.getUrl(url);
      request.followRedirects = false;
      final response = await request.close();
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final next = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (next == null) throw const HttpException('Missing model redirect.');
        url = url.resolve(next);
        continue;
      }
      return response;
    }
    throw const HttpException('Too many model redirects.');
  }
}
