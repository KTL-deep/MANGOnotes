import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/webdav_incremental.dart';
import 'package:folio/data/webdav_sharded_migration.dart';
import 'package:folio/models.dart';

void main() {
  const root = '/dav/MANGOnotes-sharded';
  const marker = '$root/stamp.json';
  late HttpServer server;
  late Uri uri;
  late List<HttpClient> clients;
  late Map<String, List<int>> files;
  late List<(String, String)> requests;
  late Set<String> directories;
  late bool dropAck, race, weak, canRange;
  late int markerReadFailures;
  late List<String?> rangeRequests;
  var markerWrites = 0;
  String etag(List<int> bytes) => '"${davDigest(bytes)}"';

  setUp(() async {
    clients = [];
    files = {'/dav/sync-v2.folio': [1, 2, 3], '/dav/sync.folio': [4, 5]};
    requests = [];
    directories = {'/dav'};
    dropAck = false;
    race = false;
    weak = false;
    canRange = true;
    rangeRequests = [];
    markerReadFailures = 0;
    markerWrites = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    uri = Uri.parse('http://127.0.0.1:${server.port}$marker');
    server.listen((req) async {
      final path = req.uri.path;
      requests.add((req.method, path));
      final parent = path.substring(0, path.lastIndexOf('/'));
      final old = files[path];
      final resp = req.response;
      expect(req.headers.value('Authorization'), 'Basic fixture');
      switch (req.method) {
        case 'GET':
        case 'HEAD':
          resp.statusCode = old == null ? 404 : 200;
          if (path == marker && markerReadFailures > 0) {
            markerReadFailures--;
            resp.statusCode = 502;
          } else if (old != null) {
            resp.headers.set('ETag', '${weak && path == marker ? "W/" : ""}${etag(old)}');
            if (req.method == 'GET' && path.startsWith('$root/files/')) {
              final range = req.headers.value('Range');
              rangeRequests.add(range);
              if (range != null && canRange) {
                final from = int.parse(range.substring(6, range.length - 1));
                if (from >= old.length) {
                  resp.statusCode = 416;
                } else {
                  resp.statusCode = 206;
                  resp.headers.set('Content-Range', 'bytes $from-${old.length - 1}/${old.length}');
                  resp.add(old.sublist(from));
                }
              } else {
                resp.add(old);
              }
            } else if (req.method == 'GET') {
              resp.add(old);
            }
          }
        case 'MKCOL':
          resp.statusCode = !directories.contains(parent) ? 409 :
              directories.add(path) ? 201 : 405;
        case 'PUT':
          final bytes = await req.expand((chunk) => chunk).toList();
          final create = req.headers.value('If-None-Match') == '*';
          final match = req.headers.value('If-Match');
          if (!directories.contains(parent)) {
            resp.statusCode = 409;
          } else if (create && old != null ||
              match != null && (old == null || match != etag(old)) ||
              race && path == marker) {
            resp.statusCode = 412;
          } else if ((create || match != null) && path.startsWith('$root/')) {
            files[path] = bytes;
            if (path == marker) markerWrites++;
            if (path == marker && dropAck) {
              dropAck = false;
              (await resp.detachSocket(writeHeaders: false)).destroy();
              return;
            }
            resp.statusCode = old == null ? 201 : 204;
            resp.headers.set('ETag', etag(bytes));
          } else {
            resp.statusCode = 400;
          }
        default:
          resp.statusCode = 405;
      }
      await resp.close();
    });
  });
  tearDown(() async {
    for (final client in clients) { client.close(force: true); }
    await server.close(force: true);
  });
  DavTransport transport({Directory? partialDirectory}) {
    final client = HttpClient();
    clients.add(client);
    return DavTransport(client, 'Basic fixture', uri,
        robustReads: true, partialDirectory: partialDirectory);
  }

  final blob = utf8.encode('binary fixture');
  DavRecord note(String first, String second, int revision) => portableNote(Note(
    id: 'mango-note', updated: revision, created: 1, title: 'Надёжность',
    blocks: [
      {'id': 'a', 'type': 'text', 'text': first},
      {'id': 'b', 'type': 'text', 'text': second},
      {'id': 'c', 'type': 'file', 'name': 'demo.txt', 'data': base64Encode(blob)},
    ],
  ).json());
  final folder = Folder(id: 'smart', name: 'Фильтр', updated: 1, rule: '{"tag":"#work"}').json();

  Future<IncrementalResult> sync(DavRecord? n, [Map<String, String> base = const {}]) =>
      IncrementalWebDav(transport(), sharded: true).sync(
        local: {if (n != null) ...{'n:mango-note': n, 'f:smart': folder}},
        protected: const {}, baseline: base, readAttachment: (_) async => blob,
      );

  test('new namespace uses note files, metadata, dedup and a single idle GET', () async {
    final first = await sync(note('A', 'B', 1));
    expect(files.keys.where((p) => p.startsWith('$root/notes/')), hasLength(1));
    expect(files.keys.where((p) => p.startsWith('$root/meta/')), hasLength(1));
    expect(files['$root/files/${davDigest(blob)}'], blob);
    expect(requests.any((r) => !r.$2.startsWith('$root')), false);
    final second = await sync(null);
    expect(second.notes.single['id'], 'mango-note');
    expect(second.notes.single['blocks'].last['data'], base64Encode(blob));
    expect(second.folders, [folder]);
    requests.clear();
    await sync(note('A', 'B', 1), first.baseline);
    expect(requests, [('GET', marker)]);
    requests.clear();
    await sync(note('X', 'B', 2), first.baseline);
    expect(requests.any((r) => r.$1 == 'PUT' && r.$2.startsWith('$root/files/')), false);
    expect(files.keys.where((p) => p.startsWith('$root/notes/')), hasLength(2));
    expect(files['/dav/sync-v2.folio'], [1, 2, 3]);
    expect(files['/dav/sync.folio'], [4, 5]);
  });

  test('conditional marker races and a lost acknowledgement cannot overwrite or replay', () async {
    final first = await sync(note('A', 'B', 1));
    race = true;
    final original = List<int>.of(files[marker]!);
    await expectLater(sync(note('X', 'B', 2), first.baseline),
        throwsA(isA<DavException>().having((e) => e.status, 'status', 412)));
    expect(files[marker], original);
    race = false;
    dropAck = true;
    await expectLater(sync(note('X', 'B', 2), first.baseline),
        throwsA(anyOf(isA<HttpException>(), isA<SocketException>())));
    expect(markerWrites, 2);
    requests.clear();
    await sync(note('X', 'B', 2), first.baseline);
    expect(requests, [('GET', marker)]);
    expect(markerWrites, 2);
    weak = true;
    await expectLater(sync(note('Y', 'B', 3), first.baseline),
      throwsA(isA<FormatException>()));
    expect(markerWrites, 2);
  });

  test('a previously acknowledged missing marker is not recreated', () async {
    final first = await sync(note('A', 'B', 1));
    files.remove(marker);
    requests.clear();
    await expectLater(sync(note('new', 'B', 2), first.baseline), throwsStateError);
    expect(requests, [('GET', marker)]);
    expect(markerWrites, 1);
  });

  test('transient marker reads retry once, without replaying mutations', () async {
    final first = await sync(note('A', 'B', 1));
    requests.clear();
    markerReadFailures = 1;
    await sync(note('A', 'B', 1), first.baseline);
    expect(requests, [('GET', marker), ('GET', marker)]);
    requests.clear();
    markerReadFailures = 2;
    await expectLater(sync(note('A', 'B', 1), first.baseline), throwsA(isA<DavException>()));
    expect(requests, [('GET', marker), ('GET', marker)]);
  });

  test('Range after reopening, 200 fallback and corrupt partial recovery use exact bytes', () async {
    await sync(note('A', 'B', 1));
    final stage = await Directory.systemTemp.createTemp('folio-shards');
    addTearDown(() => stage.delete(recursive: true));
    final digest = davDigest(blob);
    final part = File('${stage.path}/$digest.part');
    final object = uri.replace(path: '$root/files/$digest');
    await part.writeAsBytes(blob.sublist(0, 5));
    expect(await transport(partialDirectory: stage).readAttachment(object, digest), blob);
    expect(await part.exists(), false);
    expect(rangeRequests, ['bytes=5-']);

    rangeRequests.clear();
    canRange = false;
    await part.writeAsBytes([255, 0, 0]);
    expect(await transport(partialDirectory: stage).readAttachment(object, digest), blob);
    expect(rangeRequests, ['bytes=3-']);
    expect(await part.exists(), false);

    rangeRequests.clear();
    canRange = true;
    await part.writeAsBytes([255, 0, 0]);
    expect(await transport(partialDirectory: stage).readAttachment(object, digest), blob);
    expect(rangeRequests, ['bytes=3-', null]);
    expect(await part.exists(), false);

    rangeRequests.clear();
    await part.writeAsBytes(blob);
    expect(await transport(partialDirectory: stage).readAttachment(object, digest), blob);
    expect(rangeRequests, ['bytes=${blob.length}-', null]);
  });

  test('three-way edits converge and competing copies are deterministic', () async {
    final first = await sync(note('A', 'B', 1));
    await sync(note('X', 'B', 2), first.baseline);
    final merged = await sync(note('A', 'Y', 3), first.baseline);
    expect(merged.notes.single['blocks'][0]['text'], 'X');
    expect(merged.notes.single['blocks'][1]['text'], 'Y');
    await sync(note('LEFT', 'Y', 4), merged.baseline);
    await sync(note('RIGHT', 'Y', 5), merged.baseline);
    await sync(note('RIGHT', 'Y', 5), merged.baseline);
    final latest = await sync(null);
    expect(latest.notes.where((n) => (n['id'] as String).startsWith('conflict-')), hasLength(1));
  });

  test('Mango .folio preview and migration preserve IDs and never transfer protected rows', () async {
    final unlocked = Note(id: 'mango-note', title: 'mango upload', updated: 1, blocks: [
      {'id': 'file', 'type': 'file', 'name': 'file.txt', 'data': base64Encode(blob)},
    ]).json();
    final source = jsonEncode({
      'format': 'folio', 'version': 1,
      'folders': [folder],
      'notes': [
        unlocked,
        Note(id: 'trashed', title: 'trash', deleted: 1).json(),
        Note(id: 'purged', title: 'removed', deleted: 1, purged: true).json(),
        Note(id: 'conflict-previous', title: 'kept conflict').json(),
        {'id': 'secret-test', 'locked': true, 'cipher': 'DO-NOT-TRANSFER-OPAQUE'},
      ],
    });
    final seed = ShardedDavSeed.parse(source);
    expect(seed.counts, {'activeNotes': 2, 'trashedNotes': 1, 'tombstones': 1,
      'conflictCopies': 1, 'folders': 1, 'removedFolders': 0, 'attachmentReferences': 1,
      'protectedSkipped': 1, 'uniqueAttachments': 1});
    expect(requests, isEmpty);
    await seed.uploadAndVerify(transport());
    expect(markerWrites, 1);
    expect(files.values.any((b) => utf8.decode(b).contains('DO-NOT-TRANSFER-OPAQUE')), false);
    expect((await sync(null)).notes.map((n) => n['id']),
      unorderedEquals(['mango-note', 'trashed', 'purged', 'conflict-previous']));
    requests.clear();
    await expectLater(seed.uploadAndVerify(transport()), throwsStateError);
    expect(requests, [('GET', marker)]);
    expect(markerWrites, 1);
  });
}
