import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/webdav_incremental.dart';
import 'package:folio/data/webdav_sharded_migration.dart';
import 'package:folio/models.dart';

void main() {
  final origin = Platform.environment['MANGO_NEXTCLOUD_ORIGIN'];
  test('disposable Nextcloud: .folio roundtrip, strong CAS, and true Range resume', () async {
    final server = Uri.parse(origin!);
    expect(server.scheme, 'http');
    expect(server.host, '127.0.0.1');
    expect(server.hasPort && server.userInfo.isEmpty, true);
    final user = Platform.environment['MANGO_NEXTCLOUD_USER'];
    final pass = Platform.environment['MANGO_NEXTCLOUD_PASSWORD'];
    expect(user, 'mangoci');
    expect(pass, matches(r'^[a-f0-9]{36}$'));
    final uri = server.replace(pathSegments: [
      'remote.php', 'dav', 'files', user!,
      IncrementalWebDav.shardedFolder, IncrementalWebDav.shardedMarker,
    ]);
    final auth = 'Basic ${base64Encode(utf8.encode('$user:$pass'))}';
    final stage = await Directory.systemTemp.createTemp('folio-nextcloud-qa');
    addTearDown(() => stage.delete(recursive: true));
    DavTransport transport() {
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() => client.close(force: true));
      return DavTransport(client, auth, uri, partialDirectory: stage, robustReads: true);
    }

    final blob = List<int>.generate(4096, (i) => i % 251);
    final checksum = davDigest(blob);
    final initial = Note(id: 'note', title: 'fixture', updated: 1, created: 1,
      blocks: [{'id': 'file', 'type': 'file', 'name': 'fixture.bin',
        'data': base64Encode(blob), 'size': blob.length}],
    ).json();
    final seed = ShardedDavSeed.parse(jsonEncode({
      'format': 'folio', 'version': 1,
      'folders': [Folder(id: 'custom', name: 'synthetic', updated: 1).json()],
      'notes': [initial, {'id': 'locked-fixture', 'locked': true, 'cipher': 'test-only'}],
    }));
    expect(seed.counts['protectedSkipped'], 1);
    final dav = transport();
    await seed.uploadAndVerify(dav);
    final before = await dav.request('GET', uri);
    expect(isStrongDavEtag(before.etag), true);
    await expectLater(seed.uploadAndVerify(transport()), throwsStateError);

    final changed = Map<String, dynamic>.from(seed.records['n:note']!)
      ..['title'] = 'updated fixture' ..['updated'] = 2;
    final peer = transport();
    final originalIndex = {
      for (final entry in seed.records.entries)
        entry.key: IncrementalWebDav.recordDigest(entry.value, sharded: true),
    };
    await IncrementalWebDav(peer, sharded: true).sync(
      local: {...seed.records, 'n:note': changed}, protected: {},
      baseline: originalIndex, readAttachment: (_) async => blob,
    );
    final latest = await peer.request('GET', uri);
    expect(latest.etag, isNot(before.etag));
    await expectLater(dav.request('PUT', uri, body: before.bytes, match: before.etag),
      throwsA(isA<DavException>().having((e) => e.status, 'stale and rejected', 412)));
    await expectLater(dav.request('PUT', uri, body: before.bytes, create: true),
      throwsA(isA<DavException>().having((e) => e.status, 'already exists', 412)));
    expect((await dav.request('GET', uri)).bytes, latest.bytes);

    final object = uri.replace(pathSegments: [
      ...uri.pathSegments.take(uri.pathSegments.length - 1), 'files', checksum,
    ]);
    final range = await dav.client.getUrl(object);
    range.headers.set('Authorization', auth);
    range.headers.set('Accept-Encoding', 'identity');
    range.headers.set('Range', 'bytes=1000-');
    final response = await range.close();
    expect(response.statusCode, 206);
    expect(response.headers.value('Content-Range'), 'bytes 1000-4095/4096');
    final suffix = await response.expand((x) => x).toList();
    expect(suffix, blob.sublist(1000));
    final part = File('${stage.path}/$checksum.part');
    await part.writeAsBytes(blob.sublist(0, 1000));
    expect(await transport().readAttachment(object, checksum), blob);
    expect(await part.exists(), false);

    final readback = await IncrementalWebDav(transport(), sharded: true).sync(
      local: {}, protected: {}, baseline: {}, readOnly: true,
      readAttachment: (_) async => throw StateError('Expected read-only.'),
    );
    expect(readback.notes.single['title'], 'updated fixture');
    expect(readback.folders.single['id'], 'custom');
  }, skip: origin == null);
}
