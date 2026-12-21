import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'webdav_diagnostics.dart';
import 'webdav_sessions.dart';

typedef DavRecord = Map<String, dynamic>;
String davDigest(List<int> bytes) => sha256.convert(bytes).toString();
String davRecordDigest(DavRecord record) => davDigest(_encode(record));
final _hash = RegExp(r'^[a-f0-9]{64}$');
DavRecord _map(Object? o) => Map<String, dynamic>.from(o as Map);
Object? _sort(Object? o) => switch (o) {
  Map<String, dynamic> m => {
    for (final k in (m.keys.toList()..sort())) k: _sort(m[k]),
  },
  List l => l.map(_sort).toList(),
  _ => o,
};
List<int> _encode(Object? o) => utf8.encode(jsonEncode(_sort(o)));
bool sameDav(Object? a, Object? b) =>
    jsonEncode(_sort(a)) == jsonEncode(_sort(b));

DavRecord portableNote(DavRecord source) {
  final n = _map(source)
    ..remove('openedAt')
    ..remove('cipher');
  if (n['source'] == null) n.remove('source');
  if (n['purged'] == true) {
    n['blocks'] = [];
    n['title'] = '';
    n['tags'] = '';
    n.remove('source');
  } else {
    n['blocks'] = (n['blocks'] as List).map((obj) {
      final b = _map(obj);
      if (b['type'] == 'file') {
        final bytes = b.remove('data');
        b.remove('attachmentId');
        b.remove('relPath');
        final hash = b['sha256'];
        if (hash is! String || !_hash.hasMatch(hash)) {
          if (bytes is! String)
            throw const FormatException('Missing attachment hash.');
          b['sha256'] = davDigest(base64Decode(bytes));
        }
      }
      return b;
    }).toList();
  }
  return n;
}

/// Only safe, unambiguous concurrent edits merge automatically. A competing
/// order or change to the same block is preserved as a conflict copy.
DavRecord? mergeDavNote(DavRecord base, DavRecord local, DavRecord remote) {
  if ([
    base,
    local,
    remote,
  ].any((n) => n['locked'] == true || n['purged'] == true))
    return null;
  final out = <String, dynamic>{};
  for (final k in {...base.keys, ...local.keys, ...remote.keys}) {
    if (k == 'updated' || k == 'blocks') continue;
    final a = base[k], b = local[k], c = remote[k];
    if (!sameDav(b, c) && !sameDav(a, b) && !sameDav(a, c)) return null;
    final side = sameDav(a, b) ? remote : local;
    if (side.containsKey(k)) out[k] = side[k];
  }
  Map<String, DavRecord>? indexed(DavRecord n) {
    final m = <String, DavRecord>{};
    for (final v in n['blocks'] as List) {
      final b = _map(v), id = (v as Map)['id'];
      if (id is! String || id.isEmpty || m.containsKey(id)) return null;
      m[id] = b;
    }
    return m;
  }

  final a = indexed(base), b = indexed(local), c = indexed(remote);
  if (a == null || b == null || c == null) return null;
  final result = <String, DavRecord>{};
  for (final id in {...a.keys, ...b.keys, ...c.keys}) {
    if (!sameDav(b[id], c[id]) &&
        !sameDav(a[id], b[id]) &&
        !sameDav(a[id], c[id]))
      return null;
    final v = sameDav(a[id], b[id]) ? c[id] : b[id];
    if (v != null) result[id] = v;
  }
  final aKeys = a.keys.where(result.containsKey).toList();
  final bKeys = b.keys.where(result.containsKey).toList();
  final cKeys = c.keys.where(result.containsKey).toList();
  final List<String> order;
  if (sameDav(bKeys, cKeys) || sameDav(aKeys, cKeys)) {
    order = bKeys;
  } else if (sameDav(aKeys, bKeys)) {
    order = cKeys;
  } else {
    return null;
  }
  if (order.length != result.length) return null;
  out['blocks'] = [for (final k in order) result[k]];
  final l = local['updated'] as int, r = remote['updated'] as int;
  out['updated'] = l > r ? l : r;
  return out;
}

DateTime davRetryTime(String? raw, {DateTime? clock}) {
  final now = clock ?? DateTime.now();
  final seconds = int.tryParse(raw?.trim() ?? '');
  if (seconds != null)
    return now.add(Duration(seconds: seconds.clamp(1, 31536000)));
  if (raw != null) {
    try {
      final date = HttpDate.parse(raw);
      if (date.isAfter(now)) return date;
    } catch (_) {}
  }
  return now.add(const Duration(minutes: 5));
}

class DavException implements Exception {
  DavException(this.status, this.message, [this.retryAfter]);
  final int status;
  final String message;
  final DateTime? retryAfter;
  @override
  String toString() => message;
}

DavException davFailure(
  int code,
  String operation,
  String? retry,
) => DavException(code, switch (code) {
  401 || 403 =>
    'WebDAV access refused (HTTP $code). Check the app password and folder permissions.',
  412 => 'WebDAV changed on another device. Sync again to merge safely.',
  429 =>
    'WebDAV is rate limited (HTTP 429). Sync will wait before trying again.',
  _ => 'WebDAV $operation returned HTTP $code.',
}, code == 429 || code == 503 ? davRetryTime(retry) : null);

typedef _Reply = ({int code, List<int> bytes, String? etag});

/// Strong HTTP entity tags are quoted and are not prefixed by W/.
bool isStrongDavEtag(String? value) =>
    value != null && RegExp(r'^"[^"]*"$').hasMatch(value.trim());

class DavTransport {
  DavTransport(this.client, this.auth, this.endpoint, {this.trace, this.openRequest});
  final DavOpenRequest? openRequest;
  final DavTrace? trace;
  final HttpClient client;
  final String auth;
  final Uri endpoint;
  static const timeout = Duration(seconds: 25);

  Future<_Reply> request(
    String method,
    Uri uri, {
    List<int>? body,
    String? match,
    bool create = false,
    Set<int> ok = const {},
  }) async {
    if (uri.origin != endpoint.origin)
      throw const FormatException('WebDAV origin changed.');
    final q = await (openRequest?.call(method, uri, timeout) ?? measureDav(
      trace, DavStage.open, method,
      () => client.openUrl(method, uri).timeout(timeout),
    ));
    q.followRedirects = false;
    q.headers.set('Authorization', auth);
    if (match != null) q.headers.set('If-Match', match);
    if (create) q.headers.set('If-None-Match', '*');
    if (body != null) {
      q.headers.contentType = ContentType.binary;
      q.contentLength = body.length;
      q.add(body);
    }
    final r = await measureDav(
      trace, DavStage.headers, method,
      () => q.close().timeout(timeout),
      status: (response) => response.statusCode,
    );
    final code = r.statusCode;
    if ((code < 200 || code >= 300) && !ok.contains(code)) {
      final retry = r.headers.value('Retry-After');
      await measureDav(trace, DavStage.body, method, () => r.drain<void>().timeout(timeout));
      throw davFailure(code, method, retry);
    }
    final bytes = BytesBuilder(copy: false);
    await measureDav(trace, DavStage.body, method, () => r.timeout(timeout).forEach(bytes.add));
    return (
      code: code,
      bytes: bytes.takeBytes(),
      etag: r.headers.value('ETag'),
    );
  }
}

class IncrementalResult {
  IncrementalResult(this.baseline, this.notes, this.folders);
  final Map<String, String> baseline;
  final List<DavRecord> notes, folders;
}

/// Small manifest is updated with a single conditional commit. All referenced
/// revisions and attachments are immutable and fully uploaded before commit.
class IncrementalWebDav {
  IncrementalWebDav(this.dav);
  final DavTransport dav;
  static const filename = 'sync-v2.folio';
  final _cache = <String, List<int>>{};
  bool _collectionMade = false;
  final _sent = <String>{};

  List<String> get _prefix => dav.endpoint.pathSegments
      .take(dav.endpoint.pathSegments.length - 1)
      .toList();
  Uri _at(List<String> tail) =>
      dav.endpoint.replace(pathSegments: [..._prefix, ...tail]);
  Uri _object(String hash) => _at(['mangonotes-v2-objects', hash]);

  Future<List<int>> _load(String hash) async {
    if (!_hash.hasMatch(hash))
      throw const FormatException('Invalid WebDAV object hash.');
    if (_cache.containsKey(hash)) return _cache[hash]!;
    final r = await dav.request('GET', _object(hash));
    if (davDigest(r.bytes) != hash)
      throw const FormatException('WebDAV object hash mismatch.');
    return _cache[hash] = r.bytes;
  }

  Future<void> _ensureCollection() async {
    if (_collectionMade) return;
    if (_prefix.isNotEmpty) await dav.request('MKCOL', _at([]), ok: {405});
    await dav.request('MKCOL', _at(['mangonotes-v2-objects']), ok: {405});
    _collectionMade = true;
  }

  Future<void> _put(String hash, List<int> bytes) async {
    if (_sent.contains(hash)) return;
    if (davDigest(bytes) != hash)
      throw const FormatException('Attachment bytes do not match SHA-256.');
    await _ensureCollection();
    final r = await dav.request(
      'PUT',
      _object(hash),
      body: bytes,
      create: true,
      ok: {412},
    );
    if (r.code == 412) {
      final existing = await dav.request('GET', _object(hash));
      if (davDigest(existing.bytes) != hash)
        throw const FormatException('WebDAV object hash mismatch.');
    }
    _sent.add(hash);
    _cache[hash] = bytes;
  }

  static Map<String, String> parseIndex(Object? o) => _map(o).map((k, v) {
    if (k.length < 3 ||
        !(k.startsWith('n:') || k.startsWith('f:')) ||
        v is! String ||
        !_hash.hasMatch(v)) {
      throw const FormatException('Invalid WebDAV index.');
    }
    return MapEntry(k, v);
  });

  Future<DavRecord?> _record(String key, String? hash) async {
    if (hash == null) return null;
    final n = _map(jsonDecode(utf8.decode(await _load(hash))));
    if (n['id'] != key.substring(2) || n['locked'] == true) {
      throw const FormatException('Invalid or protected WebDAV record.');
    }
    return n;
  }

  Future<DavRecord> _materialize(DavRecord n) async {
    final out = _map(n);
    if (n['blocks'] is List) {
      final blocks = <DavRecord>[];
      for (final obj in n['blocks'] as List) {
        final b = _map(obj);
        if (b['type'] == 'file')
          b['data'] = base64Encode(await _load(b['sha256'] as String));
        blocks.add(b);
      }
      out['blocks'] = blocks;
    }
    return out;
  }

  Future<IncrementalResult> sync({
    required Map<String, DavRecord> local,
    required Set<String> protected,
    required Map<String, String> baseline,
    required Future<List<int>> Function(String hash) readAttachment,
  }) async {
    final head = await dav.request('GET', dav.endpoint, ok: {404, 409});
    final initial = head.code != 200;
    final remote = <String, String>{}, migrated = <String, DavRecord>{};
    if (!initial) {
      if (!isStrongDavEtag(head.etag)) {
        throw const FormatException('WebDAV V2 requires a strong ETag.');
      }
      final m = _map(jsonDecode(utf8.decode(head.bytes)));
      if (m['format'] != 'mangonotes-dav' || m['version'] != 2) {
        throw const FormatException('Unsupported WebDAV manifest.');
      }
      remote.addAll(parseIndex(m['records']));
    } else {
      final legacy = await dav.request(
        'GET',
        _at(['sync.folio']),
        ok: {404, 409},
      );
      if (legacy.code == 200) {
        final m = _map(jsonDecode(utf8.decode(legacy.bytes)));
        if (m['format'] != 'folio' || m['version'] != 1) {
          throw const FormatException('Unsupported legacy backup.');
        }
        for (final kind in ['notes', 'folders']) {
          for (final raw in m[kind] as List) {
            var n = _map(raw);
            final id = n['id'];
            if (id is! String || id.isEmpty || n['locked'] == true) continue;
            final key = '${kind == 'notes' ? 'n' : 'f'}:$id';
            if (protected.contains(key)) continue;
            if (kind == 'notes') {
              for (final b in n['blocks'] as List? ?? const []) {
                if (b['type'] == 'file' && b['data'] is String) {
                  final bytes = base64Decode(b['data'] as String);
                  final hash = davDigest(bytes);
                  b['sha256'] = hash;
                  _cache[hash] = bytes;
                }
              }
              n = portableNote(n);
            }
            final bytes = _encode(n), hash = davDigest(_encode(n));
            _cache[hash] = bytes;
            migrated[key] = n;
            remote[key] = hash;
          }
        }
      }
    }

    final next = Map<String, String>.of(remote);
    final incoming = <String, DavRecord>{}, outgoing = <String, DavRecord>{};
    void send(String key, DavRecord n) {
      outgoing[key] = n;
      next[key] = davDigest(_encode(n));
    }

    for (final key in {...remote.keys, ...local.keys}) {
      if (protected.contains(key)) continue;
      final mine = local[key], there = remote[key], previous = baseline[key];
      final here = mine == null ? null : davDigest(_encode(mine));
      if (here == there) continue;
      if (there == null || (there == previous && mine != null)) {
        if (mine != null) send(key, mine);
        continue;
      }
      final other = (await _record(key, there))!;
      if (mine == null || here == previous) {
        incoming[key] = other;
        continue;
      }
      final newer = (mine['updated'] as int).compareTo(other['updated'] as int);
      final mineWins = newer > 0 || (newer == 0 && here!.compareTo(there) > 0);
      if (key.startsWith('f:')) {
        if (mineWins) {
          send(key, mine);
        } else {
          incoming[key] = other;
        }
        continue;
      }
      final base = await _record(key, previous);
      final merged = base == null ? null : mergeDavNote(base, mine, other);
      if (merged != null) {
        send(key, merged);
        incoming[key] = merged;
        continue;
      }
      final localWins =
          other['purged'] == true || (mine['purged'] != true && mineWins);
      final loser = localWins ? other : mine;
      if (loser['purged'] != true) {
        final revisions = [here!, there]..sort();
        final id = 'conflict-${davDigest(_encode([key, ...revisions]))}';
        final copyKey = 'n:$id';
        if (!next.containsKey(copyKey)) {
          final copy = {
            ...loser,
            'id': id,
            'title': "${loser['title'] ?? ''} (конфликт синхронизации)".trim(),
          };
          send(copyKey, copy);
          incoming[copyKey] = copy;
        }
      }
      if (localWins) {
        send(key, mine);
      } else {
        incoming[key] = other;
      }
    }

    if (initial || !sameDav(next, remote)) {
      final etag = head.etag;
      final known = initial ? <String>{} : remote.values.toSet();
      for (final e in next.entries) {
        final n = outgoing[e.key] ?? migrated[e.key];
        if (n == null || known.contains(e.value)) continue;
        for (final b in n['blocks'] as List? ?? const []) {
          if (b['type'] != 'file') continue;
          final hash = b['sha256'] as String;
          if (!_hash.hasMatch(hash))
            throw const FormatException('Invalid attachment hash.');
          if (_sent.contains(hash)) continue;
          final probe = await dav.request(
            'HEAD',
            _object(hash),
            ok: {404, 409},
          );
          if (probe.code == 200) {
            _sent.add(hash);
            continue;
          }
          List<int>? bytes = _cache[hash];
          if (bytes == null) {
            try {
              bytes = await readAttachment(hash);
            } on FileSystemException {
              bytes = await _load(hash);
            }
          }
          await _put(hash, bytes);
        }
        await _put(e.value, _encode(n));
      }
      await _ensureCollection();
      final saved = await dav.request(
        'PUT',
        dav.endpoint,
        match: etag,
        create: initial,
        body: _encode({
          'format': 'mangonotes-dav',
          'version': 2,
          'records': next,
        }),
      );
      if (initial && !isStrongDavEtag(saved.etag)) {
        // Some servers omit the tag on PUT but supply it on a later read.
        // Do not enable a new endpoint unless safe conditional sync is possible.
        final created = await dav.request('GET', dav.endpoint);
        if (!isStrongDavEtag(created.etag)) {
          throw const FormatException('WebDAV V2 requires a strong ETag.');
        }
      }
    }
    return IncrementalResult(
      next,
      [
        for (final e in incoming.entries)
          if (e.key.startsWith('n:')) await _materialize(e.value),
      ],
      [
        for (final e in incoming.entries)
          if (e.key.startsWith('f:')) e.value,
      ],
    );
  }
}
