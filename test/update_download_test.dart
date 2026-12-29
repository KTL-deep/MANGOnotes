import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/release_update_checker.dart';
import 'package:folio/data/update_download.dart';

const installed = StableReleaseVersion(1, 12, 7);
const expected = StableReleaseVersion(1, 12, 8);
const target = UpdateDownloadTarget.androidArm64;
const repository = 'KTL-deep/MANGOnotes';
Uri assetUri(String name) =>
    Uri.https('github.com', '/$repository/releases/download/v1.12.8/$name');
String hash(List<int> bytes) => sha256.convert(bytes).toString();

class FakeTransport implements UpdateDownloadTransport {
  FakeTransport(this.fixture);
  final Fixture fixture;
  @override
  Future<UpdateDownloadResponse> get(Uri uri) async {
    fixture.requests.add(uri);
    if (fixture.overrides.containsKey(uri)) return fixture.overrides[uri]!();
    final bytes =
        (uri == officialReleaseEndpoint ||
            uri ==
                Uri.https(
                  'api.github.com',
                  '/repos/KTL-deep/MANGOnotes/releases/tags/v1.12.8',
                ))
        ? utf8.encode(fixture.metadata())
        : fixture.payloads[uri];
    if (bytes == null) return const UpdateDownloadResponse(404, Stream.empty());
    return UpdateDownloadResponse(
      200,
      Stream.fromIterable([bytes]),
      contentLength: bytes.length,
    );
  }

  @override
  void close() {
    fixture.closes++;
  }
}

class Fixture {
  Fixture() {
    vector = jsonDecode(
      File('test/fixtures/update_manifest_test_vector.json').readAsStringSync(),
    );
    manifestBytes = base64Decode(vector['manifestBase64'] as String);
    signedManifest = jsonDecode(utf8.decode(manifestBytes));
    setManifest(manifestBytes);
    payloads[assetUri(updateSignatureName)] = utf8.encode(
      '${vector['signatureBase64']}\n',
    );
    payloads[assetUri(UpdateDownloadTarget.windowsSetup.assetName)] = utf8
        .encode('fake-setup');
    payloads[assetUri(UpdateDownloadTarget.windowsPortable.assetName)] = utf8
        .encode('fake-portable');
    payloads[assetUri(target.assetName)] = utf8.encode('fake-android');
    payloads[assetUri(setupInventoryName)] = base64Decode(
      vector['setupInventoryBase64'] as String,
    );
    payloads[assetUri(updateChecksumsName)] = utf8.encode(
      UpdateDownloadTarget.values
              .map(
                (t) =>
                    '${hash(payloads[assetUri(t.assetName)]!)}  ${t.assetName}',
              )
              .join('\n') +
          '\n',
    );
  }
  late final Map<String, dynamic> vector;
  late final Uint8List manifestBytes;
  late final Map<String, dynamic> signedManifest;
  final payloads = <Uri, List<int>>{};
  final overrides = <Uri, UpdateDownloadResponse Function()>{};
  final requests = <Uri>[];
  int closes = 0, verifications = 0;
  void Function(Map<String, dynamic>)? alterMetadata;
  final tag = 'v1.12.8';
  void setManifest(List<int> bytes) {
    payloads[assetUri(updateManifestName)] = bytes;
  }

  String metadata() {
    final map = <String, dynamic>{
      'id': 42,
      'tag_name': tag,
      'draft': false,
      'prerelease': false,
      'html_url': 'https://github.com/$repository/releases/tag/$tag',
      'assets': [
        for (final e in payloads.entries.indexed)
          <String, dynamic>{
            'id': e.$1 + 10,
            'name': e.$2.key.pathSegments.last,
            'state': 'uploaded',
            'size': e.$2.value.length,
            'digest': 'sha256:${hash(e.$2.value)}',
            'browser_download_url': e.$2.key.toString(),
          },
      ],
    };
    alterMetadata?.call(map);
    return jsonEncode(map);
  }

  bool get binaryRequested => requests.any(
    (u) => UpdateDownloadTarget.values.any((t) => u == assetUri(t.assetName)),
  );
  Future<bool> verify(String m, String s, String k) async {
    verifications++;
    return m == vector['manifestBase64'] &&
        s == vector['signatureBase64'] &&
        k == signedManifest['keyId'];
  }

  UpdateDownloadService service({UpdateManifestVerifier? verifier}) =>
      UpdateDownloadService(
        verifyManifest: verifier ?? verify,
        transportFactory: () => FakeTransport(this),
        requestTimeout: const Duration(seconds: 2),
        totalTimeout: const Duration(seconds: 5),
      );
}

Future<Directory> cache() async {
  final dir = await Directory.systemTemp.createTemp('mango-update-test-');
  addTearDown(() => dir.delete(recursive: true));
  return dir;
}

Matcher failure(UpdateDownloadFailureReason reason) => throwsA(
  isA<UpdateDownloadFailure>().having((e) => e.reason, 'reason', reason),
);
Future<VerifiedUpdate> prepare(
  Fixture f,
  Directory dir, {
  UpdateDownloadTarget mode = target,
  UpdateDownloadService? service,
  bool Function()? cancelled,
  void Function(int, int)? progress,
}) => (service ?? f.service()).prepare(
  installed,
  target: mode,
  cacheDirectory: dir,
  expectedVersion: expected,
  cancelled: cancelled ?? () => false,
  onProgress: progress,
);

void main() {
  test(
    'Even trusted signed Setup metadata refuses unsafe or incomplete version paths',
    () async {
      final dir = await cache();
      for (final path in [
        'foreign.exe',
        'versions/v1.12.7/app.exe',
        'versions/v1.12.8/../x',
        'versions/v1.12.8/portable-data/note',
        'versions/v1.12.8/COM1.txt',
        'versions/v1.12.8/unins000.exe',
        'versions/v1.12.8/a:ads',
        'versions/v1.12.8/trailing.',
      ]) {
        final f = Fixture();
        final inventory =
            jsonDecode(
                  utf8.decode(
                    base64Decode(f.vector['setupInventoryBase64'] as String),
                  ),
                )
                as Map<String, dynamic>;
        (inventory['files'] as List).add({
          'path': path,
          'size': 1,
          'sha256': 'a' * 64,
        });
        final bytes = utf8.encode(jsonEncode(inventory));
        f.payloads[assetUri(setupInventoryName)] = bytes;
        final manifest =
            jsonDecode(utf8.decode(f.manifestBytes)) as Map<String, dynamic>;
        (manifest['assets'] as List).firstWhere(
          (a) => a['platform'] == 'windows-setup',
        )['packageManifestSha256'] = hash(
          bytes,
        );
        f.setManifest(utf8.encode(jsonEncode(manifest)));
        await expectLater(
          f
              .service(verifier: (_, _, _) async => true)
              .prepareSetupRecovery(
                expected,
                cacheDirectory: dir,
                cancelled: () => false,
              ),
          failure(UpdateDownloadFailureReason.invalidMetadata),
        );
        expect(f.binaryRequested, false);
      }
    },
  );
  test(
    'Setup recovery is exact equality on fixed version endpoint and independently revalidates inventory',
    () async {
      final f = Fixture();
      final dir = await cache();
      final svc = f.service();
      final result = await svc.prepareSetupRecovery(
        expected,
        cacheDirectory: dir,
        cancelled: () => false,
      );
      expect(result.isSetupRecovery, true);
      expect(result.asset.target, UpdateDownloadTarget.windowsSetup);
      expect(
        result.nativeArguments['setupInventoryBase64'],
        f.vector['setupInventoryBase64'],
      );
      expect(
        f.requests.first,
        Uri.https(
          'api.github.com',
          '/repos/KTL-deep/MANGOnotes/releases/tags/v1.12.8',
        ),
      );
      expect(f.requests, isNot(contains(officialReleaseEndpoint)));
      await svc.revalidate(result, installed: expected, cancelled: () => false);
      await expectLater(
        svc.revalidate(result, installed: installed, cancelled: () => false),
        throwsA(isA<UpdateDownloadFailure>()),
      );
      await svc.discard(result);
    },
  );
  test(
    'Recovery rejects forged inventory, wrong tag and cancelled transfer before Setup execution',
    () async {
      final dir = await cache();
      final f = Fixture();
      f.payloads[assetUri(setupInventoryName)] = utf8.encode('{}');
      await expectLater(
        f.service().prepareSetupRecovery(
          expected,
          cacheDirectory: dir,
          cancelled: () => false,
        ),
        failure(UpdateDownloadFailureReason.integrity),
      );
      expect(f.binaryRequested, false);
      final wrong = Fixture()
        ..alterMetadata = (m) {
          m['tag_name'] = 'v1.12.9';
          m['html_url'] =
              'https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.12.9';
        };
      await expectLater(
        wrong.service().prepareSetupRecovery(
          expected,
          cacheDirectory: dir,
          cancelled: () => false,
        ),
        failure(UpdateDownloadFailureReason.versionMismatch),
      );
      expect(wrong.binaryRequested, false);
      final cancelled = Fixture();
      await expectLater(
        cancelled.service().prepareSetupRecovery(
          expected,
          cacheDirectory: dir,
          cancelled: () => true,
        ),
        failure(UpdateDownloadFailureReason.cancelled),
      );
      expect(cancelled.requests, isEmpty);
    },
  );
  test(
    'Synthetic pinned RSA vector uses DER SPKI key id, 384-byte signature and three artifacts',
    () {
      final f = Fixture();
      final pub = base64Decode(f.vector['publicSpki'] as String);
      expect(
        f.signedManifest['keyId'],
        'rsa3072-${hash(pub).substring(0, 16)}',
      );
      expect(
        base64Decode(f.vector['signatureBase64'] as String),
        hasLength(384),
      );
      expect(f.signedManifest['assets'], hasLength(3));
    },
  );

  for (final mode in UpdateDownloadTarget.values) {
    test(
      'Verified ${mode.wireName} downloads exact signed asset and private ready path; revalidate before install',
      () async {
        final f = Fixture();
        final dir = await cache();
        final service = f.service();
        final progress = <int>[];
        final result = await prepare(
          f,
          dir,
          mode: mode,
          service: service,
          progress: (r, total) {
            expect(total, f.payloads[assetUri(mode.assetName)]!.length);
            progress.add(r);
          },
        );
        expect(result.version.toString(), '1.12.8');
        expect(result.asset.target, mode);
        expect(result.asset.name, mode.assetName);
        expect(result.androidVersionCode, 56);
        expect(result.databaseSchema, 2);
        expect(
          result.nativeArguments['manifestBase64'],
          f.vector['manifestBase64'],
        );
        expect(
          result.nativeArguments['signatureBase64'],
          f.vector['signatureBase64'],
        );
        expect(result.nativeArguments['stagedPath'], result.path);
        expect(progress, [0, result.asset.size]);
        final file = File(result.path);
        expect(
          file.parent.parent.path,
          '${dir.path}${Platform.pathSeparator}ready',
        );
        expect(
          file.parent.uri.pathSegments.where((s) => s.isNotEmpty).last,
          startsWith('payload-stage-'),
        );
        expect(await file.readAsBytes(), f.payloads[assetUri(mode.assetName)]);
        expect(f.verifications, 1);
        await service.revalidate(
          result,
          installed: installed,
          cancelled: () => false,
        );
        expect(f.verifications, 2);
        await service.discard(result);
        expect(await file.exists(), false);
      },
    );
  }

  test(
    'Unknown/unprovisioned signature never downloads or creates staging',
    () async {
      final f = Fixture();
      final dir = await cache();
      await expectLater(
        prepare(f, dir, service: f.service(verifier: (_, _, _) async => false)),
        failure(UpdateDownloadFailureReason.untrusted),
      );
      expect(f.binaryRequested, false);
      expect(await dir.list().toList(), isEmpty);
    },
  );
  test(
    'Compromised GitHub can rehash a modified manifest but cannot pass pinned signature',
    () async {
      final f = Fixture();
      final dir = await cache();
      f.setManifest(
        utf8.encode(jsonEncode({...f.signedManifest, 'databaseSchema': 3})),
      );
      await expectLater(
        prepare(f, dir),
        failure(UpdateDownloadFailureReason.untrusted),
      );
      expect(f.binaryRequested, false);
    },
  );
  test(
    'Duplicate signed JSON key, escaped duplicate, wrong schema and extra property fail closed',
    () async {
      final dir = await cache();
      for (final text in [
        '{"repo":"evil",${utf8.decode(Fixture().manifestBytes).substring(1)}',
        '{"r\\u0065po":"evil",${utf8.decode(Fixture().manifestBytes).substring(1)}',
        jsonEncode({...Fixture().signedManifest, 'schemaVersion': 2}),
        jsonEncode({...Fixture().signedManifest, 'exec': 'powershell'}),
      ]) {
        final f = Fixture()..setManifest(utf8.encode(text));
        await expectLater(
          prepare(
            f,
            dir,
            service: f.service(verifier: (_, _, _) async => true),
          ),
          failure(UpdateDownloadFailureReason.invalidMetadata),
        );
        expect(f.binaryRequested, false);
      }
    },
  );
  test(
    'GitHub API wrong/duplicate asset identity, digest, URL or draft rejected',
    () async {
      final dir = await cache();
      for (final mutate in <void Function(Map<String, dynamic>)>[
        (m) => m['draft'] = true,
        (m) => m['prerelease'] = true,
        (m) => m['tag_name'] = 'v1.12.8-rc.1',
        (m) => (m['assets'] as List).add((m['assets'] as List).first),
        (m) => (m['assets'] as List).first['browser_download_url'] =
            'https://evil.example/asset',
        (m) => (m['assets'] as List).first['digest'] = null,
        (m) => (m['assets'] as List).first['size'] = 999999999,
        (m) => (m['assets'] as List).first['state'] = 'new',
      ]) {
        final f = Fixture()..alterMetadata = mutate;
        await expectLater(
          prepare(f, dir),
          failure(UpdateDownloadFailureReason.invalidMetadata),
        );
        expect(f.binaryRequested, false);
      }
    },
  );
  test('No equal or lower version, or release changed after notice', () async {
    final f = Fixture();
    final dir = await cache();
    await expectLater(
      f.service().prepare(
        expected,
        target: target,
        cacheDirectory: dir,
        cancelled: () => false,
      ),
      failure(UpdateDownloadFailureReason.versionMismatch),
    );
    await expectLater(
      f.service().prepare(
        installed,
        target: target,
        cacheDirectory: dir,
        expectedVersion: const StableReleaseVersion(1, 12, 9),
        cancelled: () => false,
      ),
      failure(UpdateDownloadFailureReason.versionMismatch),
    );
    expect(f.binaryRequested, false);
  });
  test(
    'Authentically signed asset mismatch and checksum conflict rejected before binary',
    () async {
      final dir = await cache();
      final changed = Fixture();
      changed.payloads[assetUri(target.assetName)] = utf8.encode(
        'malicious-android',
      );
      await expectLater(
        prepare(changed, dir),
        failure(UpdateDownloadFailureReason.integrity),
      );
      expect(changed.binaryRequested, false);
      final sums = Fixture();
      sums.payloads[assetUri(updateChecksumsName)] = utf8.encode(
        '0' * 64 + '  ${target.assetName}\n',
      );
      await expectLater(
        prepare(sums, dir),
        failure(UpdateDownloadFailureReason.integrity),
      );
      expect(sums.binaryRequested, false);
    },
  );
  test(
    'Reject metadata redirects and arbitrary CDN redirects incl HTTP/userinfo/loop/encoded path',
    () async {
      final dir = await cache();
      final metadata = Fixture();
      metadata.overrides[officialReleaseEndpoint] = () =>
          const UpdateDownloadResponse(
            302,
            Stream.empty(),
            location: 'https://github.com/other',
          );
      await expectLater(
        prepare(metadata, dir),
        failure(UpdateDownloadFailureReason.unsafeRedirect),
      );
      for (final location in [
        'http://release-assets.githubusercontent.com/obj',
        'https://evil.example/obj',
        'https://u@release-assets.githubusercontent.com/obj',
        'https://release-assets.githubusercontent.com:444/obj',
        'https://release-assets.githubusercontent.com/%2Foutside',
        'https://release-assets.githubusercontent.com/obj#fragment',
      ]) {
        final f = Fixture();
        f.overrides[assetUri(target.assetName)] = () => UpdateDownloadResponse(
          302,
          const Stream.empty(),
          location: location,
        );
        await expectLater(
          prepare(f, dir),
          failure(UpdateDownloadFailureReason.unsafeRedirect),
        );
        expect(f.requests.any((u) => u.toString() == location), false);
      }
      final loop = Fixture();
      final url = Uri.parse(
        'https://release-assets.githubusercontent.com/loop',
      );
      loop.overrides[assetUri(target.assetName)] = () => UpdateDownloadResponse(
        302,
        const Stream.empty(),
        location: url.toString(),
      );
      loop.overrides[url] = () => UpdateDownloadResponse(
        302,
        const Stream.empty(),
        location: url.toString(),
      );
      await expectLater(
        prepare(loop, dir),
        failure(UpdateDownloadFailureReason.unsafeRedirect),
      );
    },
  );
  test('Only explicit official CDN redirect accepted', () async {
    final f = Fixture();
    final dir = await cache();
    final url = Uri.parse(
      'https://release-assets.githubusercontent.com/verified?token=synthetic',
    );
    f.overrides[assetUri(target.assetName)] = () => UpdateDownloadResponse(
      302,
      const Stream.empty(),
      location: url.toString(),
    );
    final bytes = f.payloads[assetUri(target.assetName)]!;
    f.overrides[url] = () => UpdateDownloadResponse(
      200,
      Stream.fromIterable([bytes]),
      contentLength: bytes.length,
    );
    expect(await prepare(f, dir), isA<VerifiedUpdate>());
    expect(f.requests, contains(url));
  });
  test(
    'Truncated, oversized or wrong bytes leave no partial artifact',
    () async {
      final dir = await cache();
      for (final bytes in [
        [0],
        [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        List.filled(12, 65),
      ]) {
        final f = Fixture();
        f.overrides[assetUri(target.assetName)] = () =>
            UpdateDownloadResponse(200, Stream.fromIterable([bytes]));
        await expectLater(
          prepare(f, dir),
          failure(UpdateDownloadFailureReason.integrity),
        );
        final ready = Directory('${dir.path}${Platform.pathSeparator}ready');
        expect(await ready.list(recursive: true).toList(), isEmpty);
      }
    },
  );
  test(
    'Cancellation mid-stream leaves no partial artifact; simultaneous start rejects busy',
    () async {
      final f = Fixture();
      final dir = await cache();
      final svc = f.service();
      var cancelled = false;
      final first = prepare(
        f,
        dir,
        service: svc,
        cancelled: () => cancelled,
        progress: (received, total) {
          if (received > 0) cancelled = true;
        },
      );
      final firstCheck = expectLater(
        first,
        failure(UpdateDownloadFailureReason.cancelled),
      );
      await expectLater(
        prepare(f, dir, service: svc),
        failure(UpdateDownloadFailureReason.busy),
      );
      await firstCheck;
      expect(
        await Directory(
          '${dir.path}${Platform.pathSeparator}ready',
        ).list(recursive: true).toList(),
        isEmpty,
      );
    },
  );
  test(
    'Ready artifact is not consent: server asset ID changed or on-disk bytes tampered',
    () async {
      final f = Fixture();
      final dir = await cache();
      final svc = f.service();
      final result = await prepare(f, dir, service: svc);
      f.alterMetadata = (m) {
        final list = m['assets'] as List;
        list.firstWhere((a) => a['name'] == target.assetName)['id'] = 999;
      };
      await expectLater(
        svc.revalidate(result, installed: installed, cancelled: () => false),
        failure(UpdateDownloadFailureReason.integrity),
      );
      f.alterMetadata = null;
      await File(result.path).writeAsBytes(List.filled(result.asset.size, 0));
      await expectLater(
        svc.revalidate(result, installed: installed, cancelled: () => false),
        failure(UpdateDownloadFailureReason.integrity),
      );
      await svc.discard(result);
      expect(
        await File(result.path).exists(),
        true,
        reason: 'Do not remove an unknown tampered file',
      );
    },
  );
  test(
    'Cache symlink / file collision refused without changing unrelated bytes',
    () async {
      final f = Fixture();
      final dir = await cache();
      final collision = File('${dir.path}${Platform.pathSeparator}ready');
      await collision.writeAsString('user data');
      await expectLater(
        prepare(f, dir),
        failure(UpdateDownloadFailureReason.storage),
      );
      expect(await collision.readAsString(), 'user data');
      expect(f.binaryRequested, false);
    },
  );
}
