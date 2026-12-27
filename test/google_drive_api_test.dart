import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/google_drive_api.dart';
import 'package:folio/data/google_drive_sync.dart';

const _account = 'account-a';
const _parent = 'my-root';
String hashOf(List<int> bytes) => sha256.convert(bytes).toString();

class _Stored {
  _Stored(this.metadata, [this.bytes = const []]);
  final Map<String, dynamic> metadata;
  List<int> bytes;
}

class _Upload {
  _Upload(this.metadata, this.total);
  final Map<String, dynamic> metadata;
  final int total;
  final bytes = BytesBuilder(copy: false);
}

/// A synthetic, in-memory Drive v3 HTTP protocol implementation. No real
/// user account, token, or network is touched by these tests.
class _FakeDrive implements DriveHttpTransport {
  final files = <String, _Stored>{};
  final calls = <(String, Uri)>[];
  final sessions = <String, _Upload>{};
  var ids = 0, creates = 0, pageSize = 1000;
  bool loseRootReply = false, loseObjectReply = false, loseChunkReply = false;
  bool badSessionLocation = false, incomplete = false, rejectFirstToken = false;
  String? accountOverride;
  String? sniffedMime;
  Set<String>? sniffOnlyHashes;
  bool delayChecksum = false;
  int statusQueries = 0;
  final _folderMime = 'application/vnd.google-apps.folder';

  DriveHttpResponse json(
    int code,
    Object? body, [
    Map<String, String> h = const {},
  ]) => DriveHttpResponse(code, utf8.encode(jsonEncode(body)), h);

  void addRoot(
    String id, {
    String parent = _parent,
    bool trashed = false,
    bool shared = false,
    bool marked = true,
  }) {
    files[id] = _Stored({
      'id': id,
      'name': 'MANGOnotes',
      'mimeType': _folderMime,
      'parents': [parent],
      'trashed': trashed,
      'shared': shared,
      'ownedByMe': true,
      if (marked)
        'appProperties': {
          GoogleDriveApi.protocolKey: GoogleDriveApi.protocolValue,
          GoogleDriveApi.kindKey: GoogleDriveApi.rootKind,
        },
    });
  }

  void addBlob(
    String id,
    String folder,
    String hash,
    List<int> data, {
    String kind = GoogleDriveApi.objectKind,
    bool marked = true,
    bool checksum = true,
    String mimeType = 'application/octet-stream',
  }) {
    files[id] = _Stored({
      'id': id,
      'name': 'collision.bin',
      'mimeType': mimeType,
      'parents': [folder],
      'trashed': false,
      'shared': false,
      'ownedByMe': true,
      'size': data.length.toString(),
      if (checksum) 'sha256Checksum': hashOf(data),
      if (marked)
        'appProperties': {
          GoogleDriveApi.protocolKey: GoogleDriveApi.protocolValue,
          GoogleDriveApi.kindKey: kind,
          GoogleDriveApi.hashKey: hash,
        },
    }, data.toList());
  }

  DriveHttpResponse create(Map<String, dynamic> meta, List<int> bytes) {
    final id = meta['id'] as String;
    if (files.containsKey(id)) return json(409, {});
    creates++;
    final root = meta['mimeType'] == _folderMime;
    final item = {
      ...meta,
      'parents': [
        for (final p in meta['parents'] as List) p == 'root' ? _parent : p,
      ],
      'trashed': false,
      'shared': false,
      'ownedByMe': true,
      if (!root) 'size': bytes.length.toString(),
      if (!root &&
          sniffedMime != null &&
          (sniffOnlyHashes == null || sniffOnlyHashes!.contains(hashOf(bytes))))
        'mimeType': sniffedMime,
      if (!root && !delayChecksum) 'sha256Checksum': hashOf(bytes),
    };
    files[id] = _Stored(item, bytes.toList());
    if (root && loseRootReply) {
      loseRootReply = false;
      throw const DriveApiException(0, 'simulated connection loss');
    }
    if (!root && loseObjectReply) {
      loseObjectReply = false;
      throw const DriveApiException(0, 'simulated connection loss');
    }
    return json(200, item);
  }

  @override
  Future<DriveHttpResponse> request(
    String method,
    Uri uri, {
    required Map<String, String> headers,
    required List<int> bytes,
    required int maxResponseBytes,
  }) async {
    expect(uri.scheme, 'https');
    expect(uri.host, 'www.googleapis.com');
    expect(
      headers['authorization'],
      anyOf('Bearer token-a', 'Bearer token-refreshed'),
    );
    calls.add((method, uri));
    if (rejectFirstToken && headers['authorization'] == 'Bearer token-a') {
      return json(401, {});
    }
    final path = uri.path;
    final query = uri.queryParameters;
    if (path == '/drive/v3/about') {
      return json(200, {
        'user': {
          'permissionId': accountOverride ?? _account,
          'emailAddress': 'fake@example.test',
        },
      });
    }
    if (path == '/drive/v3/files/generateIds') {
      return json(200, {
        'ids': ['gen${++ids}'],
      });
    }
    if (path == '/drive/v3/files' && method == 'GET') {
      final q = query['q']!;
      final props = RegExp(
        r"appProperties has \{ key='([^']+)' and value='([^']+)' \}",
      ).allMatches(q);
      final parent = RegExp(r"'([^']+)' in parents").firstMatch(q)?.group(1);
      final matching = files.values
          .where((file) {
            final m = file.metadata;
            if (parent != null &&
                !(m['parents'] as List).contains(
                  parent == 'root' ? _parent : parent,
                ))
              return false;
            final p = m['appProperties'];
            return props.every((e) => p is Map && p[e.group(1)] == e.group(2));
          })
          .map((f) => f.metadata)
          .toList();
      final offset = int.tryParse(query['pageToken'] ?? '') ?? 0;
      final page = matching.skip(offset).take(pageSize).toList();
      return json(200, {
        'files': page,
        'incompleteSearch': incomplete,
        if (offset + page.length < matching.length)
          'nextPageToken': (offset + page.length).toString(),
      });
    }
    if (path.startsWith('/drive/v3/files/') && method == 'GET') {
      final id = uri.pathSegments.last;
      final stored = files[id];
      if (stored == null) return json(404, {});
      if (query['alt'] == 'media') {
        return DriveHttpResponse(200, stored.bytes);
      }
      return json(200, stored.metadata);
    }
    if (path == '/drive/v3/files' && method == 'POST') {
      expect(query['ignoreDefaultVisibility'], 'true');
      return create(
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
        const [],
      );
    }
    if (path == '/upload/drive/v3/files' && method == 'POST') {
      expect(query['ignoreDefaultVisibility'], 'true');
      if (query['uploadType'] == 'multipart') {
        final boundary = headers['content-type']!.split('boundary=').last;
        final raw = latin1.decode(bytes);
        final metaStart = raw.indexOf('\r\n\r\n') + 4;
        final metaEnd = raw.indexOf('\r\n--$boundary', metaStart);
        final dataStart = raw.indexOf('\r\n\r\n', metaEnd) + 4;
        final dataEnd = raw.lastIndexOf('\r\n--$boundary--\r\n');
        final metadata =
            jsonDecode(utf8.decode(bytes.sublist(metaStart, metaEnd)))
                as Map<String, dynamic>;
        return create(metadata, bytes.sublist(dataStart, dataEnd));
      }
      if (query['uploadType'] == 'resumable') {
        final meta = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
        final id = meta['id'] as String;
        sessions[id] = _Upload(
          meta,
          int.parse(headers['x-upload-content-length']!),
        );
        return DriveHttpResponse(200, const [], {
          'Location': badSessionLocation
              ? 'https://evil.example/steal'
              : 'https://www.googleapis.com/upload/drive/v3/files?upload_id=$id',
        });
      }
    }
    if (path == '/upload/drive/v3/files' && method == 'PUT') {
      final upload = sessions[query['upload_id']]!;
      final range = headers['content-range']!;
      if (range.startsWith('bytes */')) {
        statusQueries++;
        expect(bytes, isEmpty);
        return DriveHttpResponse(308, const [], {
          if (upload.bytes.length != 0)
            'Range': 'bytes=0-${upload.bytes.length - 1}',
        });
      }
      final m = RegExp(
        r'^bytes ([0-9]+)-([0-9]+)/([0-9]+)$',
      ).firstMatch(range)!;
      expect(int.parse(m.group(1)!), upload.bytes.length);
      expect(int.parse(m.group(2)!) - int.parse(m.group(1)!) + 1, bytes.length);
      expect(int.parse(m.group(3)!), upload.total);
      upload.bytes.add(bytes);
      if (loseChunkReply) {
        loseChunkReply = false;
        throw const DriveApiException(0, 'simulated lost upload reply');
      }
      if (upload.bytes.length == upload.total) {
        return create(upload.metadata, upload.bytes.takeBytes());
      }
      return DriveHttpResponse(308, const [], {
        'Range': 'bytes=0-${upload.bytes.length - 1}',
      });
    }
    fail('Unexpected fake Drive request: $method $path');
  }
}

GoogleDriveApi api(
  _FakeDrive server, {
  Future<String?> Function()? load,
  Future<void> Function(String?)? save,
  bool qa = false,
}) => GoogleDriveApi(
  expectedAccountId: _account,
  accessToken: ({required bool forceRefresh}) async =>
      forceRefresh ? 'token-refreshed' : 'token-a',
  transport: server,
  loadPendingRootId: load,
  savePendingRootId: save,
  qaMode: qa,
);

void main() {
  test(
    'QA and production roots on the same account are strictly isolated',
    () async {
      final server = _FakeDrive();
      server.addRoot('production-root');
      final normal = api(server);
      expect(await normal.ensureRoot(), 'production-root');
      final before = server.files.keys.toSet();
      final qa = api(server, qa: true);
      final root = await qa.ensureRoot();
      expect(root, isNot('production-root'));
      expect(server.files[root]!.metadata['name'], 'MANGOnotes Test');
      expect(
        server.files[root]!.metadata['appProperties'][GoogleDriveApi
            .protocolKey],
        GoogleDriveApi.qaProtocolValue,
      );
      final data = [1, 2, 3], hash = hashOf(data);
      await qa.putImmutable(
        root,
        kind: GoogleDriveApi.objectKind,
        hash: hash,
        bytes: data,
      );
      expect(
        await normal.listFiles('production-root', GoogleDriveApi.objectKind),
        isEmpty,
      );
      expect(
        await api(server, qa: true).ensureRoot(expectedFolderId: root),
        root,
      );
      await expectLater(
        api(server, qa: true).ensureRoot(expectedFolderId: 'production-root'),
        throwsFormatException,
      );
      expect(server.files.keys.toSet().containsAll(before), true);
      expect(server.files['production-root']!.metadata['name'], 'MANGOnotes');
    },
  );

  test(
    'root creation persists generated identity, ignores same-name unmarked files, reuses folder',
    () async {
      final server = _FakeDrive()..addRoot('unrelated', marked: false);
      String? pending;
      final first = api(
        server,
        load: () async => pending,
        save: (id) async {
          expect(server.creates, 0);
          pending = id;
        },
      );
      final root = await first.ensureRoot();
      expect(pending, root);
      expect(root, isNot('unrelated'));
      expect(server.creates, 1);
      expect(await api(server, load: () async => pending).ensureRoot(), root);
      expect(await api(server).ensureRoot(expectedFolderId: root), root);
      expect(server.creates, 1);
      expect(
        server.files['unrelated']!.metadata.containsKey('appProperties'),
        false,
      );
    },
  );

  test(
    'lost root response and restart do not create a second folder',
    () async {
      final server = _FakeDrive()..loseRootReply = true;
      String? pending;
      final root = await api(
        server,
        save: (id) async {
          pending = id;
        },
      ).ensureRoot();
      expect(root, pending);
      expect(await api(server, load: () async => pending).ensureRoot(), root);
      expect(server.creates, 1);
    },
  );

  test(
    'pending generated ID without POST is retried rather than replaced',
    () async {
      final server = _FakeDrive();
      final root = await api(
        server,
        load: () async => 'pending-root',
      ).ensureRoot();
      expect(root, 'pending-root');
      expect(server.ids, 0);
      expect(server.creates, 1);
    },
  );

  for (final scenario in [
    'duplicate',
    'trashed',
    'moved',
    'shared',
    'missing',
    'wrong-bound',
    'incomplete',
  ]) {
    test('root validation fails closed: $scenario', () async {
      final server = _FakeDrive();
      String? expected;
      switch (scenario) {
        case 'duplicate':
          server.addRoot('a');
          server.addRoot('b');
          server.pageSize = 1;
        case 'trashed':
          server.addRoot('a', trashed: true);
        case 'moved':
          server.addRoot('a', parent: 'other-parent');
        case 'shared':
          server.addRoot('a', shared: true);
        case 'missing':
          expected = 'gone';
        case 'wrong-bound':
          server.addRoot('a');
          expected = 'different';
        case 'incomplete':
          server.incomplete = true;
      }
      await expectLater(
        api(server).ensureRoot(expectedFolderId: expected),
        throwsA(isA<FormatException>()),
      );
      expect(server.creates, 0);
    });
  }

  test(
    'wrong OAuth account blocks all file operations; 401 can refresh same account',
    () async {
      final bad = _FakeDrive()..accountOverride = 'account-b';
      await expectLater(
        api(bad).ensureRoot(),
        throwsA(
          isA<DriveApiException>()
              .having((e) => e.status, 'status', 403)
              .having((e) => e.phase, 'phase', 'root/authorize'),
        ),
      );
      expect(bad.calls.map((c) => c.$2.path), ['/drive/v3/about']);
      final refreshed = _FakeDrive()..rejectFirstToken = true;
      final root = await api(refreshed).ensureRoot();
      expect(root, 'gen1');
    },
  );

  test(
    'immutable multipart content, lost POST reply, and same-hash duplicates',
    () async {
      final server = _FakeDrive();
      final store = api(server);
      final root = await store.ensureRoot();
      final data = utf8.encode('synthetic note');
      final digest = hashOf(data);
      server.loseObjectReply = true;
      await store.putImmutable(
        root,
        kind: GoogleDriveApi.objectKind,
        hash: digest,
        bytes: data,
      );
      expect(server.creates, 2);
      final first = (await store.listFiles(
        root,
        GoogleDriveApi.objectKind,
      )).single;
      expect(await store.readFile(first), data);
      server.addBlob('same-hash', root, digest, data);
      server.addBlob('unrelated', root, digest, data, marked: false);
      server.pageSize = 1;
      expect(
        (await store.listFiles(root, GoogleDriveApi.objectKind)).length,
        2,
      );
      await store.putImmutable(
        root,
        kind: GoogleDriveApi.objectKind,
        hash: digest,
        bytes: data,
      );
      expect(server.creates, 2);
      expect(server.calls.any((c) => c.$2.path.endsWith('/unrelated')), false);
      server.addBlob(
        'corrupt',
        root,
        digest,
        utf8.encode('bad'),
        checksum: false,
      );
      await expectLater(
        store.putImmutable(
          root,
          kind: GoogleDriveApi.objectKind,
          hash: digest,
          bytes: data,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(server.creates, 2);
    },
  );

  test(
    'forged stored-file ID or moved data cannot leak unrelated content',
    () async {
      final server = _FakeDrive();
      final store = api(server);
      final root = await store.ensureRoot();
      final data = utf8.encode('fake secret');
      final digest = hashOf(data);
      server.addBlob('unrelated', root, digest, data, marked: false);
      final forged = DriveStoredFile(
        id: 'unrelated',
        folderId: root,
        kind: GoogleDriveApi.objectKind,
        hash: digest,
      );
      await expectLater(
        store.readFile(forged),
        throwsA(isA<FormatException>()),
      );
      expect(
        server.calls.any(
          (c) =>
              c.$2.path.endsWith('/unrelated') &&
              c.$2.queryParameters['alt'] == 'media',
        ),
        false,
      );
      await store.putImmutable(
        root,
        kind: GoogleDriveApi.objectKind,
        hash: digest,
        bytes: data,
      );
      final file = (await store.listFiles(
        root,
        GoogleDriveApi.objectKind,
      )).single;
      server.files[file.id]!.metadata['parents'] = ['other-folder'];
      await expectLater(store.readFile(file), throwsA(isA<FormatException>()));
      server.files[root]!.metadata['shared'] = true;
      await expectLater(
        store.putImmutable(
          root,
          kind: GoogleDriveApi.commitKind,
          hash: digest,
          bytes: data,
        ),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test(
    'resumable upload resumes after lost chunk acknowledgement using server range',
    () async {
      final server = _FakeDrive()..loseChunkReply = true;
      final store = api(server);
      final root = await store.ensureRoot();
      final data = Uint8List(5 * 1024 * 1024 + 77);
      data[100] = 123;
      data.last = 99;
      final digest = hashOf(data);
      await store.putImmutable(
        root,
        kind: GoogleDriveApi.objectKind,
        hash: digest,
        bytes: data,
      );
      expect(server.statusQueries, 1);
      expect(server.creates, 2);
      final file = (await store.listFiles(
        root,
        GoogleDriveApi.objectKind,
      )).single;
      expect(hashOf(await store.readFile(file)), digest);
    },
  );

  test(
    'competing folder appearing during a sync blocks revision publication',
    () async {
      final server = _FakeDrive();
      final store = api(server);
      final root = await store.ensureRoot();
      final data = utf8.encode('synthetic revision');
      final digest = hashOf(data);
      await store.putImmutable(
        root,
        kind: GoogleDriveApi.objectKind,
        hash: digest,
        bytes: data,
      );
      server.addRoot('other-device-creation');
      await expectLater(
        store.putImmutable(
          root,
          kind: GoogleDriveApi.commitKind,
          hash: digest,
          bytes: data,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(server.creates, 2);
      expect(
        server.files.values.any(
          (f) =>
              (f.metadata['appProperties'] as Map?)?[GoogleDriveApi.kindKey] ==
              GoogleDriveApi.commitKind,
        ),
        false,
      );
    },
  );

  test(
    'Drive MIME-sniffs uploaded audio as video/mp4; reuse exact immutable hash',
    () async {
      final server = _FakeDrive()..sniffedMime = 'video/mp4';
      final store = api(server);
      final root = await store.ensureRoot();
      // Synthetic ISO BMFF prefix as in an audio container; no actual user file.
      final data = Uint8List.fromList([
        0,
        0,
        0,
        24,
        102,
        116,
        121,
        112,
        77,
        52,
        65,
        32,
        1,
        2,
        3,
      ]);
      final digest = hashOf(data);
      await store.putImmutable(
        root,
        kind: GoogleDriveApi.objectKind,
        hash: digest,
        bytes: data,
      );
      final file = (await store.listFiles(
        root,
        GoogleDriveApi.objectKind,
      )).single;
      expect(server.files[file.id]!.metadata['mimeType'], 'video/mp4');
      expect(file.checksumVerified, isTrue);
      expect(await store.readFile(file), data);
      await store.putImmutable(
        root,
        kind: GoogleDriveApi.objectKind,
        hash: digest,
        bytes: data,
      );
      expect(server.creates, 2);
    },
  );

  test(
    'actual sync engine publishes and pulls audio through sniffing Drive HTTP transport',
    () async {
      final audio = Uint8List.fromList([
        0,
        0,
        0,
        24,
        102,
        116,
        121,
        112,
        77,
        52,
        65,
        32,
        1,
        2,
        3,
      ]);
      final digest = hashOf(audio);
      final server = _FakeDrive()
        ..sniffedMime = 'video/mp4'
        ..sniffOnlyHashes = {digest}
        ..delayChecksum = true;
      final first = api(server);
      final root = await first.ensureRoot();
      final note = <String, dynamic>{
        'id': 'audio-note',
        'folder': 'notes',
        'title': 'Synthetic recording',
        'tags': '#demo',
        'locked': false,
        'purged': false,
        'pinned': false,
        'created': 1,
        'updated': 1,
        'deleted': null,
        'blocks': [
          {
            'id': 'file',
            'type': 'file',
            'name': 'voice.m4a',
            'mime': 'audio/mp4',
            'sha256': digest,
          },
        ],
      };
      final sent = await GoogleDriveSync(first).sync(
        folderId: root,
        local: {'n:audio-note': note},
        baseline: {},
        protected: {},
        readAttachment: (hash) async {
          expect(hash, digest);
          return audio;
        },
      );
      expect(sent.baseline.containsKey('n:audio-note'), true);
      expect(
        (await first.listFiles(root, GoogleDriveApi.commitKind)).length,
        1,
      );
      expect(
        server.files.values
            .where((f) => f.metadata['mimeType'] == 'video/mp4')
            .length,
        1,
      );
      final before = server.creates;
      final second = api(server);
      expect(await second.ensureRoot(), root);
      final received = await GoogleDriveSync(second).sync(
        folderId: root,
        local: {},
        baseline: {},
        protected: {},
        readAttachment: (_) async => throw StateError('Must pull remote audio'),
      );
      expect(received.baseline, sent.baseline);
      expect(
        received.notes.single['blocks'].single['data'],
        base64Encode(audio),
      );
      expect(received.notes.single['blocks'].single['mime'], 'audio/mp4');
      expect(server.creates, before);
    },
  );

  test(
    'sniffed binary with delayed checksum must read back actual bytes',
    () async {
      final server = _FakeDrive()
        ..sniffedMime = 'audio/mp4'
        ..delayChecksum = true;
      final store = api(server);
      final root = await store.ensureRoot();
      final data = utf8.encode('synthetic audio content');
      final digest = hashOf(data);
      await store.putImmutable(
        root,
        kind: GoogleDriveApi.objectKind,
        hash: digest,
        bytes: data,
      );
      final file = (await store.listFiles(
        root,
        GoogleDriveApi.objectKind,
      )).single;
      expect(file.checksumVerified, isFalse);
      int reads() => server.calls
          .where(
            (c) =>
                c.$2.path.endsWith('/${file.id}') &&
                c.$2.queryParameters['alt'] == 'media',
          )
          .length;
      expect(reads(), 1);
      server.files[file.id]!.metadata['sha256Checksum'] = '';
      await store.putImmutable(
        root,
        kind: GoogleDriveApi.objectKind,
        hash: digest,
        bytes: data,
      );
      expect(reads(), 2);
      expect(
        (await store.listFiles(
          root,
          GoogleDriveApi.objectKind,
        )).single.checksumVerified,
        isFalse,
      );
      server.files[file.id]!.bytes = utf8.encode('damaged');
      await expectLater(
        store.readFile(file),
        throwsA(
          isA<DriveFormatException>().having(
            (e) => e.phase,
            'phase',
            'object/verify-content',
          ),
        ),
      );
      expect(server.creates, 2);
    },
  );

  for (final mime in [
    'application/vnd.google-apps.document',
    'application/vnd.google-apps.shortcut',
    'application/vnd.google-apps.folder',
    'APPLICATION/VND.GOOGLE-APPS.SPREADSHEET',
    'application/*',
    'not-a-mime',
    'video/mp4\n',
  ]) {
    test(
      'reject native/malformed MIME without fetching its content: $mime',
      () async {
        final server = _FakeDrive();
        final store = api(server);
        final root = await store.ensureRoot();
        final data = utf8.encode('synthetic revision');
        final digest = hashOf(data);
        server.addBlob(
          'native',
          root,
          digest,
          data,
          kind: GoogleDriveApi.commitKind,
          mimeType: mime,
        );
        await expectLater(
          store.listFiles(root, GoogleDriveApi.commitKind),
          throwsA(
            isA<DriveFormatException>().having(
              (e) => e.phase,
              'phase',
              'commit/verify-metadata',
            ),
          ),
        );
        expect(
          server.calls.any(
            (c) =>
                c.$2.path.endsWith('/native') &&
                c.$2.queryParameters['alt'] == 'media',
          ),
          false,
        );
        expect(server.creates, 1);
      },
    );
  }

  test(
    'malicious resumable Location is rejected before credentials are sent',
    () async {
      final server = _FakeDrive()..badSessionLocation = true;
      final store = api(server);
      final root = await store.ensureRoot();
      final data = Uint8List(5 * 1024 * 1024 + 1);
      await expectLater(
        store.putImmutable(
          root,
          kind: GoogleDriveApi.objectKind,
          hash: hashOf(data),
          bytes: data,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        server.calls.every((c) => c.$2.host == 'www.googleapis.com'),
        true,
      );
      expect(server.calls.any((c) => c.$1 == 'PUT'), false);
      expect(server.creates, 1);
    },
  );
}
