import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/webdav_incremental.dart';

DavRecord note(String first, String second, int rev, {bool file = false}) => {
  'id': 'demo',
  'updated': rev,
  'title': 'Тест',
  'blocks': [
    {'id': 'a', 'type': 'text', 'text': first},
    {'id': 'b', 'type': 'text', 'text': second},
    if (file)
      {
        'id': 'c',
        'type': 'file',
        'name': 'demo',
        'sha256': davDigest([1, 2, 3]),
      },
  ],
};

void main() {
  test('merges different blocks, refuses competing edits', () {
    final base = note('A', 'B', 1);
    expect(
      mergeDavNote(base, note('А', 'B', 2), note('A', 'Б', 3)),
      note('А', 'Б', 3),
    );
    expect(mergeDavNote(base, note('X', 'B', 2), note('Y', 'B', 3)), isNull);
  });

  test('honors seconds and date retry headers', () {
    final now = DateTime.utc(2026, 12, 16);
    expect(
      davRetryTime('120', clock: now),
      now.add(const Duration(seconds: 120)),
    );
    expect(
      davRetryTime(
        HttpDate.format(now.add(const Duration(hours: 1))),
        clock: now,
      ),
      now.add(const Duration(hours: 1)),
    );
    expect(davRetryTime(null, clock: now), now.add(const Duration(minutes: 5)));
  });

  late HttpServer server;
  late HttpClient client;
  late Uri endpoint;
  late Map<String, List<int>> files;
  late List<(String, String)> requests;
  late IncrementalWebDav Function() connect;
  late bool race;
  late int? fakeStatus;
  late bool weakTag;
  late bool interruptManifest;
  late bool dropManifestAck;
  const manifest = '/dav/sync-v2.folio';
  const legacy = '/dav/sync.folio';
  String tag(List<int> bytes) => '"${davDigest(bytes)}"';

  setUp(() async {
    files = {};
    requests = [];
    race = false;
    fakeStatus = null;
    weakTag = false;
    interruptManifest = false;
    dropManifestAck = false;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    endpoint = Uri.parse('http://127.0.0.1:${server.port}$manifest');
    client = HttpClient();
    connect = () =>
        IncrementalWebDav(DavTransport(client, 'Basic test', endpoint));
    server.listen((req) async {
      final path = req.uri.path;
      requests.add((req.method, path));
      final old = files[path];
      final resp = req.response;
      if (fakeStatus != null) {
        resp.statusCode = fakeStatus!;
        if (fakeStatus == 429) resp.headers.set('Retry-After', '90');
      } else {
        switch (req.method) {
          case 'GET':
          case 'HEAD':
            resp.statusCode = old == null ? 404 : 200;
            if (old != null) {
              resp.headers.set(
                'ETag',
                weakTag && path == manifest ? 'W/${tag(old)}' : tag(old),
              );
              if (req.method == 'GET') resp.add(old);
            }
          case 'MKCOL':
            resp.statusCode = 201;
          case 'PUT':
            final data = await req.expand((chunk) => chunk).toList();
            final match = req.headers.value('If-Match');
            final create = req.headers.value('If-None-Match') == '*';
            if (interruptManifest && path == manifest) {
              resp.statusCode = 503;
            } else if (race && path == manifest ||
                create && old != null ||
                match != null && (old == null || tag(old) != match)) {
              resp.statusCode = 412;
            } else if (create || match != null) {
              files[path] = data;
              if (dropManifestAck && path == manifest) {
                dropManifestAck = false;
                final socket = await resp.detachSocket(writeHeaders: false);
                socket.destroy();
                return;
              }
              resp.headers.set(
                'ETag',
                weakTag && path == manifest ? 'W/${tag(data)}' : tag(data),
              );
              resp.statusCode = old == null ? 201 : 204;
            } else {
              resp.statusCode = 400;
            }
        }
      }
      await resp.close();
    });
  });
  tearDown(() async {
    client.close(force: true);
    await server.close(force: true);
  });

  Future<IncrementalResult> sync(
    DavRecord? n, [
    Map<String, String> base = const {},
    Set<String> protected = const {},
  ]) => connect().sync(
    local: {if (n != null) 'n:demo': n},
    protected: protected,
    baseline: base,
    readAttachment: (_) async => [1, 2, 3],
  );

  test('migrates without legacy writes; no-op requests one manifest', () async {
    final initial = note('A', 'B', 1);
    files[legacy] = utf8.encode(
      jsonEncode({
        'format': 'folio',
        'version': 1,
        'notes': [initial],
        'folders': [],
      }),
    );
    final first = await sync(null);
    expect(first.notes.single, initial);
    expect(requests, isNot(contains(('PUT', legacy))));
    requests.clear();
    await sync(initial, first.baseline);
    expect(requests, [('GET', manifest)]);
  });

  test('applied manifest with lost acknowledgement is read, not replayed', () async {
    final initial = await sync(note('A', 'B', 1));
    final changed = note('A / saved locally', 'B', 2);
    requests.clear();
    dropManifestAck = true;
    await expectLater(sync(changed, initial.baseline), throwsA(anyOf(isA<HttpException>(), isA<SocketException>())));
    expect(requests.where((e) => e == ('PUT', manifest)), hasLength(1));

    // Reopen with the old durable baseline and a genuinely fresh connection.
    client.close(force: true);
    client = HttpClient();
    requests.clear();
    final recovered = await sync(changed, initial.baseline);
    expect(requests, [('GET', manifest)]);
    expect(recovered.notes, isEmpty);
    expect(recovered.baseline, {'n:demo': davRecordDigest(changed)});
    final elsewhere = await sync(null);
    expect(elsewhere.notes, [changed]);
  });

  test('does not reupload an unchanged binary on a text edit', () async {
    final first = await sync(note('A', 'B', 1, file: true));
    final hash = davDigest([1, 2, 3]);
    final path = '/dav/mangonotes-v2-objects/$hash';
    expect(files[path], [1, 2, 3]);
    requests.clear();
    await sync(note('X', 'B', 2, file: true), first.baseline);
    expect(requests, isNot(contains(('PUT', path))));
    final other = await sync(null);
    expect((other.notes.single['blocks'] as List).last['data'], 'AQID');
  });

  test(
    'two devices merge separate changes and keep competing copies',
    () async {
      final base = await sync(note('A', 'B', 1));
      await sync(note('X', 'B', 2), base.baseline);
      final merged = await sync(note('A', 'Y', 3), base.baseline);
      expect(merged.notes.single, note('X', 'Y', 3));
      await sync(note('LEFT', 'Y', 4), merged.baseline);
      final conflict = await sync(note('RIGHT', 'Y', 5), merged.baseline);
      expect(conflict.notes.single['id'], startsWith('conflict-'));
      final read = await sync(null);
      expect(read.notes, hasLength(2));
    },
  );

  test('stale manifest write cannot overwrite another device', () async {
    final base = await sync(note('A', 'B', 1));
    final before = List<int>.of(files[manifest]!);
    race = true;
    await expectLater(
      sync(note('new', 'B', 2), base.baseline),
      throwsA(isA<DavException>().having((e) => e.status, 'status', 412)),
    );
    expect(files[manifest], before);
  });

  test(
    'missing strong tag fails on the first write and existing no-op',
    () async {
      weakTag = true;
      final rejected = throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('ETag'),
        ),
      );
      await expectLater(sync(note('A', 'B', 1)), rejected);
      // Initial setup may leave the created index, but never reports a usable connection.
      expect(files[manifest], isNotNull);
      requests.clear();
      await expectLater(sync(null), rejected);
      expect(requests, [('GET', manifest)]);
    },
  );

  test(
    'two offline clients recover from an interrupted commit without losing files',
    () async {
      final otherClient = HttpClient();
      addTearDown(() => otherClient.close(force: true));
      Future<IncrementalResult> deviceTwo(
        DavRecord? snapshot,
        Map<String, String> baseline,
      ) => IncrementalWebDav(DavTransport(otherClient, 'Basic test', endpoint))
          .sync(
            local: {if (snapshot != null) 'n:demo': snapshot},
            protected: {},
            baseline: baseline,
            readAttachment: (_) async => [1, 2, 3],
          );

      final initial = note('A', 'B', 1, file: true);
      final first = await sync(initial);
      final second = await deviceTwo(null, {});
      final editedFirst = note('PC', 'B', 2, file: true);
      final editedSecond = note('A', 'Phone', 3, file: true);
      await sync(editedFirst, first.baseline);
      final currentIndex = List<int>.of(files[manifest]!);
      interruptManifest = true;
      await expectLater(
        deviceTwo(editedSecond, second.baseline),
        throwsA(isA<DavException>().having((e) => e.status, 'status', 503)),
      );
      expect(files[manifest], currentIndex);
      interruptManifest = false;
    dropManifestAck = false;
      final recovered = await deviceTwo(editedSecond, second.baseline);
      final merged = recovered.notes.single;
      final blocks = merged['blocks'] as List;
      expect(blocks[0]['text'], 'PC');
      expect(blocks[1]['text'], 'Phone');
      expect(base64Decode(blocks[2]['data'] as String), [1, 2, 3]);
      final fromStart = await sync(null);
      expect(fromStart.notes.single, merged);
      expect(files['/dav/mangonotes-v2-objects/${davDigest([1, 2, 3])}'], [
        1,
        2,
        3,
      ]);
    },
  );

  test('401 stops the transaction, 429 provides next retry time', () async {
    fakeStatus = 401;
    await expectLater(
      sync(note('A', 'B', 1)),
      throwsA(isA<DavException>().having((e) => e.status, 'status', 401)),
    );
    expect(requests, [('GET', manifest)]);
    fakeStatus = 429;
    await expectLater(
      sync(note('A', 'B', 1)),
      throwsA(
        isA<DavException>().having(
          (e) => e.retryAfter,
          'retryAfter',
          isNotNull,
        ),
      ),
    );
  });

  test(
    'does not replace a protected local note with a remote revision',
    () async {
      await sync(note('A', 'B', 1));
      requests.clear();
      final result = await sync(null, {}, {'n:demo'});
      expect(result.notes, isEmpty);
      expect(requests, [('GET', manifest)]);
    },
  );
}
