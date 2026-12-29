import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'release_update_checker.dart';

const updateManifestName = 'MANGOnotes-update-manifest-v1.json';
const updateSignatureName = 'MANGOnotes-update-manifest-v1.sig';
const updateChecksumsName = 'SHA256SUMS.txt';
const _repo = 'KTL-deep/MANGOnotes';
const setupInventoryName = 'MANGOnotes-Windows-x64-Setup-inventory.json';
Uri _recoveryEndpoint(StableReleaseVersion v) =>
    Uri.https('api.github.com', '/repos/$_repo/releases/tags/v$v');
bool _metadataEndpoint(Uri u) =>
    u == officialReleaseEndpoint ||
    (u.scheme == 'https' &&
        u.host == 'api.github.com' &&
        u.port == 443 &&
        u.userInfo.isEmpty &&
        !u.hasQuery &&
        !u.hasFragment &&
        RegExp(
          r'^/repos/KTL-deep/MANGOnotes/releases/tags/v[0-9]+\.[0-9]+\.[0-9]+$',
        ).hasMatch(u.path));
const _metadataLimit = 256 * 1024;
const _manifestLimit = 64 * 1024;
const _signatureLimit = 1024;
const _checksumLimit = 16 * 1024;
final _hex = RegExp(r'^[a-f0-9]{64}$');
final _commit = RegExp(r'^[a-f0-9]{40}$');

/// The exact canonical public release artifact for the active install mode.
enum UpdateDownloadTarget {
  windowsSetup(
    'windows-setup',
    'MANGOnotes-Windows-x64-Setup.exe',
    256 * 1024 * 1024,
  ),
  windowsPortable(
    'windows-portable',
    'MANGOnotes-Windows-x64-portable.zip',
    512 * 1024 * 1024,
  ),
  androidArm64(
    'android-arm64',
    'MANGOnotes-Android-arm64-v8a.apk',
    128 * 1024 * 1024,
  );

  const UpdateDownloadTarget(this.wireName, this.assetName, this.maxBytes);
  final String wireName, assetName;
  final int maxBytes;
}

enum UpdateDownloadFailureReason {
  cancelled,
  busy,
  unavailable,
  versionMismatch,
  invalidMetadata,
  untrusted,
  integrity,
  unsafeRedirect,
  storage,
  network,
}

class UpdateDownloadFailure implements Exception {
  const UpdateDownloadFailure(this.reason);
  final UpdateDownloadFailureReason reason;
  @override
  String toString() => 'UpdateDownloadFailure(${reason.name})';
}

Never _fail(UpdateDownloadFailureReason reason) =>
    throw UpdateDownloadFailure(reason);

/// Native verifier owns the pinned publisher public key. Never accept a key
/// from the network, a manifest, or the Dart caller. Absence of provisioned
/// trust is a hard failure, not a fallback to a checksum-only update.
typedef UpdateManifestVerifier =
    Future<bool> Function(
      String manifestBase64,
      String signatureBase64,
      String keyId,
    );

class UpdateAsset {
  const UpdateAsset._(
    this.target,
    this.size,
    this.sha256,
    this.packageManifestSha256,
  );
  final UpdateDownloadTarget target;
  String get name => target.assetName;
  final int size;
  final String sha256;
  final String? packageManifestSha256;
}

class VerifiedUpdate {
  const VerifiedUpdate._({
    required this.path,
    required this.version,
    required this.asset,
    required this.manifestBase64,
    required this.signatureBase64,
    required this.keyId,
    required this.androidVersionCode,
    required this.databaseSchema,
    required this.releaseId,
    required this.assetId,
    required this.cacheDirectory,
    required this.isSetupRecovery,
    required this.setupInventoryBase64,
  });
  final String path;
  final StableReleaseVersion version;
  final UpdateAsset asset;
  final String manifestBase64, signatureBase64, keyId;
  final int androidVersionCode, databaseSchema, releaseId, assetId;
  final Directory cacheDirectory;
  final bool isSetupRecovery;
  final String? setupInventoryBase64;
  Map<String, Object?> get nativeArguments => {
    'stagedPath': path,
    'sha256': asset.sha256,
    'size': asset.size,
    'versionCode': androidVersionCode,
    'versionName': version.toString(),
    'manifestBase64': manifestBase64,
    'signatureBase64': signatureBase64,
    'keyId': keyId,
    'platform': asset.target.wireName,
    'packageManifestSha256': asset.packageManifestSha256,
    'databaseSchema': databaseSchema,
    if (setupInventoryBase64 != null)
      'setupInventoryBase64': setupInventoryBase64,
  };
}

/// Unlike the checker transport this client can follow only a bounded,
/// explicit canonical GitHub asset redirect. It never follows redirects itself.
class UpdateDownloadResponse {
  const UpdateDownloadResponse(
    this.statusCode,
    this.body, {
    this.contentLength = -1,
    this.location,
  });
  final int statusCode, contentLength;
  final Stream<List<int>> body;
  final String? location;
}

abstract interface class UpdateDownloadTransport {
  Future<UpdateDownloadResponse> get(Uri uri);
  void close();
}

class GitHubUpdateDownloadTransport implements UpdateDownloadTransport {
  final _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..autoUncompress = false;
  @override
  Future<UpdateDownloadResponse> get(Uri uri) async {
    final request = await _client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(
      HttpHeaders.userAgentHeader,
      'MANGOnotes-Update-Download',
    );
    request.headers.set(
      HttpHeaders.acceptHeader,
      _metadataEndpoint(uri)
          ? 'application/vnd.github+json'
          : 'application/octet-stream',
    );
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    if (_metadataEndpoint(uri)) {
      request.headers.set('X-GitHub-Api-Version', '2022-11-28');
    }
    final response = await request.close();
    if (response.headers.value(HttpHeaders.contentEncodingHeader)
        case final String encoding when encoding != 'identity') {
      _fail(UpdateDownloadFailureReason.invalidMetadata);
    }
    return UpdateDownloadResponse(
      response.statusCode,
      response,
      contentLength: response.contentLength,
      location: response.headers.value(HttpHeaders.locationHeader),
    );
  }

  @override
  void close() => _client.close(force: true);
}

// Dart jsonDecode silently accepts duplicate object keys. Scan the bounded JSON
// token structure first, decode key escapes, and reject duplicates at any depth.
// This also prevents parser disagreement between Dart and native verifiers.
class _UniqueJson {
  _UniqueJson(this.source);
  final String source;
  int i = 0;
  void ws() {
    while (i < source.length && ' \r\n\t'.contains(source[i])) {
      i++;
    }
  }

  bool take(String char) {
    ws();
    if (i < source.length && source[i] == char) {
      i++;
      return true;
    }
    return false;
  }

  void need(String char) {
    if (!take(char)) throw const FormatException('Invalid JSON');
  }

  String string() {
    ws();
    final start = i;
    if (i >= source.length || source[i++] != '"')
      throw const FormatException('Invalid JSON string');
    while (i < source.length) {
      final c = source[i++];
      if (c == '\\') {
        if (i >= source.length) break;
        i++;
      } else if (c == '"') {
        return jsonDecode(source.substring(start, i)) as String;
      }
    }
    throw const FormatException('Invalid JSON string');
  }

  void value(int depth) {
    if (depth > 32) throw const FormatException('JSON depth');
    ws();
    if (i >= source.length) throw const FormatException('Missing JSON value');
    if (take('{')) {
      final keys = <String>{};
      if (take('}')) return;
      do {
        final key = string();
        if (!keys.add(key)) throw const FormatException('Duplicate JSON key');
        need(':');
        value(depth + 1);
      } while (take(','));
      need('}');
    } else if (take('[')) {
      if (take(']')) return;
      do {
        value(depth + 1);
      } while (take(','));
      need(']');
    } else if (source[i] == '"') {
      string();
    } else {
      final start = i;
      while (i < source.length && !',]} \r\n\t'.contains(source[i])) {
        i++;
      }
      if (i == start) throw const FormatException('Invalid JSON token');
      jsonDecode(source.substring(start, i));
    }
  }

  Map<String, dynamic> parse() {
    value(0);
    ws();
    if (i != source.length) throw const FormatException('Trailing JSON');
    return jsonDecode(source) as Map<String, dynamic>;
  }
}

Map<String, dynamic> _json(List<int> bytes) {
  try {
    if (bytes.length >= 3 &&
        bytes[0] == 0xef &&
        bytes[1] == 0xbb &&
        bytes[2] == 0xbf) {
      _fail(UpdateDownloadFailureReason.invalidMetadata);
    }
    return _UniqueJson(utf8.decode(bytes)).parse();
  } catch (_) {
    _fail(UpdateDownloadFailureReason.invalidMetadata);
  }
}

bool _exact(Map<String, dynamic> map, Set<String> keys) =>
    map.length == keys.length && map.keys.every(keys.contains);

Uri _assetUri(String tag, String name) =>
    Uri.https('github.com', '/$_repo/releases/download/$tag/$name');

class _RemoteAsset {
  const _RemoteAsset(this.id, this.name, this.size, this.sha256, this.uri);
  final int id, size;
  final String name, sha256;
  final Uri uri;
}

class _RemoteRelease {
  const _RemoteRelease(this.id, this.tag, this.version, this.assets);
  final int id;
  final String tag;
  final StableReleaseVersion version;
  final Map<String, _RemoteAsset> assets;
}

class _SignedRelease {
  const _SignedRelease(
    this.remote,
    this.asset,
    this.manifestBase64,
    this.signatureBase64,
    this.keyId,
    this.androidVersionCode,
    this.databaseSchema,
  );
  final _RemoteRelease remote;
  final UpdateAsset asset;
  final String manifestBase64, signatureBase64, keyId;
  final int androidVersionCode, databaseSchema;
}

class _DigestSink implements Sink<Digest> {
  Digest? result;
  @override
  void add(Digest value) {
    result = value;
  }

  @override
  void close() {}
}

/// No install or execute operation exists in this service. A verified artifact
/// remains private until the native coordinator independently verifies and
/// handles platform-specific user consent/installation.
class UpdateDownloadService {
  UpdateDownloadService({
    required this.verifyManifest,
    UpdateDownloadTransport Function()? transportFactory,
    this.requestTimeout = const Duration(seconds: 15),
    this.totalTimeout = const Duration(minutes: 10),
  }) : _transportFactory =
           transportFactory ?? GitHubUpdateDownloadTransport.new;
  final UpdateManifestVerifier verifyManifest;
  final UpdateDownloadTransport Function() _transportFactory;
  final Duration requestTimeout, totalTimeout;
  bool _busy = false;

  Future<T> _run<T>(
    bool Function() cancelled,
    Future<T> Function(UpdateDownloadTransport, void Function()) action,
  ) async {
    if (_busy) _fail(UpdateDownloadFailureReason.busy);
    _busy = true;
    UpdateDownloadTransport? transport;
    Timer? cancellationPoll;
    final clock = Stopwatch()..start();
    void check() {
      if (cancelled()) _fail(UpdateDownloadFailureReason.cancelled);
      if (clock.elapsed > totalTimeout)
        _fail(UpdateDownloadFailureReason.network);
    }

    try {
      check();
      transport = _transportFactory();
      cancellationPoll = Timer.periodic(const Duration(milliseconds: 150), (_) {
        if (cancelled() || clock.elapsed > totalTimeout) {
          transport?.close();
        }
      });
      return await action(transport, check);
    } on UpdateDownloadFailure {
      rethrow;
    } on FileSystemException {
      _fail(UpdateDownloadFailureReason.storage);
    } catch (_) {
      if (cancelled()) _fail(UpdateDownloadFailureReason.cancelled);
      _fail(UpdateDownloadFailureReason.network);
    } finally {
      cancellationPoll?.cancel();
      transport?.close();
      _busy = false;
    }
  }

  Future<UpdateDownloadResponse> _response(
    UpdateDownloadTransport transport,
    Uri uri,
    void Function() check, {
    bool allowAssetRedirect = false,
  }) async {
    final visited = <String>{};
    for (var hop = 0; hop <= 3; hop++) {
      check();
      if (!visited.add(uri.toString()))
        _fail(UpdateDownloadFailureReason.unsafeRedirect);
      final response = await transport.get(uri).timeout(requestTimeout);
      check();
      if (response.statusCode == 200) return response;
      if (!<int>{301, 302, 303, 307, 308}.contains(response.statusCode)) {
        _fail(UpdateDownloadFailureReason.unavailable);
      }
      if (!allowAssetRedirect || response.location == null || hop == 3) {
        _fail(UpdateDownloadFailureReason.unsafeRedirect);
      }
      final next = Uri.tryParse(response.location!);
      const cdnHosts = {
        'release-assets.githubusercontent.com',
        'objects.githubusercontent.com',
      };
      if (next == null ||
          !next.isAbsolute ||
          next.scheme != 'https' ||
          next.userInfo.isNotEmpty ||
          next.hasFragment ||
          next.port != 443 ||
          !cdnHosts.contains(next.host) ||
          next.path.isEmpty ||
          !next.path.startsWith('/') ||
          next.pathSegments.any(
            (s) =>
                s == '.' ||
                s == '..' ||
                s.contains('/') ||
                s.contains('\\') ||
                s.contains(RegExp(r'[\x00-\x1f\x7f]')),
          )) {
        _fail(UpdateDownloadFailureReason.unsafeRedirect);
      }
      // Do not drain an untrusted, unbounded redirect response. Dart HTTP
      // opens another connection if required; transport is closed at end.
      uri = next;
    }
    _fail(UpdateDownloadFailureReason.unsafeRedirect);
  }

  Future<Uint8List> _bounded(
    UpdateDownloadTransport transport,
    Uri uri,
    int limit,
    void Function() check, {
    _RemoteAsset? expected,
  }) async {
    final response = await _response(
      transport,
      uri,
      check,
      allowAssetRedirect: expected != null,
    );
    if (response.contentLength > limit ||
        (expected != null &&
            response.contentLength >= 0 &&
            response.contentLength != expected.size))
      _fail(UpdateDownloadFailureReason.integrity);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.body.timeout(requestTimeout)) {
      check();
      if (bytes.length + chunk.length > limit ||
          (expected != null && bytes.length + chunk.length > expected.size)) {
        _fail(UpdateDownloadFailureReason.integrity);
      }
      bytes.add(chunk);
    }
    check();
    final result = bytes.takeBytes();
    if (expected != null &&
        (result.length != expected.size ||
            sha256.convert(result).toString() != expected.sha256)) {
      _fail(UpdateDownloadFailureReason.integrity);
    }
    return result;
  }

  Future<_RemoteRelease> _getRelease(
    UpdateDownloadTransport transport,
    StableReleaseVersion installed,
    StableReleaseVersion? expectedVersion,
    void Function() check, {
    bool recovery = false,
  }) async {
    final json = _json(
      await _bounded(
        transport,
        recovery ? _recoveryEndpoint(installed) : officialReleaseEndpoint,
        _metadataLimit,
        check,
      ),
    );
    final release = OfficialRelease.parse(json);
    final id = json['id'];
    final tag = json['tag_name'];
    if (release == null ||
        id is! int ||
        id <= 0 ||
        tag != 'v${release.version}') {
      _fail(UpdateDownloadFailureReason.invalidMetadata);
    }
    if ((recovery
            ? release.version.compareTo(installed) != 0
            : release.version.compareTo(installed) <= 0) ||
        (expectedVersion != null &&
            release.version.compareTo(expectedVersion) != 0)) {
      _fail(UpdateDownloadFailureReason.versionMismatch);
    }
    final entries = json['assets'];
    if (entries is! List || entries.length > 100)
      _fail(UpdateDownloadFailureReason.invalidMetadata);
    final wanted = <String, int>{
      for (final t in UpdateDownloadTarget.values) t.assetName: t.maxBytes,
      updateManifestName: _manifestLimit,
      updateSignatureName: _signatureLimit,
      updateChecksumsName: _checksumLimit,
      setupInventoryName: 1024 * 1024,
    };
    final assets = <String, _RemoteAsset>{};
    final seenNames = <String>{};
    final seenIds = <int>{};
    for (final entry in entries) {
      if (entry is! Map<String, dynamic> ||
          entry['name'] is! String ||
          entry['id'] is! int ||
          (entry['id'] as int) <= 0)
        _fail(UpdateDownloadFailureReason.invalidMetadata);
      final name = entry['name'] as String;
      final assetId = entry['id'] as int;
      if (!seenNames.add(name.toLowerCase()) || !seenIds.add(assetId))
        _fail(UpdateDownloadFailureReason.invalidMetadata);
      if (!wanted.containsKey(name)) continue;
      final size = entry['size'];
      final digest = entry['digest'];
      final uri = _assetUri(tag as String, name);
      if (entry['browser_download_url'] != uri.toString() ||
          entry['state'] != 'uploaded' ||
          size is! int ||
          size <= 0 ||
          size > wanted[name]! ||
          digest is! String ||
          !digest.startsWith('sha256:') ||
          !_hex.hasMatch(digest.substring(7))) {
        _fail(UpdateDownloadFailureReason.invalidMetadata);
      }
      assets[name] = _RemoteAsset(
        assetId,
        name,
        size,
        digest.substring(7),
        uri,
      );
    }
    if (wanted.keys.any((name) => !assets.containsKey(name)))
      _fail(UpdateDownloadFailureReason.invalidMetadata);
    return _RemoteRelease(id, tag as String, release.version, assets);
  }

  Future<_SignedRelease> _signed(
    UpdateDownloadTransport transport,
    StableReleaseVersion installed,
    StableReleaseVersion? expectedVersion,
    UpdateDownloadTarget target,
    void Function() check, {
    bool recovery = false,
  }) async {
    if (recovery && target != UpdateDownloadTarget.windowsSetup)
      _fail(UpdateDownloadFailureReason.invalidMetadata);
    final remote = await _getRelease(
      transport,
      installed,
      expectedVersion,
      check,
      recovery: recovery,
    );
    Future<Uint8List> descriptor(String name, int cap) {
      final asset = remote.assets[name]!;
      return _bounded(transport, asset.uri, cap, check, expected: asset);
    }

    final bytes = await descriptor(updateManifestName, _manifestLimit);
    final rawSignature = await descriptor(updateSignatureName, _signatureLimit);
    final json = _json(bytes);
    final key = json['keyId'];
    if (key is! String || !RegExp(r'^rsa3072-[a-f0-9]{16}$').hasMatch(key)) {
      _fail(UpdateDownloadFailureReason.untrusted);
    }
    final signature = String.fromCharCodes(rawSignature).trim();
    try {
      final sig = base64Decode(signature);
      if (sig.length != 384 || base64Encode(sig) != signature)
        _fail(UpdateDownloadFailureReason.untrusted);
    } catch (_) {
      _fail(UpdateDownloadFailureReason.untrusted);
    }
    final manifestB64 = base64Encode(bytes);
    bool trusted = false;
    try {
      trusted = await verifyManifest(
        manifestB64,
        signature,
        key,
      ).timeout(requestTimeout);
    } catch (_) {
      /* no native trust / verification failure */
    }
    check();
    if (!trusted) _fail(UpdateDownloadFailureReason.untrusted);
    const fields = {
      'schemaVersion',
      'repo',
      'tag',
      'commitSha',
      'keyId',
      'minUpdaterVersion',
      'androidVersionCode',
      'databaseSchema',
      'assets',
    };
    final minVersion = json['minUpdaterVersion'] is String
        ? StableReleaseVersion.parse(json['minUpdaterVersion'] as String)
        : null;
    final versionCode = json['androidVersionCode'];
    final schema = json['databaseSchema'];
    final entries = json['assets'];
    if (!_exact(json, fields) ||
        json['schemaVersion'] != 1 ||
        json['schemaVersion'] is! int ||
        json['repo'] != _repo ||
        json['tag'] != remote.tag ||
        json['commitSha'] is! String ||
        !_commit.hasMatch(json['commitSha'] as String) ||
        minVersion == null ||
        minVersion.compareTo(installed) > 0 ||
        json['minUpdaterVersion'] != minVersion.toString() ||
        versionCode is! int ||
        versionCode < 1 ||
        versionCode > 2147483647 ||
        schema is! int ||
        schema < 1 ||
        schema > 1000000 ||
        entries is! List ||
        entries.length != UpdateDownloadTarget.values.length)
      _fail(UpdateDownloadFailureReason.invalidMetadata);
    final assets = <UpdateDownloadTarget, UpdateAsset>{};
    for (final entry in entries) {
      if (entry is! Map<String, dynamic>)
        _fail(UpdateDownloadFailureReason.invalidMetadata);
      final mode = UpdateDownloadTarget.values
          .where((t) => t.wireName == entry['platform'])
          .firstOrNull;
      if (mode == null ||
          assets.containsKey(mode) ||
          entry['name'] != mode.assetName ||
          !_exact(entry, {
            'name',
            'platform',
            'size',
            'sha256',
            if (mode != UpdateDownloadTarget.androidArm64)
              'packageManifestSha256',
          })) {
        _fail(UpdateDownloadFailureReason.invalidMetadata);
      }
      final apiAsset = remote.assets[mode.assetName]!;
      final inventory = entry['packageManifestSha256'];
      if (entry['size'] is! int ||
          entry['size'] != apiAsset.size ||
          entry['sha256'] is! String ||
          entry['sha256'] != apiAsset.sha256 ||
          (mode != UpdateDownloadTarget.androidArm64 &&
              (inventory is! String || !_hex.hasMatch(inventory))))
        _fail(UpdateDownloadFailureReason.integrity);
      assets[mode] = UpdateAsset._(
        mode,
        apiAsset.size,
        apiAsset.sha256,
        inventory as String?,
      );
    }
    final sums = await descriptor(updateChecksumsName, _checksumLimit);
    final hashByName = <String, String>{};
    final seenLower = <String>{};
    try {
      for (final line in utf8.decode(sums).split(RegExp(r'\r?\n'))) {
        if (line.isEmpty) continue;
        final match = RegExp(
          r'^([a-f0-9]{64}) [ *]([A-Za-z0-9._-]{1,128})$',
        ).firstMatch(line);
        if (match == null || match.end != line.length)
          _fail(UpdateDownloadFailureReason.integrity);
        final name = match.group(2)!;
        if (!seenLower.add(name.toLowerCase()))
          _fail(UpdateDownloadFailureReason.integrity);
        hashByName[name] = match.group(1)!;
      }
    } catch (_) {
      _fail(UpdateDownloadFailureReason.integrity);
    }
    if (assets.values.any((a) => hashByName[a.name] != a.sha256))
      _fail(UpdateDownloadFailureReason.integrity);
    return _SignedRelease(
      remote,
      assets[target]!,
      manifestB64,
      signature,
      key,
      versionCode,
      schema,
    );
  }

  static bool _samePath(String a, String b) {
    if (Platform.isWindows) {
      String norm(String p) => p
          .replaceAll('/', '\\')
          .replaceFirst(RegExp(r'^\\\\\?\\'), '')
          .toLowerCase();
      return norm(a) == norm(b);
    }
    return a == b;
  }

  Future<void> _safeDirectory(Directory directory) async {
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        !_samePath(
          directory.absolute.path,
          await directory.resolveSymbolicLinks(),
        )) {
      _fail(UpdateDownloadFailureReason.storage);
    }
  }

  Future<Directory> _readyDirectory(
    Directory cache, {
    required bool create,
  }) async {
    // Native supplies the dedicated private updater cache root. Never create an
    // arbitrary path recursively; native is responsible for ACL and free space.
    await _safeDirectory(cache);
    final directory = Directory('${cache.path}${Platform.pathSeparator}ready');
    final type = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound && create)
      await directory.create();
    await _safeDirectory(directory);
    return directory;
  }

  Future<void> _safeArtifact(File file, Directory cache, String name) async {
    final ready = await _readyDirectory(cache, create: false);
    final parent = file.parent;
    await _safeDirectory(parent);
    if (!_samePath(parent.parent.absolute.path, ready.absolute.path) ||
        !parent.uri.pathSegments
            .where((x) => x.isNotEmpty)
            .last
            .startsWith('payload-stage-') ||
        !_samePath(
          file.absolute.path,
          '${parent.absolute.path}${Platform.pathSeparator}$name',
        ) ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        !_samePath(file.absolute.path, await file.resolveSymbolicLinks())) {
      _fail(UpdateDownloadFailureReason.storage);
    }
  }

  Future<String?> _setupInventory(
    UpdateDownloadTransport transport,
    _SignedRelease signed,
    void Function() check,
  ) async {
    if (signed.asset.target != UpdateDownloadTarget.windowsSetup) return null;
    final remote = signed.remote.assets[setupInventoryName]!;
    if (remote.sha256 != signed.asset.packageManifestSha256)
      _fail(UpdateDownloadFailureReason.integrity);
    final bytes = await _bounded(
      transport,
      remote.uri,
      1024 * 1024,
      check,
      expected: remote,
    );
    final data = _json(bytes);
    if (!_exact(data, {
          'schemaVersion',
          'repo',
          'tag',
          'keyId',
          'databaseSchema',
          'platform',
          'files',
        }) ||
        data['schemaVersion'] is! int ||
        data['schemaVersion'] != 1 ||
        data['repo'] != _repo ||
        data['tag'] != signed.remote.tag ||
        data['keyId'] != signed.keyId ||
        data['databaseSchema'] is! int ||
        data['databaseSchema'] != signed.databaseSchema ||
        data['platform'] != 'windows-setup' ||
        data['files'] is! List ||
        (data['files'] as List).isEmpty ||
        (data['files'] as List).length > 12000)
      _fail(UpdateDownloadFailureReason.invalidMetadata);
    final paths = <String>{};
    for (final file in data['files'] as List) {
      if (file is! Map<String, dynamic> ||
          !_exact(file, {'path', 'size', 'sha256'}) ||
          file['path'] is! String ||
          (file['path'] as String).isEmpty ||
          !paths.add((file['path'] as String).toLowerCase()) ||
          file['size'] is! int ||
          (file['size'] as int) < 0 ||
          file['sha256'] is! String ||
          !_hex.hasMatch(file['sha256'] as String))
        _fail(UpdateDownloadFailureReason.invalidMetadata);
    }
    const rootFiles = {'MANGOnotes.exe', 'MANGOnotes-taskbar-outline-v1.ico'};
    final prefix = 'versions/${signed.remote.tag}/';
    final records = <String, Map<String, dynamic>>{};
    for (final value in data['files'] as List) {
      final file = value as Map<String, dynamic>;
      final path = file['path'] as String;
      if (!rootFiles.contains(path) && !path.startsWith(prefix))
        _fail(UpdateDownloadFailureReason.invalidMetadata);
      if (path.length > 512 ||
          path
              .split('/')
              .any(
                (part) =>
                    part.isEmpty ||
                    part == '.' ||
                    part == '..' ||
                    part.endsWith('.') ||
                    part.endsWith(' ') ||
                    part.contains(RegExp(r'[\\:<>"|?*\x00-\x1f]')),
              ))
        _fail(UpdateDownloadFailureReason.invalidMetadata);
      final components = path.split('/');
      for (final part in components) {
        final low = part.toLowerCase();
        final stem = low.split('.').first.trimRight();
        if (RegExp(
              r'^(con|prn|aux|nul|conin\$|conout\$|com[1-9¹²³]|lpt[1-9¹²³])$',
            ).hasMatch(stem) ||
            low == 'portable-data' ||
            low.startsWith('folio.sqlite') ||
            low == 'portable.mode' ||
            low == 'mangonotes-package-manifest-v1.json' ||
            low == 'mangonotes-package-manifest-v1.sig' ||
            low == 'mangonotes-setup-package-manifest-v1.json' ||
            low.startsWith('.mango-update') ||
            RegExp(r'^unins[0-9]+\.(exe|dat|msg)$').hasMatch(low))
          _fail(UpdateDownloadFailureReason.invalidMetadata);
      }
      records[path] = file;
    }
    for (final name in {
      ...rootFiles,
      'MANGOnotes.dll',
      'MANGOnotes.deps.json',
      'MANGOnotes.runtimeconfig.json',
      'runtime/dotnet.exe',
      'data/app.so',
    }) {
      if (!records.containsKey('$prefix$name'))
        _fail(UpdateDownloadFailureReason.invalidMetadata);
    }
    for (final name in rootFiles) {
      if (!records.containsKey(name) ||
          records[name]!['sha256'] != records['$prefix$name']!['sha256'] ||
          records[name]!['size'] != records['$prefix$name']!['size'])
        _fail(UpdateDownloadFailureReason.integrity);
    }
    return base64Encode(bytes);
  }

  /// Explicit caller opt-in is required before invoking this method. Metadata,
  /// signature and checksum must all agree before bytes of the executable or
  /// archive are downloaded. Partial artifacts are never returned.
  Future<VerifiedUpdate> prepare(
    StableReleaseVersion installed, {
    required UpdateDownloadTarget target,
    required Directory cacheDirectory,
    required bool Function() cancelled,
    StableReleaseVersion? expectedVersion,
    void Function(int received, int total)? onProgress,
  }) => _prepare(
    installed,
    target: target,
    cacheDirectory: cacheDirectory,
    cancelled: cancelled,
    expectedVersion: expectedVersion,
    onProgress: onProgress,
    recovery: false,
  );
  Future<VerifiedUpdate> prepareSetupRecovery(
    StableReleaseVersion installed, {
    required Directory cacheDirectory,
    required bool Function() cancelled,
    void Function(int, int)? onProgress,
  }) => _prepare(
    installed,
    target: UpdateDownloadTarget.windowsSetup,
    cacheDirectory: cacheDirectory,
    cancelled: cancelled,
    expectedVersion: installed,
    onProgress: onProgress,
    recovery: true,
  );
  Future<VerifiedUpdate> _prepare(
    StableReleaseVersion installed, {
    required UpdateDownloadTarget target,
    required Directory cacheDirectory,
    required bool Function() cancelled,
    required StableReleaseVersion? expectedVersion,
    required void Function(int, int)? onProgress,
    required bool recovery,
  }) => _run(cancelled, (transport, check) async {
    final signed = await _signed(
      transport,
      installed,
      expectedVersion,
      target,
      check,
      recovery: recovery,
    );
    final inventory = await _setupInventory(transport, signed, check);
    check();
    cacheDirectory = cacheDirectory.absolute;
    final ready = await _readyDirectory(cacheDirectory, create: true);
    final stage = await ready.createTemp('payload-stage-');
    await _safeDirectory(stage);
    final part = File('${stage.path}${Platform.pathSeparator}download.part');
    final finalFile = File(
      '${stage.path}${Platform.pathSeparator}${signed.asset.name}',
    );
    RandomAccessFile? writer;
    bool completed = false, renamed = false;
    try {
      await part.create(exclusive: true);
      writer = await part.open(mode: FileMode.writeOnly);
      final remoteAsset = signed.remote.assets[signed.asset.name]!;
      final response = await _response(
        transport,
        remoteAsset.uri,
        check,
        allowAssetRedirect: true,
      );
      if (response.contentLength >= 0 &&
          response.contentLength != signed.asset.size) {
        _fail(UpdateDownloadFailureReason.integrity);
      }
      final digest = _DigestSink();
      final hasher = sha256.startChunkedConversion(digest);
      var received = 0;
      onProgress?.call(0, signed.asset.size);
      await for (final chunk in response.body.timeout(requestTimeout)) {
        check();
        received += chunk.length;
        if (received > signed.asset.size)
          _fail(UpdateDownloadFailureReason.integrity);
        hasher.add(chunk);
        await writer.writeFrom(chunk);
        onProgress?.call(received, signed.asset.size);
      }
      hasher.close();
      check();
      if (received != signed.asset.size ||
          digest.result.toString() != signed.asset.sha256) {
        _fail(UpdateDownloadFailureReason.integrity);
      }
      await writer.flush();
      await writer.close();
      writer = null;
      // Reinspect the private directory before committing the name.
      await _safeDirectory(stage);
      if (await FileSystemEntity.type(finalFile.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        _fail(UpdateDownloadFailureReason.storage);
      }
      await part.rename(finalFile.path);
      renamed = true;
      await _safeArtifact(finalFile, cacheDirectory, signed.asset.name);
      // Hash the committed file as well (not just network bytes).
      await _fileDigest(finalFile, signed.asset, check);
      check();
      completed = true;
      return VerifiedUpdate._(
        path: finalFile.path,
        version: signed.remote.version,
        asset: signed.asset,
        manifestBase64: signed.manifestBase64,
        signatureBase64: signed.signatureBase64,
        keyId: signed.keyId,
        androidVersionCode: signed.androidVersionCode,
        databaseSchema: signed.databaseSchema,
        releaseId: signed.remote.id,
        assetId: remoteAsset.id,
        cacheDirectory: cacheDirectory,
        isSetupRecovery: recovery,
        setupInventoryBase64: inventory,
      );
    } finally {
      try {
        await writer?.close();
      } catch (_) {}
      if (!completed) {
        // Delete only files we created, never recurse or follow a replaced path.
        try {
          await _safeDirectory(stage);
          if (await FileSystemEntity.type(part.path, followLinks: false) ==
              FileSystemEntityType.file)
            await part.delete();
          // Delete a cancelled verified artifact only if our rename occurred
          // and path/bytes still match; a tampered file is retained safely.
          if (renamed) {
            await _safeArtifact(finalFile, cacheDirectory, signed.asset.name);
            await _fileDigest(finalFile, signed.asset, () {});
            await finalFile.delete();
          }
          if (await stage.list().isEmpty) await stage.delete();
        } catch (_) {
          /* retain suspicious/unverifiable cache for safe manual cleanup */
        }
      }
    }
  });

  Future<void> _fileDigest(
    File file,
    UpdateAsset asset,
    void Function() check,
  ) async {
    if (await file.length() != asset.size)
      _fail(UpdateDownloadFailureReason.integrity);
    final digest = _DigestSink();
    final hasher = sha256.startChunkedConversion(digest);
    var size = 0;
    await for (final chunk in file.openRead()) {
      check();
      size += chunk.length;
      if (size > asset.size) _fail(UpdateDownloadFailureReason.integrity);
      hasher.add(chunk);
    }
    hasher.close();
    check();
    if (size != asset.size || digest.result.toString() != asset.sha256)
      _fail(UpdateDownloadFailureReason.integrity);
  }

  /// A ready artifact is not an installation authorization. Revalidate exact
  /// pinned release/asset/signature bytes and on-disk content immediately before
  /// handing it to the independent native install verifier. Never redownload a
  /// changed asset under an earlier consent.
  Future<void> revalidate(
    VerifiedUpdate update, {
    required StableReleaseVersion installed,
    required bool Function() cancelled,
  }) => _run(cancelled, (transport, check) async {
    final signed = await _signed(
      transport,
      installed,
      update.version,
      update.asset.target,
      check,
      recovery: update.isSetupRecovery,
    );
    final inventory = await _setupInventory(transport, signed, check);
    if (inventory != update.setupInventoryBase64)
      _fail(UpdateDownloadFailureReason.integrity);
    if (signed.remote.id != update.releaseId ||
        signed.remote.assets[update.asset.name]!.id != update.assetId ||
        signed.manifestBase64 != update.manifestBase64 ||
        signed.signatureBase64 != update.signatureBase64 ||
        signed.keyId != update.keyId ||
        signed.asset.sha256 != update.asset.sha256 ||
        signed.asset.size != update.asset.size)
      _fail(UpdateDownloadFailureReason.integrity);
    final file = File(update.path);
    await _safeArtifact(file, update.cacheDirectory, update.asset.name);
    await _fileDigest(file, update.asset, check);
  });

  /// Only discard a previously verified artifact owned by this service. If a
  /// path or its bytes changed, fail closed instead of deleting unknown files.
  Future<void> discard(VerifiedUpdate update) async {
    try {
      final file = File(update.path);
      await _safeArtifact(file, update.cacheDirectory, update.asset.name);
      await _fileDigest(file, update.asset, () {});
      await file.delete();
      if (await file.parent.list().isEmpty) await file.parent.delete();
    } catch (_) {
      /* safe retention */
    }
  }
}
