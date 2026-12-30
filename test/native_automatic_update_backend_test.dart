import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/automatic_update_controller.dart';
import 'package:folio/data/native_automatic_update_backend.dart';
import 'package:folio/data/release_update_checker.dart';
import 'package:folio/data/update_download.dart';
import 'update_download_test.dart' as fixture;

class Host {
  Host(this.path, {required this.windows});
  final String path;
  final bool windows;
  bool supported = true, consent = true, foreground = true, allowed = false;
  bool setup = false, stageReady = true, cancelOk = true, handoffReady = true;
  int handoffs = 0;
  final handoffEnded = <bool>[];
  int schema = 2;
  String installResult = 'launched';
  final calls = <String>[];
  final arguments = <String, Map<String, dynamic>>{};
  Future<dynamic> call(String method, Map<String, dynamic> args) async {
    calls.add(method);
    arguments[method] = args;
    return switch (method) {
      'windowsUpdateCapability' => {
        'supported': supported,
        'platform': setup ? 'windows-setup' : 'windows-portable',
      },
      'androidUpdateCapability' => supported,
      'androidUpdatePayloadGeneration' => 42,
      'updateCacheDirectory' => path,
      'stageWindowsUpdate' => {'ready': stageReady},
      'cancelWindowsUpdate' => cancelOk,
      'canInstallAndroidUpdate' => allowed,
      'openAndroidInstallSettings' => true,
      'installAndroidUpdate' => installResult,
      _ => null,
    };
  }

  NativeAutomaticUpdateBackend backend(
    fixture.Fixture f, {
    UpdateDownloadService? service,
    String? Function()? nonce,
  }) => NativeAutomaticUpdateBackend(
    currentVersion: '1.12.7',
    databaseSchema: () => schema,
    readOptIn: () async => consent,
    manualConsentNonce: nonce,
    isForeground: () => foreground,
    beginAndroidHandoff: () async {
      handoffs++;
      return handoffReady;
    },
    endAndroidHandoff: (launched) async {
      handoffEnded.add(launched);
    },
    nativeCall: call,
    service: service ?? f.service(),
    windows: windows,
    android: !windows,
  );
}

OfficialRelease release() => OfficialRelease.parse({
  'tag_name': 'v1.12.8',
  'draft': false,
  'prerelease': false,
})!;
Future<bool> prepare(
  NativeAutomaticUpdateBackend b, {
  bool Function()? cancelled,
}) => b.prepare(
  release(),
  cancelled: cancelled ?? () => false,
  onProgress: (_, _) {},
  onVerifying: () {},
);

// Transport-only fixture for the pair orchestration. The native signature
// callback is mocked here; independent signer/downloader/native tests verify RSA.
UpdateDownloadService setupPairService(fixture.Fixture f) {
  const oldTag = 'v1.12.7';
  final oldUri = (String name) => Uri.https(
    'github.com',
    '/KTL-deep/MANGOnotes/releases/download/$oldTag/$name',
  );
  final oldPayloads = <Uri, List<int>>{
    for (final entry in f.payloads.entries)
      oldUri(entry.key.pathSegments.last): entry.value,
  };
  final inventory =
      jsonDecode(utf8.decode(oldPayloads[oldUri(setupInventoryName)]!))
          as Map<String, dynamic>;
  inventory['tag'] = oldTag;
  for (final record in inventory['files'] as List) {
    record['path'] = (record['path'] as String).replaceAll('v1.12.8', oldTag);
  }
  final inventoryBytes = utf8.encode(jsonEncode(inventory));
  oldPayloads[oldUri(setupInventoryName)] = inventoryBytes;
  final manifest =
      jsonDecode(utf8.decode(f.manifestBytes)) as Map<String, dynamic>;
  manifest['tag'] = oldTag;
  manifest['androidVersionCode'] = 55;
  for (final entry in manifest['assets'] as List) {
    if (entry['platform'] == 'windows-setup')
      entry['packageManifestSha256'] = fixture.hash(inventoryBytes);
  }
  final oldManifest = utf8.encode(jsonEncode(manifest));
  oldPayloads[oldUri(updateManifestName)] = oldManifest;
  oldPayloads[oldUri(updateChecksumsName)] = utf8.encode(
    [
          ...UpdateDownloadTarget.values.map(
            (t) =>
                '${fixture.hash(oldPayloads[oldUri(t.assetName)]!)}  ${t.assetName}',
          ),
          '${fixture.hash(inventoryBytes)}  $setupInventoryName',
        ].join('\n') +
        '\n',
  );
  final oldMetadata = utf8.encode(
    jsonEncode({
      'id': 43,
      'tag_name': oldTag,
      'draft': false,
      'prerelease': false,
      'html_url': 'https://github.com/KTL-deep/MANGOnotes/releases/tag/$oldTag',
      'assets': [
        for (final entry in oldPayloads.entries.indexed)
          {
            'id': entry.$1 + 100,
            'name': entry.$2.key.pathSegments.last,
            'state': 'uploaded',
            'size': entry.$2.value.length,
            'digest': 'sha256:${fixture.hash(entry.$2.value)}',
            'browser_download_url': entry.$2.key.toString(),
          },
      ],
    }),
  );
  UpdateDownloadResponse response(List<int> bytes) => UpdateDownloadResponse(
    200,
    Stream.fromIterable([bytes]),
    contentLength: bytes.length,
  );
  for (final entry in oldPayloads.entries) {
    f.overrides[entry.key] = () => response(entry.value);
  }
  f.overrides[Uri.https(
    'api.github.com',
    '/repos/KTL-deep/MANGOnotes/releases/tags/$oldTag',
  )] = () =>
      response(oldMetadata);
  return f.service(
    verifier: (m, s, k) async =>
        (m == base64Encode(oldManifest) &&
            s == f.vector['signatureBase64'] &&
            k == manifest['keyId']) ||
        await f.verify(m, s, k),
  );
}

void main() {
  test(
    'Setup stages independently bound current recovery and newer candidate; cancel discards both',
    () async {
      final dir = await fixture.cache();
      final f = fixture.Fixture();
      final h = Host(dir.path, windows: true)..setup = true;
      final b = h.backend(f, service: setupPairService(f));
      expect(await b.detectCapability(), AutomaticUpdateKind.windowsSetup);
      expect(await prepare(b), true);
      final args = h.arguments['stageWindowsUpdate']!;
      final recovery = Map<String, dynamic>.from(args['recovery'] as Map);
      expect(args['versionName'], '1.12.8');
      expect(recovery['versionName'], '1.12.7');
      expect(args['platform'], 'windows-setup');
      expect(recovery['platform'], 'windows-setup');
      expect(
        args['setupInventoryBase64'],
        isNot(recovery['setupInventoryBase64']),
      );
      expect(args['stagedPath'], isNot(recovery['stagedPath']));
      expect(await File(args['stagedPath']).exists(), true);
      expect(await File(recovery['stagedPath']).exists(), true);
      await b.cancelPrepared();
      expect(await File(args['stagedPath']).exists(), false);
      expect(await File(recovery['stagedPath']).exists(), false);
    },
  );

  test(
    'Supported Setup fails closed with no independently verified current recovery',
    () async {
      final dir = await fixture.cache();
      final f = fixture.Fixture();
      final h = Host(dir.path, windows: true)..setup = true;
      final b = h.backend(f);
      expect(await b.detectCapability(), AutomaticUpdateKind.windowsSetup);
      expect(await prepare(b), false);
      expect(h.calls, isNot(contains('stageWindowsUpdate')));
      expect(
        f.requests,
        contains(
          Uri.https(
            'api.github.com',
            '/repos/KTL-deep/MANGOnotes/releases/tags/v1.12.7',
          ),
        ),
      );
    },
  );

  test(
    'Android denies installer if data cannot quiesce; ends barrier on native rejection',
    () async {
      final dir = await fixture.cache();
      final f = fixture.Fixture();
      final h = Host(dir.path, windows: false)
        ..allowed = true
        ..handoffReady = false;
      final b = h.backend(f);
      await b.detectCapability();
      expect(await prepare(b), true);
      expect(await b.requestAndroidInstall(), AutomaticInstallResult.rejected);
      expect(h.calls, isNot(contains('installAndroidUpdate')));
      expect(h.handoffs, 1);
      expect(h.handoffEnded, isEmpty);
      h.handoffReady = true;
      h.installResult = 'rejected';
      expect(await b.requestAndroidInstall(), AutomaticInstallResult.rejected);
      expect(h.handoffEnded, [false]);
      h.installResult = 'launched';
      expect(await b.requestAndroidInstall(), AutomaticInstallResult.launched);
      expect(h.handoffEnded, [false, true]);
      await b.cancelPrepared();
    },
  );

  test(
    'unsupported Setup and Android missing pin/ABI never download or enable',
    () async {
      final dir = await fixture.cache();
      final f = fixture.Fixture();
      final setup = Host(dir.path, windows: true)
        ..setup = true
        ..supported = false;
      final a = setup.backend(f);
      expect(await a.detectCapability(), isNull);
      expect(await prepare(a), false);
      final unsupported = Host(dir.path, windows: false)..supported = false;
      final b = unsupported.backend(f);
      expect(await b.detectCapability(), isNull);
      expect(await prepare(b), false);
      expect(f.requests, isEmpty);
    },
  );
  test(
    'Windows Portable stages exact signed bytes, no launch until independent native normal exit',
    () async {
      final dir = await fixture.cache();
      final f = fixture.Fixture();
      final h = Host(dir.path, windows: true);
      final b = h.backend(f, nonce: () => List.filled(64, 'a').join());
      expect(await b.detectCapability(), AutomaticUpdateKind.windowsPortable);
      expect(await prepare(b), true);
      expect(f.verifications, 2);
      final args = h.arguments['stageWindowsUpdate']!;
      expect(args['manualConsentNonce'], List.filled(64, 'a').join());
      expect(args['platform'], 'windows-portable');
      expect(args['packageManifestSha256'], isNotNull);
      expect(await File(args['stagedPath']).exists(), true);
      expect(h.calls.where((v) => v.contains('install')), isEmpty);
      expect(
        await b.requestAndroidInstall(),
        AutomaticInstallResult.unavailable,
      );
      await b.cancelPrepared();
      expect(h.calls.last, 'cancelWindowsUpdate');
      expect(await File(args['stagedPath']).exists(), false);
    },
  );
  test(
    'native stage rejection and opt-out do not leave prepared bytes',
    () async {
      final dir = await fixture.cache();
      final f = fixture.Fixture();
      final h = Host(dir.path, windows: true)..stageReady = false;
      final b = h.backend(f);
      await b.detectCapability();
      expect(await prepare(b), false);
      expect(
        await File(h.arguments['stageWindowsUpdate']!['stagedPath']).exists(),
        false,
      );
      h.consent = false;
      final previous = f.requests.length;
      expect(await prepare(b), false);
      expect(f.requests.length, previous);
    },
  );
  test(
    'Android prepare does not install; permission settings and OS handoff only explicit',
    () async {
      final dir = await fixture.cache();
      final f = fixture.Fixture();
      final h = Host(dir.path, windows: false);
      final b = h.backend(f);
      expect(await b.detectCapability(), AutomaticUpdateKind.androidArm64);
      expect(await prepare(b), true);
      expect(h.calls, isNot(contains('installAndroidUpdate')));
      expect(
        await b.requestAndroidInstall(),
        AutomaticInstallResult.permissionRequired,
      );
      expect(await b.openAndroidInstallSettings(), true);
      expect(h.calls, isNot(contains('installAndroidUpdate')));
      h.allowed = true;
      h.foreground = false;
      expect(
        await b.requestAndroidInstall(),
        AutomaticInstallResult.unavailable,
      );
      h.foreground = true;
      h.consent = false;
      expect(
        await b.requestAndroidInstall(),
        AutomaticInstallResult.unavailable,
      );
      h.consent = true;
      expect(await b.requestAndroidInstall(), AutomaticInstallResult.launched);
      expect(h.arguments['installAndroidUpdate']!['versionName'], '1.12.8');
      expect(h.arguments['installAndroidUpdate']!['versionCode'], 56);
      expect(h.arguments['installAndroidUpdate']!['payloadGeneration'], 42);
      expect(f.verifications, 3);
      await b.cancelPrepared();
      expect(
        await File(h.arguments['installAndroidUpdate']!['stagedPath']).exists(),
        false,
      );
    },
  );
  test(
    'database schema change or revoked opt-in blocks auto staging',
    () async {
      final dir = await fixture.cache();
      final f = fixture.Fixture();
      final h = Host(dir.path, windows: true)..schema = 1;
      final b = h.backend(f);
      await b.detectCapability();
      expect(await prepare(b), false);
      expect(h.calls, isNot(contains('stageWindowsUpdate')));
      expect(
        await Directory(
          '${dir.path}${Platform.pathSeparator}ready',
        ).list().isEmpty,
        true,
      );
    },
  );
}
