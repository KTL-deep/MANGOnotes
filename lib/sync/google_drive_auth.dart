import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../platform.dart';

const driveFileScope = 'https://www.googleapis.com/auth/drive.file';

enum DriveAuthAvailabilityReason {
  ready,
  notConfigured,
  unsupportedPlatform,
  playServicesUnavailable,
}

class DriveAuthAvailability {
  const DriveAuthAvailability(this.reason);
  final DriveAuthAvailabilityReason reason;
  bool get available => reason == DriveAuthAvailabilityReason.ready;
}

enum DriveAuthCode {
  unavailable,
  cancelled,
  reauthRequired,
  accountMismatch,
  insufficientScope,
  secureStorage,
  network,
  invalidResponse,
  desktopClientSecret,
  desktopBuildConfig,
  busy,
}

enum DriveAuthPhase {
  loopback,
  browser,
  callback,
  tokenExchange,
  driveIdentity,
  localClientConfig,
}

enum DriveOAuthFailure {
  missingClientSecret,
  invalidClient,
  invalidGrant,
  invalidRequest,
  unauthorizedClient,
  invalidScope,
  accessDenied,
  unsupportedGrantType,
  other,
}

/// Messages are intentionally fixed; OAuth responses/URLs/tokens never appear
/// in exceptions, preferences, console output, or sync status messages.
class DriveAuthException implements Exception {
  const DriveAuthException(
    this.code, {
    this.phase,
    this.httpStatus,
    this.oauthFailure,
  });
  final DriveAuthCode code;
  final DriveAuthPhase? phase;
  final int? httpStatus;
  final DriveOAuthFailure? oauthFailure;

  /// Only fixed identifiers and a valid HTTP status are exposed.
  String get safeDiagnostic {
    final status = httpStatus;
    return [
      if (phase != null) phase!.name,
      if (status != null && status >= 100 && status <= 599) 'HTTP $status',
      if (oauthFailure != null) oauthFailure!.name,
    ].join(' · ');
  }

  DriveAuthException inPhase(DriveAuthPhase value) => phase != null
      ? this
      : DriveAuthException(
          code,
          phase: value,
          httpStatus: httpStatus,
          oauthFailure: oauthFailure,
        );

  bool get requiresReauth =>
      code == DriveAuthCode.reauthRequired ||
      code == DriveAuthCode.accountMismatch ||
      code == DriveAuthCode.desktopClientSecret ||
      code == DriveAuthCode.desktopBuildConfig;
  @override
  String toString() => switch (code) {
    DriveAuthCode.unavailable => 'Google Drive authorization is unavailable.',
    DriveAuthCode.cancelled => 'Google Drive authorization was cancelled.',
    DriveAuthCode.reauthRequired => 'Reconnect Google Drive to continue.',
    DriveAuthCode.accountMismatch =>
      'Google Drive account does not match the saved connection.',
    DriveAuthCode.insufficientScope =>
      'Google Drive file permission was not granted.',
    DriveAuthCode.secureStorage =>
      'Google Drive credentials could not be stored securely.',
    DriveAuthCode.network => 'Could not reach Google Drive authorization.',
    DriveAuthCode.invalidResponse =>
      'Google Drive authorization returned an invalid response.',
    DriveAuthCode.desktopClientSecret =>
      'The registered desktop OAuth client requires local configuration.',
    DriveAuthCode.desktopBuildConfig =>
      'The registered Desktop OAuth build configuration was rejected.',
    DriveAuthCode.busy => 'Google Drive authorization is already in progress.',
  };
}

class DriveAccount {
  const DriveAccount(this.id, this.email);

  /// Drive User.permissionId, not a mutable email or a folder id.
  final String id;
  final String email;
  @override
  bool operator ==(Object other) =>
      other is DriveAccount && other.id == id && other.email == email;
  @override
  int get hashCode => Object.hash(id, email);
}

class DriveTokens {
  const DriveTokens({
    required this.accessToken,
    required this.scopes,
    required this.expiresAt,
    this.refreshToken,
  });
  final String accessToken;
  final Set<String> scopes;
  final DateTime expiresAt;
  // Desktop only; Android delegates renewal to Google Play services.
  final String? refreshToken;
}

/// Platform implementation. A no-interaction request must never prompt, choose
/// an account, or fall back to a different account.
abstract class DriveAuthBackend {
  Future<DriveAuthAvailability> availability();
  bool get usesRefreshToken;
  Future<DriveTokens?> request({
    required bool interactive,
    required bool chooseAccount,
    String? email,
    String? refreshToken,
    String? previousAccessToken,
  });
  Future<void> clearCachedToken(String accessToken);
}

/// The store takes an already serialized secret record and encrypts it locally.
/// Individual tests can use an in-memory implementation. No cloud/backup IO.
abstract class DriveAuthStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> clear();
}

typedef DriveIdentityLookup = Future<DriveAccount> Function(String token);
typedef DriveHttp =
    Future<Map<String, dynamic>> Function(
      String method,
      Uri uri,
      Map<String, String> headers,
      Map<String, String>? form,
    );
typedef DriveBrowser = Future<bool> Function(Uri url);

class _SecureDriveStore implements DriveAuthStore {
  _SecureDriveStore([this.fileName = '.google-drive-auth.enc']);
  final String fileName;
  Future<File> _file() async {
    final path = await Native.directory();
    return File('$path${Platform.pathSeparator}$fileName');
  }

  @override
  Future<String?> read() async {
    try {
      final file = await _file();
      if (!await file.exists()) return null;
      if (await file.length() > 32768) {
        throw const DriveAuthException(DriveAuthCode.secureStorage);
      }
      final cipher = await file.readAsString();
      final plain = await Native.unprotectSecret(cipher);
      if (plain == null || plain.isEmpty) {
        throw const DriveAuthException(DriveAuthCode.secureStorage);
      }
      return plain;
    } catch (_) {
      throw const DriveAuthException(DriveAuthCode.secureStorage);
    }
  }

  @override
  Future<void> write(String value) async {
    File? temporary;
    try {
      final cipher = await Native.protectSecret(value);
      if (cipher.isEmpty)
        throw const DriveAuthException(DriveAuthCode.secureStorage);
      final file = await _file();
      await file.parent.create(recursive: true);
      // The write and replacement only ever contain encrypted bytes.
      temporary = File('${file.path}.${_randomUrl(16)}.tmp');
      await temporary.writeAsString(cipher, flush: true);
      await temporary.rename(file.path);
    } catch (_) {
      if (temporary != null) {
        try {
          await temporary.delete();
        } catch (_) {}
      }
      throw const DriveAuthException(DriveAuthCode.secureStorage);
    }
  }

  @override
  Future<void> clear() async {
    try {
      final file = await _file();
      if (await file.exists()) await file.delete();
    } catch (_) {
      throw const DriveAuthException(DriveAuthCode.secureStorage);
    }
  }
}

class _Connection {
  _Connection(this.account, this.refreshToken, [this.tokens]);
  final DriveAccount account;
  String? refreshToken;
  DriveTokens? tokens;
}

/// Auth state is explicitly staged, then committed by the library only after
/// confirming the actual account and safely provisioning the Drive root.
/// Neither setup nor this service sends notes, changes providers, or deletes Drive files.
class GoogleDriveAuth {
  GoogleDriveAuth({
    DriveAuthBackend? backend,
    DriveAuthStore? store,
    DriveIdentityLookup? identity,
    DateTime Function()? now,
  }) : _backend = backend ?? _nativeBackend(),
       _store = store ?? _SecureDriveStore(),
       _identity = identity ?? _lookupIdentity,
       _now = now ?? DateTime.now;

  final DriveAuthBackend _backend;
  final DriveAuthStore _store;
  final DriveIdentityLookup _identity;
  final DateTime Function() _now;
  Future<void> _tail = Future<void>.value();
  _Connection? _saved, _candidate;
  bool _loaded = false;

  Future<T> _serial<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<DriveAuthAvailability> availability() => _backend.availability();

  bool get supportsDesktopClientSecret =>
      _backend is DesktopDriveAuthBackend && _backend.supportsLocalSecret;

  /// Optional installed-client configuration, not a Google password or user token.
  /// Only available on the configured desktop provider; never returns the saved value.
  Future<void> saveDesktopClientSecret(String secret) => _serial(() async {
    final backend = _backend;
    if (backend is! DesktopDriveAuthBackend || !backend.supportsLocalSecret) {
      throw const DriveAuthException(DriveAuthCode.unavailable);
    }
    await backend.saveLocalSecret(secret);
  });

  Future<void> importDesktopClientConfiguration(String contents) => _serial(
    () async {
      final backend = _backend;
      if (backend is! DesktopDriveAuthBackend || !backend.supportsLocalSecret) {
        throw const DriveAuthException(DriveAuthCode.unavailable);
      }
      await backend.importLocalConfiguration(contents);
    },
  );

  Future<void> clearDesktopClientSecret() => _serial(() async {
    final backend = _backend;
    if (backend is DesktopDriveAuthBackend) await backend.clearLocalSecret();
  });

  Future<void> _load() async {
    if (_loaded) return;
    final value = await _store.read();
    if (value != null) {
      try {
        final data = jsonDecode(value);
        if (data is! Map<String, dynamic> || data['version'] != 1) {
          throw const FormatException();
        }
        final id = data['id'];
        final email = data['email'];
        final refresh = data['refreshToken'];
        if (id is! String ||
            id.isEmpty ||
            email is! String ||
            email.isEmpty ||
            (_backend.usesRefreshToken &&
                (refresh is! String || refresh.isEmpty))) {
          throw const FormatException();
        }
        _saved = _Connection(
          DriveAccount(id, email),
          _backend.usesRefreshToken ? refresh as String : null,
        );
      } catch (_) {
        throw const DriveAuthException(DriveAuthCode.secureStorage);
      }
    }
    _loaded = true;
  }

  Future<void> _write(_Connection connection) async {
    await _store.write(
      jsonEncode({
        'version': 1,
        'id': connection.account.id,
        'email': connection.account.email,
        if (_backend.usesRefreshToken) 'refreshToken': connection.refreshToken,
      }),
    );
  }

  Future<void> _requireAvailable() async {
    if (!(await availability()).available) {
      throw const DriveAuthException(DriveAuthCode.unavailable);
    }
  }

  Future<DriveAccount> _verify(DriveTokens tokens) async {
    if (tokens.accessToken.isEmpty ||
        tokens.scopes.length != 1 ||
        !tokens.scopes.contains(driveFileScope)) {
      throw const DriveAuthException(
        DriveAuthCode.insufficientScope,
        phase: DriveAuthPhase.tokenExchange,
      );
    }
    DriveAccount account;
    try {
      account = await _identity(tokens.accessToken);
    } on DriveAuthException catch (error) {
      throw error.inPhase(DriveAuthPhase.driveIdentity);
    } catch (_) {
      throw const DriveAuthException(
        DriveAuthCode.network,
        phase: DriveAuthPhase.driveIdentity,
      );
    }
    if (account.id.isEmpty || account.email.isEmpty) {
      throw const DriveAuthException(
        DriveAuthCode.invalidResponse,
        phase: DriveAuthPhase.driveIdentity,
      );
    }
    return account;
  }

  Future<DriveAccount?> connect({bool chooseAccount = false}) =>
      _serial(() async {
        await _requireAvailable();
        await _load();
        await _discardCandidate();
        final expected = chooseAccount ? null : _saved?.account;
        final result = await _backend.request(
          interactive: true,
          chooseAccount: chooseAccount || expected == null,
          email: expected?.email,
        );
        if (result == null) return null;
        final account = await _verify(result);
        if (expected != null && account.id != expected.id) {
          throw const DriveAuthException(DriveAuthCode.accountMismatch);
        }
        final refresh = !_backend.usesRefreshToken
            ? null
            : result.refreshToken ??
                  (_saved?.account.id == account.id
                      ? _saved?.refreshToken
                      : null);
        if (_backend.usesRefreshToken && (refresh == null || refresh.isEmpty)) {
          throw const DriveAuthException(DriveAuthCode.reauthRequired);
        }
        _candidate = _Connection(account, refresh, result);
        return account;
      });

  Future<String> accessToken({
    required String expectedAccountId,
    bool forceRefresh = false,
  }) => _serial(() async {
    await _requireAvailable();
    await _load();
    final connection = _candidate?.account.id == expectedAccountId
        ? _candidate
        : _saved?.account.id == expectedAccountId
        ? _saved
        : null;
    if (connection == null) {
      throw const DriveAuthException(DriveAuthCode.accountMismatch);
    }
    final cached = connection.tokens;
    if (!forceRefresh &&
        cached != null &&
        cached.expiresAt.isAfter(_now().add(const Duration(seconds: 45)))) {
      return cached.accessToken;
    }
    final next = await _backend.request(
      interactive: false,
      chooseAccount: false,
      email: connection.account.email,
      refreshToken: connection.refreshToken,
      previousAccessToken: forceRefresh ? cached?.accessToken : null,
    );
    if (next == null)
      throw const DriveAuthException(DriveAuthCode.reauthRequired);
    final account = await _verify(next);
    if (account.id != expectedAccountId) {
      throw const DriveAuthException(DriveAuthCode.accountMismatch);
    }
    if (_backend.usesRefreshToken &&
        next.refreshToken != null &&
        next.refreshToken != connection.refreshToken) {
      final updated = _Connection(account, next.refreshToken, next);
      if (identical(connection, _saved)) {
        await _write(updated);
        _saved = updated;
      } else {
        _candidate = updated;
      }
    } else {
      connection.tokens = next;
    }
    return next.accessToken;
  });

  Future<void> commitConnection(String expectedAccountId) => _serial(() async {
    final candidate = _candidate;
    if (candidate == null || candidate.account.id != expectedAccountId) {
      throw const DriveAuthException(DriveAuthCode.accountMismatch);
    }
    await _write(candidate);
    _saved = candidate;
    _candidate = null;
  });

  Future<void> _discardCandidate() async {
    final candidate = _candidate;
    _candidate = null;
    final token = candidate?.tokens?.accessToken;
    // Do not clear the committed account's still-valid token on a cancelled reauth.
    if (token != null && token != _saved?.tokens?.accessToken) {
      try {
        await _backend.clearCachedToken(token);
      } catch (_) {}
    }
  }

  Future<void> discardConnection() => _serial(_discardCandidate);

  /// Local disconnect. Project-wide Google revocation can affect other devices
  /// sharing this OAuth project, so intentionally do not revoke or delete Drive data.
  Future<void> disconnect() => _serial(() async {
    await _store.clear();
    await _discardCandidate();
    final token = _saved?.tokens?.accessToken;
    _saved = null;
    _loaded = true;
    if (token != null) {
      try {
        await _backend.clearCachedToken(token);
      } catch (_) {}
    }
  });
}

class _UnavailableBackend implements DriveAuthBackend {
  const _UnavailableBackend(this.reason);
  final DriveAuthAvailabilityReason reason;
  @override
  bool get usesRefreshToken => false;
  @override
  Future<DriveAuthAvailability> availability() async =>
      DriveAuthAvailability(reason);
  @override
  Future<DriveTokens?> request({
    required bool interactive,
    required bool chooseAccount,
    String? email,
    String? refreshToken,
    String? previousAccessToken,
  }) async => throw const DriveAuthException(DriveAuthCode.unavailable);
  @override
  Future<void> clearCachedToken(String accessToken) async {}
}

DriveAuthBackend _nativeBackend() {
  if (Platform.isAndroid) {
    if (!const bool.fromEnvironment('MANGO_GOOGLE_ANDROID_ENABLED')) {
      return const _UnavailableBackend(
        DriveAuthAvailabilityReason.notConfigured,
      );
    }
    return _AndroidBackend();
  }
  if (Platform.isWindows) {
    const clientId = String.fromEnvironment('MANGO_GOOGLE_DESKTOP_CLIENT_ID');
    if (clientId.isEmpty || !clientId.endsWith('.apps.googleusercontent.com')) {
      return const _UnavailableBackend(
        DriveAuthAvailabilityReason.notConfigured,
      );
    }
    return DesktopDriveAuthBackend(
      clientId: clientId,
      installedClientCredential: const String.fromEnvironment(
        'MANGO_GOOGLE_DESKTOP_CLIENT_SECRET',
      ),
      clientConfigStore: _SecureDriveStore('.google-drive-desktop-client.enc'),
    );
  }
  return const _UnavailableBackend(
    DriveAuthAvailabilityReason.unsupportedPlatform,
  );
}

class _AndroidBackend implements DriveAuthBackend {
  @override
  bool get usesRefreshToken => false;
  @override
  Future<DriveAuthAvailability> availability() async {
    // Refuse to authorize if the native package isolation and the Dart cloud
    // namespace disagree. A test flag must never connect a production DB/root.
    final qaProfile = await Native.tryCall('googleDriveQaProfile');
    if (qaProfile != const bool.fromEnvironment('MANGO_GOOGLE_DRIVE_QA')) {
      return const DriveAuthAvailability(
        DriveAuthAvailabilityReason.notConfigured,
      );
    }
    return DriveAuthAvailability(
      await Native.tryCall('googleDriveAvailability') == true
          ? DriveAuthAvailabilityReason.ready
          : DriveAuthAvailabilityReason.playServicesUnavailable,
    );
  }

  @override
  Future<DriveTokens?> request({
    required bool interactive,
    required bool chooseAccount,
    String? email,
    String? refreshToken,
    String? previousAccessToken,
  }) async {
    dynamic response;
    try {
      response = await Native.call('googleDriveAuthorize', {
        'interactive': interactive,
        'chooseAccount': chooseAccount,
        if (email != null) 'email': email,
        if (previousAccessToken != null)
          'previousAccessToken': previousAccessToken,
      }).timeout(Duration(seconds: interactive ? 180 : 20));
    } catch (_) {
      throw const DriveAuthException(DriveAuthCode.network);
    }
    if (response is! Map) {
      throw const DriveAuthException(DriveAuthCode.invalidResponse);
    }
    switch (response['status']) {
      case 'cancelled':
        return null;
      case 'reauth':
        throw const DriveAuthException(DriveAuthCode.reauthRequired);
      case 'unavailable':
        throw const DriveAuthException(DriveAuthCode.unavailable);
      case 'busy':
        throw const DriveAuthException(DriveAuthCode.busy);
      case 'ok':
        final token = response['accessToken'];
        final scopes = response['scopes'];
        if (token is! String ||
            scopes is! List ||
            scopes.any((s) => s is! String)) {
          throw const DriveAuthException(DriveAuthCode.invalidResponse);
        }
        // GMS owns the token's actual validity. Request it again at most every
        // five minutes, and clear the rejected cache entry on HTTP 401.
        return DriveTokens(
          accessToken: token,
          scopes: scopes.cast<String>().toSet(),
          expiresAt: DateTime.now().add(const Duration(minutes: 5)),
        );
      default:
        throw const DriveAuthException(DriveAuthCode.network);
    }
  }

  @override
  Future<void> clearCachedToken(String accessToken) async {
    await Native.tryCall('googleDriveClearToken', {
      'accessToken': accessToken,
    }).timeout(const Duration(seconds: 10), onTimeout: () => null);
  }
}

String _randomUrl(int bytes) {
  final random = Random.secure();
  return base64Url
      .encode(List.generate(bytes, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

/// Windows installed-app OAuth2. No embedded webview or Android loopback.
/// The installed-app client ID and distributed credential identify a public
/// OAuth client; the credential is extractable and must not be a confidential
/// web-server secret. PKCE and state remain mandatory. No user token is built in.
class DesktopDriveAuthBackend implements DriveAuthBackend {
  DesktopDriveAuthBackend({
    required this.clientId,
    String installedClientCredential = '',
    DriveHttp? http,
    DriveBrowser? browser,
    DriveAuthStore? clientConfigStore,
    Duration timeout = const Duration(minutes: 3),
  }) : _installedClientCredential = installedClientCredential.trim(),
       _http = http ?? _googleHttp,
       _browser = browser ?? ((url) => Native.openUrl(url.toString())),
       _clientConfigStore = clientConfigStore,
       _timeout = timeout;
  final String clientId;
  final String _installedClientCredential;
  final DriveHttp _http;
  final DriveBrowser _browser;
  final DriveAuthStore? _clientConfigStore;
  final Duration _timeout;

  /// A distributed credential takes precedence over stale developer-local
  /// configuration, even if the build credential is rejected by Google.
  bool get supportsLocalSecret =>
      _installedClientCredential.isEmpty && _clientConfigStore != null;

  Future<void> saveLocalSecret(String secret) async {
    final store = _clientConfigStore;
    if (store == null || !supportsLocalSecret)
      throw const DriveAuthException(DriveAuthCode.unavailable);
    final value = secret.trim();
    if (!RegExp(r'^[A-Za-z0-9._~-]{8,512}$').hasMatch(value)) {
      throw const DriveAuthException(
        DriveAuthCode.desktopClientSecret,
        phase: DriveAuthPhase.localClientConfig,
      );
    }
    await store.write(jsonEncode({'clientId': clientId, 'secret': value}));
  }

  /// Read Google's downloaded Desktop JSON in memory only. Do not copy its
  /// endpoints, store the document, or accept a different application's ID.
  Future<void> importLocalConfiguration(String contents) async {
    if (!supportsLocalSecret) {
      throw const DriveAuthException(DriveAuthCode.unavailable);
    }
    String value;
    try {
      if (contents.length > 32768) throw const FormatException();
      final data = jsonDecode(contents);
      if (data is! Map || data.containsKey('web'))
        throw const FormatException();
      final installed = data['installed'];
      if (installed is! Map ||
          installed['client_id'] != clientId ||
          installed['client_secret'] is! String)
        throw const FormatException();
      value = installed['client_secret'] as String;
    } catch (_) {
      throw const DriveAuthException(
        DriveAuthCode.desktopClientSecret,
        phase: DriveAuthPhase.localClientConfig,
      );
    }
    await saveLocalSecret(value);
  }

  Future<void> clearLocalSecret() async => _clientConfigStore?.clear();

  Future<String?> _readLocalSecret() async {
    try {
      final raw = await _clientConfigStore?.read();
      if (raw == null) return null;
      final config = jsonDecode(raw);
      if (config is! Map || config['clientId'] != clientId) return null;
      final value = config['secret'];
      if (value is! String ||
          !RegExp(r'^[A-Za-z0-9._~-]{8,512}$').hasMatch(value)) {
        throw const FormatException();
      }
      return value;
    } catch (_) {
      throw const DriveAuthException(
        DriveAuthCode.desktopClientSecret,
        phase: DriveAuthPhase.localClientConfig,
      );
    }
  }

  @override
  bool get usesRefreshToken => true;
  @override
  Future<DriveAuthAvailability> availability() async => DriveAuthAvailability(
    clientId.endsWith('.apps.googleusercontent.com')
        ? DriveAuthAvailabilityReason.ready
        : DriveAuthAvailabilityReason.notConfigured,
  );

  @override
  Future<DriveTokens?> request({
    required bool interactive,
    required bool chooseAccount,
    String? email,
    String? refreshToken,
    String? previousAccessToken,
  }) async {
    if (!(await availability()).available) {
      throw const DriveAuthException(DriveAuthCode.unavailable);
    }
    if (!interactive) {
      if (refreshToken == null || refreshToken.isEmpty || email == null) {
        throw const DriveAuthException(DriveAuthCode.reauthRequired);
      }
      return _exchange({
        'client_id': clientId,
        'grant_type': 'refresh_token',
        'refresh_token': refreshToken,
      }, refresh: true);
    }
    final verifier = _randomUrl(48);
    final challenge = base64Url
        .encode(sha256.convert(utf8.encode(verifier)).bytes)
        .replaceAll('=', '');
    final state = _randomUrl(32);
    HttpServer? server;
    StreamSubscription<HttpRequest>? subscription;
    var phase = DriveAuthPhase.loopback;
    try {
      server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
        shared: false,
      );
      final redirect = 'http://127.0.0.1:${server.port}/';
      final auth = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': clientId,
        'redirect_uri': redirect,
        'response_type': 'code',
        'scope': driveFileScope, 'access_type': 'offline',
        'state': state,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        // Explicit user action only; ask for consent to obtain a refresh token.
        'prompt': chooseAccount ? 'select_account consent' : 'consent',
        if (email != null && !chooseAccount) 'login_hint': email,
      });
      final received = Completer<({String? code, bool failed})>();
      subscription = server.listen((request) async {
        final p = request.uri.queryParametersAll;
        final valid =
            request.method == 'GET' &&
            request.uri.path == '/' &&
            request.headers.value(HttpHeaders.hostHeader) ==
                '127.0.0.1:${server!.port}' &&
            p['state']?.length == 1 &&
            p['state']!.single == state &&
            ((p['code']?.length == 1 &&
                    p['code']!.single.isNotEmpty &&
                    !p.containsKey('error')) ||
                (p['error']?.length == 1 && !p.containsKey('code')));
        request.response.headers.contentType = ContentType.html;
        request.response.headers.set('Cache-Control', 'no-store');
        request.response.headers.set('Referrer-Policy', 'no-referrer');
        request.response.headers.set(
          'Content-Security-Policy',
          "default-src 'none'",
        );
        request.response.statusCode = valid ? 200 : 400;
        request.response.write(
          valid
              ? '<!doctype html><meta charset="utf-8"><title>MANGOnotes</title>Authorization response received. Return to MANGOnotes to finish connecting.'
              : '<!doctype html><title>MANGOnotes</title>Invalid authorization response.',
        );
        try {
          await request.response.close();
        } catch (_) {}
        // An invalid/cross-site callback cannot consume the valid request/state.
        if (valid && !received.isCompleted) {
          if (p['error']?.single == 'access_denied') {
            received.complete((code: null, failed: false));
          } else if (p.containsKey('error')) {
            received.complete((code: null, failed: true));
          } else {
            received.complete((code: p['code']!.single, failed: false));
          }
        }
      });
      phase = DriveAuthPhase.browser;
      if (!await _browser(auth)) {
        throw const DriveAuthException(DriveAuthCode.unavailable);
      }
      phase = DriveAuthPhase.callback;
      final result = await received.future.timeout(_timeout);
      if (result.failed)
        throw const DriveAuthException(DriveAuthCode.invalidResponse);
      final code = result.code;
      if (code == null) return null;
      phase = DriveAuthPhase.tokenExchange;
      return await _exchange({
        'client_id': clientId,
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': redirect,
        'code_verifier': verifier,
      }, refresh: false);
    } on DriveAuthException catch (error) {
      throw error.inPhase(phase);
    } catch (_) {
      throw DriveAuthException(DriveAuthCode.network, phase: phase);
    } finally {
      await subscription?.cancel();
      await server?.close(force: true);
    }
  }

  Future<DriveTokens> _exchange(
    Map<String, String> fields, {
    required bool refresh,
  }) async {
    final String? clientCredential;
    if (_installedClientCredential.isNotEmpty) {
      if (!RegExp(r'^[A-Za-z0-9._~-]{8,512}$').hasMatch(
        _installedClientCredential,
      )) {
        throw const DriveAuthException(
          DriveAuthCode.desktopBuildConfig,
          phase: DriveAuthPhase.tokenExchange,
        );
      }
      clientCredential = _installedClientCredential;
    } else {
      clientCredential = await _readLocalSecret();
    }
    Map<String, dynamic> json;
    try {
      json = await _http(
        'POST',
        Uri.https('oauth2.googleapis.com', '/token'),
        {'Content-Type': 'application/x-www-form-urlencoded'},
        {
          ...fields,
          if (clientCredential != null) 'client_secret': clientCredential,
        },
      );
    } on DriveAuthException catch (error) {
      throw error.inPhase(DriveAuthPhase.tokenExchange);
    } catch (_) {
      throw const DriveAuthException(
        DriveAuthCode.network,
        phase: DriveAuthPhase.tokenExchange,
      );
    }
    final status = json['_mangoHttpStatus'] is int
        ? json['_mangoHttpStatus'] as int
        : null;
    final error = json['error'];
    if (error != null) {
      // Google Desktop clients may require client_secret even with valid PKCE.
      // Live HTTP 400 evidence: invalid_request, "client_secret is missing."
      // Match only the known exact subtype, never expose arbitrary response text.
      final description = json['error_description'];
      final missingSecret =
          error == 'invalid_request' &&
          description is String &&
          const {
            'client_secret is missing.',
            'client_secret is missing',
          }.contains(description.trim().toLowerCase());
      final reason = missingSecret
          ? DriveOAuthFailure.missingClientSecret
          : switch (error) {
              'invalid_client' => DriveOAuthFailure.invalidClient,
              'invalid_grant' => DriveOAuthFailure.invalidGrant,
              'invalid_request' => DriveOAuthFailure.invalidRequest,
              'unauthorized_client' => DriveOAuthFailure.unauthorizedClient,
              'invalid_scope' => DriveOAuthFailure.invalidScope,
              'access_denied' => DriveOAuthFailure.accessDenied,
              'unsupported_grant_type' =>
                DriveOAuthFailure.unsupportedGrantType,
              _ => DriveOAuthFailure.other,
            };
      throw DriveAuthException(
        error == 'invalid_grant'
            ? DriveAuthCode.reauthRequired
            : _installedClientCredential.isNotEmpty &&
                  (missingSecret || error == 'invalid_client')
            ? DriveAuthCode.desktopBuildConfig
            : supportsLocalSecret &&
                  (missingSecret || error == 'invalid_client')
            ? DriveAuthCode.desktopClientSecret
            : DriveAuthCode.invalidResponse,
        phase: DriveAuthPhase.tokenExchange,
        httpStatus: status,
        oauthFailure: reason,
      );
    }
    final access = json['access_token'];
    final expiration = json['expires_in'];
    final scope = json['scope'];
    final newRefresh = json['refresh_token'];
    if (access is! String ||
        access.isEmpty ||
        expiration is! num ||
        expiration <= 0 ||
        json['token_type']?.toString().toLowerCase() != 'bearer' ||
        (scope == null && !refresh) ||
        (scope != null && scope is! String) ||
        (newRefresh != null && (newRefresh is! String || newRefresh.isEmpty))) {
      throw DriveAuthException(
        DriveAuthCode.invalidResponse,
        phase: DriveAuthPhase.tokenExchange,
        httpStatus: status,
      );
    }
    return DriveTokens(
      accessToken: access,
      scopes: scope == null
          ? {driveFileScope}
          : (scope as String)
                .split(RegExp(r'\s+'))
                .where((s) => s.isNotEmpty)
                .toSet(),
      expiresAt: DateTime.now().add(
        Duration(seconds: expiration.toInt().clamp(1, 86400).toInt()),
      ),
      refreshToken: newRefresh as String?,
    );
  }

  @override
  Future<void> clearCachedToken(String accessToken) async {
    // Desktop bearer tokens are only held in memory; no project-wide revoke.
  }
}

Future<DriveAccount> _lookupIdentity(String token) async {
  final json = await _googleHttp(
    'GET',
    Uri.https('www.googleapis.com', '/drive/v3/about', {
      'fields': 'user(permissionId,emailAddress)',
    }),
    {'Authorization': 'Bearer $token'},
    null,
  );
  final user = json['user'];
  if (user is! Map ||
      user['permissionId'] is! String ||
      user['emailAddress'] is! String ||
      (user['permissionId'] as String).isEmpty ||
      (user['emailAddress'] as String).isEmpty) {
    throw const DriveAuthException(
      DriveAuthCode.invalidResponse,
      phase: DriveAuthPhase.driveIdentity,
    );
  }
  return DriveAccount(
    user['permissionId'] as String,
    user['emailAddress'] as String,
  );
}

Future<Map<String, dynamic>> _googleHttp(
  String method,
  Uri uri,
  Map<String, String> headers,
  Map<String, String>? form,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  final tokenEndpoint = uri.host == 'oauth2.googleapis.com';
  final phase = tokenEndpoint
      ? DriveAuthPhase.tokenExchange
      : DriveAuthPhase.driveIdentity;
  int? status;
  // Dedicated client for known Google HTTPS endpoints; never forward tokens to redirects.
  try {
    return await (() async {
      final request = await client
          .openUrl(method, uri)
          .timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      headers.forEach(request.headers.set);
      if (form != null)
        request.write(
          form.entries
              .map(
                (e) =>
                    '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
              )
              .join('&'),
        );
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      status = response.statusCode;
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 15))) {
        if (bytes.length + chunk.length > 65536) {
          throw DriveAuthException(
            DriveAuthCode.invalidResponse,
            phase: phase,
            httpStatus: status,
          );
        }
        bytes.addAll(chunk);
      }
      if (!tokenEndpoint && response.statusCode == 401) {
        throw DriveAuthException(
          DriveAuthCode.reauthRequired,
          phase: phase,
          httpStatus: status,
        );
      }
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        throw DriveAuthException(
          DriveAuthCode.invalidResponse,
          phase: phase,
          httpStatus: status,
        );
      }
      if (response.statusCode != 200 &&
          !(tokenEndpoint && decoded['error'] is String)) {
        throw DriveAuthException(
          DriveAuthCode.network,
          phase: phase,
          httpStatus: status,
        );
      }
      return {...decoded, '_mangoHttpStatus': status};
    })().timeout(const Duration(seconds: 25));
  } on DriveAuthException {
    rethrow;
  } on FormatException {
    throw DriveAuthException(
      DriveAuthCode.invalidResponse,
      phase: phase,
      httpStatus: status,
    );
  } catch (_) {
    throw DriveAuthException(
      DriveAuthCode.network,
      phase: phase,
      httpStatus: status,
    );
  } finally {
    client.close(force: true);
  }
}
