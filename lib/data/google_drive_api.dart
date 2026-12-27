import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Immutable, content-addressed Google Drive store. No method overwrites,
/// deletes, trashes, renames, moves, or changes the sharing of a Drive item.
abstract interface class DriveSyncStore {
  Future<String> ensureRoot({String? expectedFolderId});
  Future<List<DriveStoredFile>> listFiles(String folderId, String kind);
  Future<List<int>> readFile(DriveStoredFile file);
  Future<void> putImmutable(
    String folderId, {
    required String kind,
    required String hash,
    required List<int> bytes,
  });
}

class DriveStoredFile {
  const DriveStoredFile({
    required this.id,
    required this.hash,
    required this.kind,
    required this.folderId,
    this.checksumVerified = false,
  });

  /// True only when Drive returned the immutable file's SHA-256 checksum
  /// matching the protocol marker. A cached commit may then skip media GET.
  final bool checksumVerified;
  final String id;
  final String hash;
  final String kind;
  final String folderId;
}

class DriveApiException implements Exception {
  const DriveApiException(
    this.status,
    this.message, [
    this.retryAfter,
    this.phase,
  ]);
  final int status;
  final String message;
  final DateTime? retryAfter;
  final String? phase;
  @override
  String toString() => message;
}

/// A malformed or untrusted Drive response, with a fixed, non-sensitive
/// diagnostic phase. It remains a FormatException for existing callers.
class DriveFormatException extends FormatException {
  const DriveFormatException(String message, this.phase) : super(message);
  final String phase;
}

/// Deliberately excludes response URLs, raw server errors and credentials
/// from exceptions and public status messages.
class DriveHttpResponse {
  DriveHttpResponse(
    this.status,
    this.bytes, [
    Map<String, String> headers = const {},
  ]) : headers = {
         for (final e in headers.entries) e.key.toLowerCase(): e.value,
       };
  final int status;
  final List<int> bytes;
  final Map<String, String> headers;
}

abstract interface class DriveHttpTransport {
  Future<DriveHttpResponse> request(
    String method,
    Uri uri, {
    required Map<String, String> headers,
    required List<int> bytes,
    required int maxResponseBytes,
  });
}

class IoDriveHttpTransport implements DriveHttpTransport {
  const IoDriveHttpTransport();

  @override
  Future<DriveHttpResponse> request(
    String method,
    Uri uri, {
    required Map<String, String> headers,
    required List<int> bytes,
    required int maxResponseBytes,
  }) async {
    _validateGoogleUri(uri);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    const deadline = Duration(seconds: 60);
    final watch = Stopwatch()..start();
    Duration remaining() {
      final time = deadline - watch.elapsed;
      if (time <= Duration.zero)
        throw TimeoutException('Drive request deadline.');
      return time;
    }

    try {
      final request = await client.openUrl(method, uri).timeout(remaining());
      request.followRedirects = false;
      request.maxRedirects = 0;
      for (final entry in headers.entries) {
        request.headers.set(entry.key, entry.value);
      }
      request.contentLength = bytes.length;
      if (bytes.isNotEmpty) request.add(bytes);
      final response = await request.close().timeout(remaining());
      if (response.contentLength > maxResponseBytes) {
        throw const FormatException('Google Drive response exceeds limit.');
      }
      Future<List<int>> consume() async {
        final collected = BytesBuilder(copy: false);
        await for (final chunk in response) {
          if (collected.length + chunk.length > maxResponseBytes) {
            throw const FormatException('Google Drive response exceeds limit.');
          }
          collected.add(chunk);
        }
        return collected.takeBytes();
      }

      final data = await consume().timeout(remaining());
      return DriveHttpResponse(response.statusCode, data, {
        for (final key in ['location', 'range', 'retry-after'])
          if (response.headers.value(key) case final String value) key: value,
      });
    } on DriveApiException {
      rethrow;
    } on FormatException {
      rethrow;
    } catch (_) {
      // dart:io exceptions may contain a request URI (including the resumable
      // upload ID). Don't let it escape to the UI or application logger.
      throw const DriveApiException(0, 'Google Drive network request failed.');
    } finally {
      client.close(force: true);
    }
  }
}

void _validateGoogleUri(Uri uri) {
  if (uri.scheme != 'https' ||
      uri.host != 'www.googleapis.com' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      !(uri.path.startsWith('/drive/v3/') ||
          uri.path == '/upload/drive/v3/files')) {
    throw const FormatException('Unexpected Google Drive request destination.');
  }
}

/// One authenticated, account-bound Drive v3 store per sync session.
///
/// The application requests only drive.file in its authorization layer.
/// appProperties identify private app-created files; display names are never
/// treated as identity. The root must be a sole, owned, private My Drive child.
/// Pre-generated IDs and immutable SHA-256 names let uncertain requests retry
/// safely without requiring undocumented file-update conditional semantics.
///
/// Official API references:
/// https://developers.google.com/workspace/drive/api/guides/create-file
/// https://developers.google.com/workspace/drive/api/guides/manage-uploads
/// https://developers.google.com/workspace/drive/api/guides/search-files
/// https://developers.google.com/workspace/drive/api/reference/rest/v3/files/list
const mangoDriveQaMode = bool.fromEnvironment('MANGO_GOOGLE_DRIVE_QA');

class GoogleDriveApi implements DriveSyncStore {
  GoogleDriveApi({
    required this.expectedAccountId,
    required this.accessToken,
    DriveHttpTransport? transport,
    this.loadPendingRootId,
    this.savePendingRootId,
    this.qaMode = mangoDriveQaMode,
  }) : _transport = transport ?? const IoDriveHttpTransport() {
    if (expectedAccountId.isEmpty || expectedAccountId.length > 256) {
      throw const FormatException('Missing Google Drive account identity.');
    }
  }

  final String expectedAccountId;
  final bool qaMode;
  final Future<String> Function({required bool forceRefresh}) accessToken;
  final Future<String?> Function()? loadPendingRootId;
  final Future<void> Function(String?)? savePendingRootId;
  final DriveHttpTransport _transport;
  String? _verifiedToken, _boundRoot, _rootParent, _pendingRoot;

  static const folderName = 'MANGOnotes';
  static const qaFolderName = 'MANGOnotes Test';
  static const protocolKey = 'mangoProtocol';
  static const protocolValue = 'mangonotes-drive-v1';
  static const qaProtocolValue = 'mangonotes-drive-qa-v1';
  String get _protocol => qaMode ? qaProtocolValue : protocolValue;
  String get _folderName => qaMode ? qaFolderName : folderName;
  static const kindKey = 'mangoKind';
  static const hashKey = 'mangoHash';
  static const rootKind = 'root-v1';
  static const objectKind = 'object-v1';
  static const commitKind = 'commit-v1';
  static const _folderMime = 'application/vnd.google-apps.folder';
  static const _binaryMime = 'application/octet-stream';
  static const _fields =
      'id,name,mimeType,parents,trashed,ownedByMe,shared,appProperties,size,sha256Checksum';
  static const maxObjectBytes = 128 * 1024 * 1024;
  static const _maxMetadata = 8 * 1024 * 1024;
  static const _multipartLimit = 5 * 1024 * 1024;
  static const _chunk = 2 * 1024 * 1024;
  static final _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,256}$');
  static final _hashPattern = RegExp(r'^[a-f0-9]{64}$');

  static Uri _api(String path, [Map<String, String>? query]) =>
      Uri.https('www.googleapis.com', '/drive/v3/$path', query);
  static Uri _upload(String type) => Uri.https(
    'www.googleapis.com',
    '/upload/drive/v3/files',
    {'uploadType': type, 'fields': _fields, 'ignoreDefaultVisibility': 'true'},
  );
  static String _id(String id) {
    if (!_idPattern.hasMatch(id)) {
      throw const FormatException('Invalid Google Drive file ID.');
    }
    return id;
  }

  static String _hash(String hash) {
    if (!_hashPattern.hasMatch(hash)) {
      throw const FormatException('Invalid Google Drive content hash.');
    }
    return hash;
  }

  static String _kind(String kind) {
    if (kind != objectKind && kind != commitKind) {
      throw const FormatException('Unsupported Google Drive object kind.');
    }
    return kind;
  }

  static Map<String, dynamic> _map(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('Invalid Google Drive metadata.');
    }
    return raw;
  }

  static Map<String, dynamic> _json(DriveHttpResponse response) {
    try {
      return _map(jsonDecode(utf8.decode(response.bytes)));
    } catch (_) {
      throw const FormatException('Invalid Google Drive operation response.');
    }
  }

  static String _kindPhase(String kind) => switch (kind) {
    objectKind => 'object',
    commitKind => 'commit',
    _ => 'put-immutable',
  };

  static String _mergePhase(String outer, String? inner) {
    if (inner == null) return outer;
    if (const {'object', 'commit', 'root'}.contains(outer) &&
        !inner.startsWith('$outer/')) {
      return '$outer/$inner';
    }
    return inner;
  }

  /// Keep the innermost known phase and prefix public operation kind. Never
  /// forward an unknown FormatException's source, offset, or message.
  static Future<T> _at<T>(String phase, Future<T> Function() work) async {
    try {
      return await work();
    } on DriveApiException catch (e) {
      throw DriveApiException(
        e.status,
        e.message,
        e.retryAfter,
        _mergePhase(phase, e.phase),
      );
    } on DriveFormatException catch (e) {
      throw DriveFormatException(e.message, _mergePhase(phase, e.phase));
    } on FormatException {
      throw DriveFormatException('Invalid Google Drive operation data.', phase);
    }
  }

  static bool _ok(int status) => status >= 200 && status < 300;
  static bool _retryable(DriveApiException e) =>
      e.status == 0 || e.status == 408 || e.status == 409 || e.status >= 500;

  static DateTime? _retryAt(DriveHttpResponse response) {
    final raw = response.headers['retry-after'];
    if (raw != null) {
      final seconds = int.tryParse(raw);
      if (seconds != null) {
        return DateTime.now().add(Duration(seconds: seconds.clamp(1, 86400)));
      }
      try {
        final date = HttpDate.parse(raw);
        if (date.isAfter(DateTime.now())) return date;
      } catch (_) {}
    }
    if (response.status == 429 || response.status == 503) {
      return DateTime.now().add(const Duration(minutes: 1));
    }
    if (response.status == 403) {
      // The API also returns HTTP 403 for quota errors rather than solely
      // permission errors. Only examine known constant reason strings.
      try {
        final error = _map(_json(response)['error']);
        final errors = error['errors'];
        if (errors is List &&
            errors.any(
              (e) =>
                  e is Map &&
                  const {
                    'rateLimitExceeded',
                    'userRateLimitExceeded',
                  }.contains(e['reason']),
            )) {
          return DateTime.now().add(const Duration(minutes: 1));
        }
      } catch (_) {}
    }
    return null;
  }

  static DriveApiException _failure(DriveHttpResponse response) {
    final status = response.status;
    final retry = _retryAt(response);
    return DriveApiException(status, switch (status) {
      401 => 'Google Drive authorization has expired. Reconnect the account.',
      403 =>
        retry == null
            ? 'Google Drive refused access or permission to write.'
            : 'Google Drive temporarily limited requests.',
      404 => 'The saved Google Drive item is missing or inaccessible.',
      429 => 'Google Drive temporarily limited requests.',
      _ => 'Google Drive returned HTTP $status.',
    }, retry);
  }

  Future<String> _authorize({bool forceRefresh = false}) =>
      _at('authorize', () => _authorizeImpl(forceRefresh: forceRefresh));

  Future<String> _authorizeImpl({required bool forceRefresh}) async {
    if (!forceRefresh && _verifiedToken != null) return _verifiedToken!;
    _verifiedToken = null;
    final String token;
    try {
      token = await accessToken(forceRefresh: forceRefresh);
    } catch (_) {
      throw const DriveApiException(
        401,
        'Google Drive authorization is required.',
      );
    }
    if (token.isEmpty || token.contains(RegExp(r'[\x00-\x20\x7f]'))) {
      throw const DriveApiException(401, 'Invalid Google Drive authorization.');
    }
    final result = await _raw(
      'GET',
      _api('about', {'fields': 'user(permissionId,emailAddress)'}),
      token: token,
    );
    if (!_ok(result.status)) throw _failure(result);
    final user = _map(_json(result)['user']);
    if (user['permissionId'] != expectedAccountId) {
      throw const DriveApiException(
        403,
        'The connected Google Drive account changed.',
      );
    }
    return _verifiedToken = token;
  }

  Future<DriveHttpResponse> _raw(
    String method,
    Uri uri, {
    required String token,
    Map<String, String> headers = const {},
    List<int> bytes = const [],
    int maxResponseBytes = _maxMetadata,
  }) async {
    _validateGoogleUri(uri);
    try {
      final response = await _transport.request(
        method,
        uri,
        headers: {...headers, 'authorization': 'Bearer $token'},
        bytes: bytes,
        maxResponseBytes: maxResponseBytes,
      );
      if (response.bytes.length > maxResponseBytes) {
        throw const FormatException('Google Drive response exceeds limit.');
      }
      return response;
    } on DriveApiException {
      rethrow;
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const DriveApiException(0, 'Google Drive network request failed.');
    }
  }

  Future<DriveHttpResponse> _request(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int> bytes = const [],
    int maxResponseBytes = _maxMetadata,
    Set<int> allow = const {},
  }) async {
    String token;
    try {
      token = await _authorize();
    } on DriveApiException catch (e) {
      if (e.status != 401) rethrow;
      token = await _authorize(forceRefresh: true);
    }
    var r = await _raw(
      method,
      uri,
      token: token,
      headers: headers,
      bytes: bytes,
      maxResponseBytes: maxResponseBytes,
    );
    if (r.status == 401) {
      token = await _authorize(forceRefresh: true);
      r = await _raw(
        method,
        uri,
        token: token,
        headers: headers,
        bytes: bytes,
        maxResponseBytes: maxResponseBytes,
      );
    }
    if (!_ok(r.status) && !allow.contains(r.status)) throw _failure(r);
    return r;
  }

  static String _property(String key, String value) =>
      "appProperties has { key='$key' and value='$value' }";
  String _queryKind(String kind) =>
      '${_property(protocolKey, _protocol)} and ${_property(kindKey, kind)}';

  Future<List<Map<String, dynamic>>> _list(String q) =>
      _at('list', () => _listImpl(q));

  Future<List<Map<String, dynamic>>> _listImpl(String q) async {
    final found = <Map<String, dynamic>>[];
    final seenPages = <String>{};
    final seenIds = <String>{};
    String? page;
    do {
      final result = _json(
        await _request(
          'GET',
          _api('files', {
            'q': q,
            'spaces': 'drive',
            'corpora': 'user',
            'pageSize': '1000',
            'fields': 'nextPageToken,incompleteSearch,files($_fields)',
            if (page != null) 'pageToken': page,
          }),
        ),
      );
      if (result['incompleteSearch'] == true) {
        throw const FormatException(
          'Google Drive returned an incomplete search.',
        );
      }
      if (result['files'] is! List) {
        throw const FormatException('Invalid Google Drive file list.');
      }
      for (final raw in result['files'] as List) {
        final file = _map(raw);
        final id = file['id'];
        if (id is! String || !seenIds.add(_id(id))) {
          throw const FormatException('Unstable Google Drive file listing.');
        }
        found.add(file);
        if (found.length > 100000) {
          throw const FormatException('Google Drive file list exceeds limit.');
        }
      }
      final next = result['nextPageToken'];
      if (next != null &&
          (next is! String ||
              next.isEmpty ||
              !seenPages.add(next) ||
              seenPages.length > 10000)) {
        throw const FormatException('Unstable Google Drive pagination.');
      }
      page = next as String?;
    } while (page != null);
    return found;
  }

  Future<Map<String, dynamic>?> _metadata(
    String id, {
    bool missingAllowed = false,
  }) =>
      _at('metadata', () => _metadataImpl(id, missingAllowed: missingAllowed));

  Future<Map<String, dynamic>?> _metadataImpl(
    String id, {
    required bool missingAllowed,
  }) async {
    final result = await _request(
      'GET',
      _api('files/${_id(id)}', {'fields': _fields}),
      allow: missingAllowed ? {404} : const {},
    );
    if (result.status == 404) return null;
    final item = _json(result);
    if (item['id'] != id) {
      throw const FormatException('Google Drive file identity mismatch.');
    }
    return item;
  }

  Map<String, dynamic> _properties(String kind, [String? hash]) => {
    protocolKey: _protocol,
    kindKey: kind,
    if (hash != null) hashKey: hash,
  };

  static void _checkPrivate(Map<String, dynamic> item) {
    if (item['trashed'] != false ||
        item['ownedByMe'] != true ||
        item['shared'] != false) {
      throw const FormatException(
        'Google Drive sync data is trashed, shared, or not privately owned.',
      );
    }
  }

  static String _singleParent(Map<String, dynamic> item) {
    final parents = item['parents'];
    if (parents is! List || parents.length != 1 || parents.single is! String) {
      throw const FormatException('Unexpected Google Drive file location.');
    }
    return _id(parents.single as String);
  }

  void _checkMarker(Map<String, dynamic> item, String kind) {
    final props = _map(item['appProperties']);
    if (props[protocolKey] != _protocol || props[kindKey] != kind) {
      throw const FormatException('Google Drive sync marker mismatch.');
    }
  }

  String _checkRoot(Map<String, dynamic> item) {
    _checkPrivate(item);
    _checkMarker(item, rootKind);
    if (item['mimeType'] != _folderMime) {
      throw const FormatException('Google Drive sync marker is not a folder.');
    }
    return _singleParent(item);
  }

  // Drive may sniff binary uploads and return video/mp4, image/png,
  // application/json etc. MIME is descriptive, not the content identity.
  // Never accept native Google Workspace resources (Docs, shortcuts,
  // folders, drive-sdk objects) because they are not immutable blobs.
  static final _mimePattern = RegExp(
    r"^[A-Za-z0-9!#$%&'*+.^_`|~-]+/[A-Za-z0-9!#$%&'*+.^_`|~-]+$",
  );
  static bool _isBinaryMime(Object? mime) {
    if (mime is! String ||
        mime.length > 255 ||
        _mimePattern.matchAsPrefix(mime)?.end != mime.length) {
      return false;
    }
    final normalized = mime.toLowerCase();
    return !normalized.contains('*') &&
        normalized != 'application/vnd.google-apps' &&
        !normalized.startsWith('application/vnd.google-apps.');
  }

  DriveStoredFile _checkFile(
    Map<String, dynamic> item,
    String folderId,
    String kind, [
    String? hash,
  ]) {
    try {
      _checkPrivate(item);
      _checkMarker(item, kind);
      final markHash = _map(item['appProperties'])[hashKey];
      final id = item['id'];
      if (id is! String ||
          markHash is! String ||
          (hash != null && markHash != hash) ||
          !_isBinaryMime(item['mimeType']) ||
          _singleParent(item) != folderId) {
        throw const FormatException(
          'Google Drive immutable item metadata mismatch.',
        );
      }
      final checksum = item['sha256Checksum'];
      // Drive may omit (or return an empty) checksum until indexing catches
      // up. That is not verification: the caller must read back actual bytes.
      if (checksum != null && checksum != '' && checksum != markHash) {
        throw const FormatException(
          'Google Drive immutable item checksum mismatch.',
        );
      }
      final size = item['size'];
      final length = size is String ? int.tryParse(size) : null;
      if (length == null || length < 0 || length > maxObjectBytes) {
        throw const FormatException(
          'Invalid Google Drive immutable item size.',
        );
      }
      return DriveStoredFile(
        id: _id(id),
        hash: _hash(markHash),
        kind: _kind(kind),
        folderId: folderId,
        checksumVerified: checksum == markHash,
      );
    } on FormatException {
      throw const DriveFormatException(
        'Invalid Google Drive immutable item metadata.',
        'verify-metadata',
      );
    }
  }

  Future<String> _generateId() async {
    final json = _json(
      await _request(
        'GET',
        _api('files/generateIds', {
          'count': '1',
          'space': 'drive',
          'type': 'files',
        }),
      ),
    );
    final ids = json['ids'];
    if (ids is! List || ids.length != 1 || ids.single is! String) {
      throw const FormatException('Google Drive did not generate a file ID.');
    }
    return _id(ids.single as String);
  }

  Future<void> _createRoot(String id) async {
    final metadata = {
      'id': id,
      'name': _folderName,
      'mimeType': _folderMime,
      'parents': ['root'],
      'appProperties': _properties(rootKind),
    };
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await _request(
          'POST',
          _api('files', {'fields': _fields, 'ignoreDefaultVisibility': 'true'}),
          headers: {'content-type': 'application/json; charset=UTF-8'},
          bytes: utf8.encode(jsonEncode(metadata)),
        );
        return;
      } on DriveApiException catch (e) {
        if (!_retryable(e) || e.retryAfter != null) rethrow;
        final existing = await _metadata(id, missingAllowed: true);
        if (existing != null) {
          _checkRoot(existing);
          return;
        }
        if (attempt == 2) rethrow;
      }
    }
  }

  @override
  Future<String> ensureRoot({String? expectedFolderId}) =>
      _at('root', () => _ensureRoot(expectedFolderId: expectedFolderId));

  Future<String> _ensureRoot({String? expectedFolderId}) async {
    _boundRoot = null;
    _rootParent = null;
    // _request verifies the account before the first metadata operation and
    // can refresh an expired token once.
    if (expectedFolderId != null) _id(expectedFolderId);
    final savedPending = _pendingRoot ?? await loadPendingRootId?.call();
    if (savedPending != null) _id(savedPending);
    final roots = await _list(_queryKind(rootKind));
    if (roots.length > 1) {
      throw const FormatException(
        'Several Mango sync folders exist on Google Drive. No data was changed.',
      );
    }
    if (roots.isNotEmpty) _checkRoot(roots.single);
    // A configured folder may never silently be regenerated/adopted.
    final expected = expectedFolderId ?? savedPending;
    String? root = roots.singleOrNull?['id'] as String?;
    if (expected != null && root != null && expected != root) {
      throw const FormatException('Google Drive sync folder identity changed.');
    }
    if (root == null && expectedFolderId != null) {
      throw const FormatException(
        'The saved Google Drive sync folder is missing or inaccessible.',
      );
    }
    if (root == null) {
      // Persist the pre-generated ID before creating. If the previous create
      // timed out or the process exited, we retry this exact same file ID.
      root = savedPending ?? await _generateId();
      if (savedPending == null) {
        await savePendingRootId?.call(root);
        _pendingRoot = root;
      }
      final existing = await _metadata(root, missingAllowed: true);
      if (existing == null) {
        await _createRoot(root);
      } else {
        _checkRoot(existing);
      }
    }
    _id(root);
    // Requery after creation: Drive allows duplicate folder names/markers.
    // Concurrent first connections on two devices may create distinct IDs;
    // abort rather than choosing an ambiguous root or deleting either.
    final after = await _list(_queryKind(rootKind));
    if (after.length != 1 || after.single['id'] != root) {
      throw const FormatException(
        'Google Drive sync folder is ambiguous or not yet visible. Try again.',
      );
    }
    _checkRoot(after.single);
    final topLevel = await _list(
      "${_queryKind(rootKind)} and 'root' in parents",
    );
    if (topLevel.length != 1 || topLevel.single['id'] != root) {
      throw const FormatException(
        'Google Drive sync folder is no longer in My Drive root.',
      );
    }
    final item = (await _metadata(root))!;
    _rootParent = _checkRoot(item);
    if (_rootParent != _singleParent(topLevel.single)) {
      throw const FormatException('Google Drive sync folder location changed.');
    }
    _boundRoot = root;
    // Don't clear the pending ID here: the caller persists the verified
    // account+folder binding first (then may clear it).
    return root;
  }

  Future<void> _requireRoot(String folderId) async {
    _id(folderId);
    if (_boundRoot != folderId || _rootParent == null) {
      throw const FormatException(
        'Google Drive sync folder has not been verified.',
      );
    }
    final item = (await _metadata(folderId))!;
    if (_checkRoot(item) != _rootParent) {
      throw const FormatException('Google Drive sync folder location changed.');
    }
  }

  Future<void> _requireUniqueRoot(String folderId) async {
    await _requireRoot(folderId);
    final roots = await _list(_queryKind(rootKind));
    if (roots.length != 1 || roots.single['id'] != folderId) {
      throw const FormatException(
        'Google Drive sync folder is ambiguous. No new revision can be committed.',
      );
    }
    if (_checkRoot(roots.single) != _rootParent) {
      throw const FormatException('Google Drive sync folder location changed.');
    }
  }

  Future<List<DriveStoredFile>> _files(
    String folderId,
    String kind, {
    String? hash,
  }) async {
    _id(folderId);
    _kind(kind);
    final q =
        "${_queryKind(kind)} and '$folderId' in parents" +
        (hash == null ? '' : ' and ${_property(hashKey, _hash(hash))}');
    final files = await _list(q);
    return [for (final item in files) _checkFile(item, folderId, kind, hash)];
  }

  @override
  Future<List<DriveStoredFile>> listFiles(String folderId, String kind) =>
      _at(_kindPhase(kind), () async {
        await _requireRoot(folderId);
        return _files(folderId, kind);
      });

  Future<List<int>> _readVerified(DriveStoredFile file) =>
      _at('verify-content', () => _readVerifiedImpl(file));

  Future<List<int>> _readVerifiedImpl(DriveStoredFile file) async {
    final item = (await _metadata(file.id))!;
    _checkFile(item, file.folderId, file.kind, file.hash);
    final result = await _request(
      'GET',
      _api('files/${_id(file.id)}', {'alt': 'media'}),
      maxResponseBytes: maxObjectBytes,
    );
    if (sha256.convert(result.bytes).toString() != file.hash ||
        result.bytes.length != int.parse(item['size'] as String)) {
      throw const DriveFormatException(
        'Google Drive immutable data hash mismatch.',
        'verify-content',
      );
    }
    return result.bytes;
  }

  @override
  Future<List<int>> readFile(DriveStoredFile file) =>
      _at(_kindPhase(file.kind), () async {
        await _requireRoot(file.folderId);
        return _readVerified(file);
      });

  static List<int> _multipart(
    Map<String, dynamic> metadata,
    List<int> data,
    String boundary,
  ) =>
      (BytesBuilder(copy: false)
            ..add(
              utf8.encode(
                '--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n'
                '${jsonEncode(metadata)}\r\n--$boundary\r\nContent-Type: $_binaryMime\r\n\r\n',
              ),
            )
            ..add(data)
            ..add(utf8.encode('\r\n--$boundary--\r\n')))
          .takeBytes();

  Future<void> _uploadSmall(Map<String, dynamic> metadata, List<int> bytes) =>
      _at('upload-multipart', () => _uploadSmallImpl(metadata, bytes));

  Future<void> _uploadSmallImpl(
    Map<String, dynamic> metadata,
    List<int> bytes,
  ) async {
    final random = Random.secure();
    final boundary =
        'mango-${List.generate(24, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
    await _request(
      'POST',
      _upload('multipart'),
      headers: {'content-type': 'multipart/related; boundary=$boundary'},
      bytes: _multipart(metadata, bytes, boundary),
    );
  }

  static Uri _sessionUri(DriveHttpResponse response) {
    final raw = response.headers['location'];
    final uri = raw == null ? null : Uri.tryParse(raw);
    if (uri == null) {
      throw const FormatException('Google Drive upload session is missing.');
    }
    _validateGoogleUri(uri);
    if (uri.path != '/upload/drive/v3/files' ||
        (uri.queryParameters['upload_id'] ?? '').isEmpty) {
      throw const FormatException(
        'Invalid Google Drive resumable upload session.',
      );
    }
    return uri;
  }

  static int _nextOffset(DriveHttpResponse response, int total) {
    final range = response.headers['range'];
    if (range == null) return 0;
    final match = RegExp(r'^bytes=0-([0-9]+)$').firstMatch(range);
    final last = match == null ? null : int.tryParse(match.group(1)!);
    if (last == null || last < 0 || last >= total) {
      throw const FormatException(
        'Invalid Google Drive resumable upload range.',
      );
    }
    return last + 1;
  }

  Future<void> _uploadLarge(Map<String, dynamic> metadata, List<int> bytes) =>
      _at('upload-resumable', () => _uploadLargeImpl(metadata, bytes));

  Future<void> _uploadLargeImpl(
    Map<String, dynamic> metadata,
    List<int> bytes,
  ) async {
    final start = await _request(
      'POST',
      _upload('resumable'),
      headers: {
        'content-type': 'application/json; charset=UTF-8',
        'x-upload-content-type': _binaryMime,
        'x-upload-content-length': bytes.length.toString(),
      },
      bytes: utf8.encode(jsonEncode(metadata)),
    );
    final uri = _sessionUri(start);
    var offset = 0, stalled = 0;
    while (offset < bytes.length) {
      final end = min(offset + _chunk, bytes.length);
      DriveHttpResponse result;
      try {
        result = await _request(
          'PUT',
          uri,
          headers: {
            'content-type': _binaryMime,
            'content-range': 'bytes $offset-${end - 1}/${bytes.length}',
          },
          bytes: bytes.sublist(offset, end),
          allow: {308},
        );
      } on DriveApiException catch (e) {
        if (e.status == 404) {
          throw const DriveApiException(
            409,
            'Google Drive upload session expired.',
          );
        }
        if (!_retryable(e) || e.retryAfter != null) rethrow;
        // Never guess the acknowledged bytes after a lost response.
        result = await _request(
          'PUT',
          uri,
          headers: {'content-range': 'bytes */${bytes.length}'},
          allow: {308, 404},
        );
        if (result.status == 404) {
          throw const DriveApiException(
            409,
            'Google Drive upload session expired.',
          );
        }
      }
      if (_ok(result.status)) return;
      final next = _nextOffset(result, bytes.length);
      if (next < offset || next > end || next == bytes.length) {
        throw const FormatException('Unexpected Google Drive upload progress.');
      }
      if (next == offset) {
        if (++stalled >= 3) {
          throw const DriveApiException(
            409,
            'Google Drive upload did not advance.',
          );
        }
      } else {
        stalled = 0;
      }
      offset = next;
    }
  }

  @override
  Future<void> putImmutable(
    String folderId, {
    required String kind,
    required String hash,
    required List<int> bytes,
  }) => _at(
    _kindPhase(kind),
    () => _putImmutable(folderId, kind: kind, hash: hash, bytes: bytes),
  );

  Future<void> _putImmutable(
    String folderId, {
    required String kind,
    required String hash,
    required List<int> bytes,
  }) async {
    _kind(kind);
    _hash(hash);
    if (bytes.length > maxObjectBytes ||
        sha256.convert(bytes).toString() != hash) {
      throw const FormatException(
        'Invalid Google Drive immutable object bytes.',
      );
    }
    if (kind == commitKind) {
      await _requireUniqueRoot(folderId);
    } else {
      await _requireRoot(folderId);
    }
    final existing = await _files(folderId, kind, hash: hash);
    if (existing.isNotEmpty) {
      // Concurrent writers may create different IDs for the same digest;
      // all visible duplicates must contain exactly the expected bytes.
      for (final file in existing) {
        await _readVerified(file);
      }
      if (kind == commitKind) await _requireUniqueRoot(folderId);
      return;
    }
    final id = await _generateId();
    final metadata = {
      'id': id,
      'name': '$kind-$hash.bin',
      'mimeType': _binaryMime,
      'parents': [folderId],
      'appProperties': _properties(kind, hash),
    };
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        if (kind == commitKind) {
          await _requireUniqueRoot(folderId);
        } else {
          await _requireRoot(folderId);
        }
        if (bytes.length <= _multipartLimit) {
          await _uploadSmall(metadata, bytes);
        } else {
          await _uploadLarge(metadata, bytes);
        }
      } on DriveApiException catch (e) {
        if (!_retryable(e) || e.retryAfter != null) rethrow;
        final found = await _metadata(id, missingAllowed: true);
        if (found == null) {
          if (attempt == 2) rethrow;
          continue;
        }
        final file = _checkFile(found, folderId, kind, hash);
        await _readVerified(file);
        if (kind == commitKind) await _requireUniqueRoot(folderId);
        return;
      }
      final found = (await _metadata(id))!;
      final file = _checkFile(found, folderId, kind, hash);
      // A server-supplied SHA-256 checksum avoids re-downloading a newly
      // uploaded blob. Older/absent checksum metadata requires byte readback.
      if (found['sha256Checksum'] != hash) await _readVerified(file);
      if (int.parse(found['size'] as String) != bytes.length) {
        throw const FormatException(
          'Google Drive immutable item size mismatch.',
        );
      }
      if (kind == commitKind) await _requireUniqueRoot(folderId);
      return;
    }
  }
}
