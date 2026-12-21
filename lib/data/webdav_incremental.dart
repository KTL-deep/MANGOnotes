import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'webdav_blob_resume.dart';

typedef DavRecord = Map<String, dynamic>;
String davDigest(List<int> bytes) => sha256.convert(bytes).toString();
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
  DavTransport(this.client, this.auth, this.endpoint, {
    this.robustReads = false,
    this.partialDirectory,
  });
  final HttpClient client;
  final String auth;
  final Uri endpoint;
  final bool robustReads;
  final Directory? partialDirectory;
  static const timeout = Duration(seconds: 25);

  Future<HttpClientResponse> _response(HttpClient hop, String method, Uri uri, {
    List<int>? body, String? match, bool create = false, Set<int> ok = const {},
    int? offset,
  }) async {
    if (uri.origin != endpoint.origin)
      throw const FormatException('WebDAV origin changed.');
    final q = await hop.openUrl(method, uri).timeout(
      robustReads ? const Duration(seconds: 8) : timeout,
    );
    q.followRedirects = false;
    q.headers.set('Authorization', auth);
    if (offset != null) {
      q.headers.set('Accept-Encoding', 'identity');
      if (offset > 0) q.headers.set('Range', 'bytes=$offset-');
    }
    if (match != null) q.headers.set('If-Match', match);
    if (create) q.headers.set('If-None-Match', '*');
    if (body != null) {
      q.headers.contentType = ContentType.binary;
      q.contentLength = body.length;
      q.add(body);
    }
    final r = await q.close().timeout(timeout);
    final code = r.statusCode;
    if ((code < 200 || code >= 300) && !ok.contains(code)) {
      final retry = r.headers.value('Retry-After');
      await r.drain<void>().timeout(timeout);
      throw davFailure(code, method, retry);
    }
    return r;
  }

  static bool _transientRead(Object e) =>
      e is TimeoutException || e is SocketException || e is HttpException ||
      (e is DavException && (e.status == 502 || e.status == 504));

  Future<_Reply> request(
    String method,
    Uri uri, {
    List<int>? body,
    String? match,
    bool create = false,
    Set<int> ok = const {},
  }) async {
    Future<_Reply> attempt(HttpClient hop) async {
      final r = await _response(hop, method, uri, body: body, match: match,
          create: create, ok: ok);
      final bytes = BytesBuilder(copy: false);
      await r.timeout(timeout).forEach(bytes.add);
      return (code: r.statusCode, bytes: bytes.takeBytes(), etag: r.headers.value('ETag'));
    }

    try {
      return await attempt(client);
    } catch (e) {
      // Only read-only requests can reattempt, under the opt-in policy.
      // Authentication, certificate rejection, server cooldown and 412 are
      // not retried. Never replay a mutation with an unknown outcome.
      if (!robustReads || (method != 'GET' && method != 'HEAD') ||
          body != null || !_transientRead(e)) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final fresh = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      try {
        return await attempt(fresh);
      } finally {
        fresh.close(force: true);
      }
    }
  }

  Future<List<int>> readAttachment(Uri uri, String digest) async {
    final cache = partialDirectory;
    if (cache == null) return (await request('GET', uri)).bytes;
    return DavBlobResume(cache).read(digest, (offset, consume) async {
      final fresh = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      try {
        final response = await _response(fresh, 'GET', uri,
            offset: offset, ok: {416});
        if (response.statusCode != 200 && response.statusCode != 206 &&
            !(response.statusCode == 416 && offset > 0)) {
          throw const FormatException('Unexpected status when loading immutable bytes.');
        }
        await consume(response);
      } finally {
        fresh.close(force: true);
      }
    });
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
  IncrementalWebDav(this.dav, {this.sharded = false});
  final bool sharded;
  static const shardedFolder = 'MANGOnotes-sharded';
  static const shardedMarker = 'stamp.json';
  static const _shardedFormat = 'mangonotes-sharded-1';
  final DavTransport dav;
  static const filename = 'sync-v2.folio';
  static bool isShardedMarker(Uri? uri) {
    final path = uri?.pathSegments ?? const [];
    return path.length >= 2 && path[path.length - 2] == shardedFolder &&
        path.last == shardedMarker;
  }

  static Uri? prepareShardedMarker(Uri? uri) {
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
        uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment ||
        isShardedMarker(uri)) return null;
    final path = uri.pathSegments.toList();
    if (path.isEmpty || !const ['sync.folio', filename].contains(path.last)) return null;
    path.removeLast();
    if (path.isNotEmpty && path.last == 'MANGOnotes') path.removeLast();
    return uri.replace(pathSegments: [...path, shardedFolder, shardedMarker]);
  }

  static String recordDigest(DavRecord record, {bool sharded = false}) =>
      davDigest(_recordBytes(record, sharded));
  static List<int> _recordBytes(DavRecord record, bool sharded) =>
      _encode(sharded ? {'v': 1, 'record': record} : record);

  final _cache = <Uri, List<int>>{};
  bool _collectionMade = false;
  final _sent = <Uri>{};

  List<String> get _prefix => dav.endpoint.pathSegments
      .take(dav.endpoint.pathSegments.length - 1)
      .toList();
  Uri _at(List<String> tail) =>
      dav.endpoint.replace(pathSegments: [..._prefix, ...tail]);
  Uri _object(String hash) => _at(sharded
      ? ['files', hash] : ['mangonotes-v2-objects', hash]);
  Uri _recordObject(String key, String hash) => sharded
      ? _at([key.startsWith('n:') ? 'notes' : 'folders',
          '${davDigest(utf8.encode(key))}-$hash.json'])
      : _object(hash);
  Uri _metadataObject(String hash) => _at(['meta', '$hash.json']);
  List<int> _encodeRecord(DavRecord record) => _recordBytes(record, sharded);
  Map<String, String> _onlyKind(Map<String, String> index, String prefix) =>
      Map.fromEntries(index.entries.where((e) => e.key.startsWith(prefix)));

  List<int> _encodeMetadata(Map<String, String> folders) =>
      _encode({'v': 1, 'folders': folders});

  String _requiredHash(Object? raw) {
    if (raw is! String || !_hash.hasMatch(raw)) {
      throw const FormatException('Invalid WebDAV object hash.');
    }
    return raw;
  }

  Future<List<int>> _load(String hash, {Uri? object}) async {
    _requiredHash(hash);
    final location = object ?? _object(hash);
    if (_cache.containsKey(location)) return _cache[location]!;
    final bytes = sharded && object == null
        ? await dav.readAttachment(location, hash)
        : (await dav.request('GET', location)).bytes;
    if (davDigest(bytes) != hash)
      throw const FormatException('WebDAV object hash mismatch.');
    return _cache[location] = bytes;
  }

  Future<void> _ensureCollection() async {
    if (_collectionMade) return;
    if (_prefix.isNotEmpty) await dav.request('MKCOL', _at([]), ok: {405});
    for (final name in sharded
        ? ['notes', 'folders', 'files', 'meta'] : ['mangonotes-v2-objects']) {
      await dav.request('MKCOL', _at([name]), ok: {405});
    }
    _collectionMade = true;
  }

  Future<void> _put(String hash, List<int> bytes, {Uri? object}) async {
    _requiredHash(hash);
    final location = object ?? _object(hash);
    if (_sent.contains(location)) return;
    if (davDigest(bytes) != hash)
      throw const FormatException('WebDAV upload bytes do not match their checksum.');
    await _ensureCollection();
    final r = await dav.request(
      'PUT', location, body: bytes, create: true, ok: {412},
    );
    if (r.code == 412) {
      final existing = await dav.request('GET', location);
      if (davDigest(existing.bytes) != hash)
        throw const FormatException('WebDAV object hash mismatch.');
    }
    _sent.add(location);
    _cache[location] = bytes;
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
    final decoded = _map(jsonDecode(utf8.decode(
      await _load(hash, object: _recordObject(key, hash)),
    )));
    if (sharded && decoded['v'] != 1) {
      throw const FormatException('Unknown sharded record version.');
    }
    final n = sharded ? _map(decoded['record']) : decoded;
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
    bool requireEmpty = false,
    bool readOnly = false,
  }) async {
    if (sharded && (!isShardedMarker(dav.endpoint) || dav.endpoint.userInfo.isNotEmpty ||
        dav.endpoint.hasFragment || dav.endpoint.hasQuery)) {
      throw const FormatException('Sharded WebDAV requires an isolated marker.');
    }
    if (sharded && local.values.any((r) => r['locked'] == true)) {
      throw const FormatException('Protected notes cannot be uploaded.');
    }
    final head = await dav.request('GET', dav.endpoint, ok: {404, 409});
    final initial = head.code != 200;
    if (requireEmpty && !initial) {
      throw StateError('The destination already has a sync marker.');
    }
    if (initial && (readOnly || (sharded && baseline.isNotEmpty))) {
      throw StateError('The destination marker is missing. Restore or check the server before syncing.');
    }
    final remote = <String, String>{}, migrated = <String, DavRecord>{};
    if (!initial) {
      if (!isStrongDavEtag(head.etag)) {
        throw const FormatException('WebDAV V2 requires a strong ETag.');
      }
      final m = _map(jsonDecode(utf8.decode(head.bytes)));
      if (sharded) {
        if (m['format'] != _shardedFormat || m['version'] != 1) {
          throw const FormatException('Unsupported sharded WebDAV marker.');
        }
        final revision = _requiredHash(m['metadata']);
        final noteIndex = parseIndex(m['notes']);
        if (noteIndex.keys.any((key) => !key.startsWith('n:'))) {
          throw const FormatException('Wrong record kind in the note index.');
        }
        remote.addAll(noteIndex);
        final knownFolders = _onlyKind(baseline, 'f:');
        if (davDigest(_encodeMetadata(knownFolders)) == revision) {
          remote.addAll(knownFolders);
        } else {
          final metadata = _map(jsonDecode(utf8.decode(
            await _load(revision, object: _metadataObject(revision)),
          )));
          if (metadata['v'] != 1) {
            throw const FormatException('Unsupported sharded WebDAV metadata.');
          }
          final folders = parseIndex(metadata['folders']);
          if (folders.keys.any((key) => !key.startsWith('f:'))) {
            throw const FormatException('Wrong record kind in the folder index.');
          }
          remote.addAll(folders);
        }
      } else {
        if (m['format'] != 'mangonotes-dav' || m['version'] != 2) {
          throw const FormatException('Unsupported WebDAV manifest.');
        }
        remote.addAll(parseIndex(m['records']));
      }
    } else if (!sharded) {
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
                  _cache[_object(hash)] = bytes;
                }
              }
              n = portableNote(n);
            }
            final bytes = _encodeRecord(n), hash = davDigest(bytes);
            _cache[_recordObject(key, hash)] = bytes;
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
      next[key] = davDigest(_encodeRecord(n));
    }

    for (final key in {...remote.keys, ...local.keys}) {
      if (protected.contains(key)) continue;
      final mine = local[key], there = remote[key], previous = baseline[key];
      final here = mine == null ? null : davDigest(_encodeRecord(mine));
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
      if (readOnly) throw StateError('A read-only sync cannot publish records.');
      final etag = head.etag;
      final known = initial ? <String>{} : remote.values.toSet();
      for (final e in next.entries) {
        final n = outgoing[e.key] ?? migrated[e.key];
        if (n == null || (sharded
            ? !initial && remote[e.key] == e.value
            : known.contains(e.value))) continue;
        for (final b in n['blocks'] as List? ?? const []) {
          if (b['type'] != 'file') continue;
          final hash = b['sha256'] as String;
          if (!_hash.hasMatch(hash))
            throw const FormatException('Invalid attachment hash.');
          if (sharded && b['size'] is int && (b['size'] as int) > DavBlobResume.maxBytes) {
            throw const FormatException('Attachment exceeds separate-sync size limit.');
          }
          if (_sent.contains(_object(hash))) continue;
          final probe = await dav.request(
            'HEAD',
            _object(hash),
            ok: {404, 409},
          );
          if (probe.code == 200) {
            _sent.add(_object(hash));
            continue;
          }
          List<int>? bytes = _cache[_object(hash)];
          if (bytes == null) {
            try {
              bytes = await readAttachment(hash);
            } on FileSystemException {
              bytes = await _load(hash);
            }
          }
          if (sharded && bytes.length > DavBlobResume.maxBytes) {
            throw const FormatException('Attachment exceeds separate-sync size limit.');
          }
          await _put(hash, bytes);
        }
        await _put(e.value, _encodeRecord(n), object: _recordObject(e.key, e.value));
      }
      await _ensureCollection();
      final Map<String, Object> marker;
      if (sharded) {
        final metadata = _encodeMetadata(_onlyKind(next, 'f:'));
        final revision = davDigest(metadata);
        if (initial || davDigest(_encodeMetadata(_onlyKind(remote, 'f:'))) != revision) {
          await _put(revision, metadata, object: _metadataObject(revision));
        }
        marker = {'format': _shardedFormat, 'version': 1,
          'notes': _onlyKind(next, 'n:'), 'metadata': revision};
      } else {
        marker = {'format': 'mangonotes-dav', 'version': 2, 'records': next};
      }
      final saved = await dav.request(
        'PUT',
        dav.endpoint,
        match: etag,
        create: initial,
        body: _encode(marker),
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
