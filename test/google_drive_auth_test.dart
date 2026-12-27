import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/sync/google_drive_auth.dart';

class _Store implements DriveAuthStore {
  String? value;
  bool failWrite = false;
  int reads = 0, writes = 0;
  @override
  Future<String?> read() async {
    reads++;
    return value;
  }

  @override
  Future<void> write(String value) async {
    if (failWrite) throw const DriveAuthException(DriveAuthCode.secureStorage);
    writes++;
    this.value = value;
  }

  @override
  Future<void> clear() async {
    value = null;
  }
}

class _Backend implements DriveAuthBackend {
  _Backend({this.usesRefreshToken = true});
  @override
  final bool usesRefreshToken;
  DriveAuthAvailabilityReason reason = DriveAuthAvailabilityReason.ready;
  final requests =
      <
        ({
          bool interactive,
          bool chooseAccount,
          String? email,
          String? refresh,
          String? previous,
        })
      >[];
  final tokens = <DriveTokens?>[];
  final cleared = <String>[];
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
  }) async {
    requests.add((
      interactive: interactive,
      chooseAccount: chooseAccount,
      email: email,
      refresh: refreshToken,
      previous: previousAccessToken,
    ));
    return tokens.removeAt(0);
  }

  @override
  Future<void> clearCachedToken(String accessToken) async {
    cleared.add(accessToken);
  }
}

final initial = DateTime.utc(2026, 12, 27);
DriveTokens token(
  String access, {
  String? refresh,
  Set<String> scopes = const {driveFileScope},
  int minutes = 60,
}) => DriveTokens(
  accessToken: access,
  refreshToken: refresh,
  scopes: scopes,
  expiresAt: initial.add(Duration(minutes: minutes)),
);
Future<DriveAccount> identity(String access) async => access.startsWith('b')
    ? const DriveAccount('B', 'b@example.test')
    : const DriveAccount('A', 'a@example.test');

void main() {
  test(
    'Unconfigured feature does not touch secure store or request authorization',
    () async {
      final backend = _Backend()
        ..reason = DriveAuthAvailabilityReason.notConfigured;
      final store = _Store();
      final auth = GoogleDriveAuth(
        backend: backend,
        store: store,
        identity: identity,
      );
      expect((await auth.availability()).available, false);
      await expectLater(
        auth.connect(),
        throwsA(
          isA<DriveAuthException>().having(
            (e) => e.code,
            'code',
            DriveAuthCode.unavailable,
          ),
        ),
      );
      expect(store.reads, 0);
      expect(backend.requests, isEmpty);
    },
  );

  test(
    'Explicit staged connect stores nothing until commit; cancel switch preserves account',
    () async {
      final backend = _Backend()
        ..tokens.addAll([
          token('a1', refresh: 'refresh-a'),
          token('b1', refresh: 'refresh-b'),
        ]);
      final store = _Store();
      final auth = GoogleDriveAuth(
        backend: backend,
        store: store,
        identity: identity,
        now: () => initial,
      );
      final first = await auth.connect();
      expect(first?.id, 'A');
      expect(store.value, isNull);
      expect(backend.requests.single.chooseAccount, true);
      expect(await auth.accessToken(expectedAccountId: 'A'), 'a1');
      await auth.commitConnection('A');
      expect(jsonDecode(store.value!)['refreshToken'], 'refresh-a');
      expect(store.value, isNot(contains('a1')));
      final old = store.value;
      final second = await auth.connect(chooseAccount: true);
      expect(second?.id, 'B');
      expect(await auth.accessToken(expectedAccountId: 'B'), 'b1');
      expect(store.value, old);
      await auth.discardConnection();
      expect(backend.cleared, contains('b1'));
      expect(await auth.accessToken(expectedAccountId: 'A'), 'a1');
      await expectLater(
        auth.accessToken(expectedAccountId: 'B'),
        throwsA(isA<DriveAuthException>()),
      );
      expect(store.value, old);
    },
  );

  test(
    'Wrong Google account and broader/denied scopes are rejected before writes',
    () async {
      final store = _Store();
      final backend = _Backend()
        ..tokens.addAll([
          token('a1', refresh: 'refresh-a'),
          token('b2', refresh: 'refresh-b'),
          token(
            'a2',
            refresh: 'refresh-a',
            scopes: {driveFileScope, 'https://www.googleapis.com/auth/drive'},
          ),
          token('a3', refresh: 'refresh-a', scopes: {}),
          null,
        ]);
      final auth = GoogleDriveAuth(
        backend: backend,
        store: store,
        identity: identity,
        now: () => initial,
      );
      await auth.connect();
      await auth.commitConnection('A');
      final old = store.value;
      await expectLater(
        auth.connect(),
        throwsA(
          isA<DriveAuthException>().having(
            (e) => e.code,
            'code',
            DriveAuthCode.accountMismatch,
          ),
        ),
      );
      expect(backend.requests.last.email, 'a@example.test');
      for (var i = 0; i < 2; i++) {
        await expectLater(
          auth.connect(chooseAccount: true),
          throwsA(
            isA<DriveAuthException>().having(
              (e) => e.code,
              'code',
              DriveAuthCode.insufficientScope,
            ),
          ),
        );
      }
      expect(await auth.connect(chooseAccount: true), isNull);
      expect(store.value, old);
    },
  );

  test(
    'Desktop restore/expiry/forced renewal binds the same account and persists rotated refresh',
    () async {
      final store = _Store();
      final first = _Backend()
        ..tokens.add(token('a1', refresh: 'refresh-a', minutes: 1));
      final auth = GoogleDriveAuth(
        backend: first,
        store: store,
        identity: identity,
        now: () => initial,
      );
      await auth.connect();
      await auth.commitConnection('A');
      var time = initial;
      final backend = _Backend()
        ..tokens.addAll([
          token('a2', refresh: 'refresh-rotated', minutes: 2),
          token('a3', minutes: 3),
          token('b-other', minutes: 3),
        ]);
      final restored = GoogleDriveAuth(
        backend: backend,
        store: store,
        identity: identity,
        now: () => time,
      );
      expect(await restored.accessToken(expectedAccountId: 'A'), 'a2');
      expect(backend.requests.single.interactive, false);
      expect(backend.requests.single.email, 'a@example.test');
      expect(backend.requests.single.refresh, 'refresh-a');
      expect(jsonDecode(store.value!)['refreshToken'], 'refresh-rotated');
      expect(await restored.accessToken(expectedAccountId: 'A'), 'a2');
      time = initial.add(const Duration(minutes: 2));
      expect(await restored.accessToken(expectedAccountId: 'A'), 'a3');
      await expectLater(
        restored.accessToken(expectedAccountId: 'A', forceRefresh: true),
        throwsA(
          isA<DriveAuthException>().having(
            (e) => e.code,
            'code',
            DriveAuthCode.accountMismatch,
          ),
        ),
      );
      expect(backend.requests.last.previous, 'a3');
      expect(backend.requests.every((r) => !r.interactive), true);
    },
  );

  test(
    'Android restart only persists account, not refresh/access token; silent request bound',
    () async {
      final store = _Store();
      final backend = _Backend(usesRefreshToken: false)
        ..tokens.add(token('a1'));
      final auth = GoogleDriveAuth(
        backend: backend,
        store: store,
        identity: identity,
        now: () => initial,
      );
      await auth.connect();
      await auth.commitConnection('A');
      expect(jsonDecode(store.value!).containsKey('refreshToken'), false);
      expect(store.value, isNot(contains('a1')));
      final other = _Backend(usesRefreshToken: false)
        ..tokens.addAll([token('a2'), null]);
      final restored = GoogleDriveAuth(
        backend: other,
        store: store,
        identity: identity,
        now: () => initial,
      );
      expect(await restored.accessToken(expectedAccountId: 'A'), 'a2');
      expect(other.requests.single.email, 'a@example.test');
      expect(other.requests.single.interactive, false);
      await expectLater(
        restored.accessToken(expectedAccountId: 'A', forceRefresh: true),
        throwsA(
          isA<DriveAuthException>().having(
            (e) => e.code,
            'code',
            DriveAuthCode.reauthRequired,
          ),
        ),
      );
      await restored.disconnect();
      expect(store.value, isNull);
      expect(other.cleared, contains('a2'));
    },
  );

  test(
    'Failed secure write not committed; discard leaves prior durable binding',
    () async {
      final store = _Store();
      final backend = _Backend()
        ..tokens.addAll([
          token('a1', refresh: 'r-a'),
          token('b1', refresh: 'r-b'),
        ]);
      final auth = GoogleDriveAuth(
        backend: backend,
        store: store,
        identity: identity,
        now: () => initial,
      );
      await auth.connect();
      await auth.commitConnection('A');
      final before = store.value;
      await auth.connect(chooseAccount: true);
      store.failWrite = true;
      await expectLater(
        auth.commitConnection('B'),
        throwsA(isA<DriveAuthException>()),
      );
      await auth.discardConnection();
      expect(store.value, before);
      expect(await auth.accessToken(expectedAccountId: 'A'), 'a1');
    },
  );

  for (final credential in ['', 'synthetic-installed-client']) {
    test(
      'Desktop OAuth PKCE, loopback state/host and silent refresh (configured: ${credential.isNotEmpty})',
      () async {
        Uri? opened;
        Map<String, String>? exchange;
        int posts = 0, browsers = 0;
        final local = _Store()..value = 'corrupted stale local configuration';
        final backend = DesktopDriveAuthBackend(
          installedClientCredential: credential,
          clientConfigStore: credential.isEmpty ? null : local,
          clientId: '123-test.apps.googleusercontent.com',
          http: (method, uri, headers, form) async {
            expect(method, 'POST');
            expect(uri.toString(), 'https://oauth2.googleapis.com/token');
            expect(
              form!['client_secret'],
              credential.isEmpty ? null : credential,
            );
            expect(uri.query, isEmpty);
            exchange = form;
            posts++;
            return {
              'access_token': 'synthetic-access',
              'expires_in': 3600,
              'scope': driveFileScope,
              'token_type': 'Bearer',
              'refresh_token': 'synthetic-refresh',
            };
          },
          browser: (url) async {
            browsers++;
            opened = url;
            final query = url.queryParameters;
            expect(query.containsKey('client_secret'), false);
            if (credential.isNotEmpty) {
              expect(url.toString(), isNot(contains(credential)));
            }
            final redirect = Uri.parse(query['redirect_uri']!);
            expect(redirect.host, '127.0.0.1');
            expect(query['scope'], driveFileScope);
            expect(query['code_challenge_method'], 'S256');
            expect(query['prompt'], contains('select_account'));
            expect(query['state']!.length, greaterThan(32));
            final client = HttpClient();
            Future<int> callback(Map<String, String> p) async {
              final req = await client.getUrl(
                redirect.replace(queryParameters: p),
              );
              final response = await req.close();
              await response.drain<void>();
              return response.statusCode;
            }

            try {
              expect(await callback({'state': 'forged', 'code': 'forged'}), 400);
              expect(
                await callback({
                  'state': query['state']!,
                  'code': 'approved-code',
                }),
                200,
              );
            } finally {
              client.close(force: true);
            }
            return true;
          },
          timeout: const Duration(seconds: 3),
        );
        final result = await backend.request(
          interactive: true,
          chooseAccount: true,
        );
        expect(result?.refreshToken, 'synthetic-refresh');
        expect(exchange!['code'], 'approved-code');
        final challenge = base64Url
            .encode(
              sha256.convert(utf8.encode(exchange!['code_verifier']!)).bytes,
            )
            .replaceAll('=', '');
        expect(challenge, opened!.queryParameters['code_challenge']);
        expect(
          exchange!['redirect_uri'],
          opened!.queryParameters['redirect_uri'],
        );
        final refreshed = await backend.request(
          interactive: false,
          chooseAccount: false,
          email: 'a@example.test',
          refreshToken: 'synthetic-refresh',
        );
        expect(refreshed?.accessToken, 'synthetic-access');
        expect(exchange!['grant_type'], 'refresh_token');
        expect(exchange!['refresh_token'], 'synthetic-refresh');
        expect(posts, 2);
        expect(browsers, 1);
        expect(local.reads, 0);
        expect(backend.supportsLocalSecret, false);
      },
    );
  }

  test(
    'Desktop deny and invalid grant fail without token or account fallback',
    () async {
      int posts = 0;
      final backend = DesktopDriveAuthBackend(
        clientId: '123-test.apps.googleusercontent.com',
        http: (method, uri, headers, form) async {
          posts++;
          return {'error': 'invalid_grant'};
        },
        browser: (url) async {
          final redirect = Uri.parse(url.queryParameters['redirect_uri']!);
          final client = HttpClient();
          try {
            final req = await client.getUrl(
              redirect.replace(
                queryParameters: {
                  'state': url.queryParameters['state']!,
                  'error': 'access_denied',
                },
              ),
            );
            final response = await req.close();
            expect(response.statusCode, 200);
            await response.drain<void>();
          } finally {
            client.close(force: true);
          }
          return true;
        },
        timeout: const Duration(seconds: 3),
      );
      expect(
        await backend.request(interactive: true, chooseAccount: true),
        isNull,
      );
      expect(posts, 0);
      await expectLater(
        backend.request(
          interactive: false,
          chooseAccount: false,
          email: 'a@example.test',
          refreshToken: 'synthetic-refresh',
        ),
        throwsA(
          isA<DriveAuthException>().having(
            (e) => e.code,
            'code',
            DriveAuthCode.reauthRequired,
          ),
        ),
      );
      expect(posts, 1);
    },
  );
  test(
    'Desktop optional local client config only used after invalid_client, never embedded',
    () async {
      final localConfig = _Store();
      final requests = <Map<String, String>>[];
      final backend = DesktopDriveAuthBackend(
        clientId: '123-qa.apps.googleusercontent.com',
        clientConfigStore: localConfig,
        http: (method, uri, headers, form) async {
          expect(uri.toString(), 'https://oauth2.googleapis.com/token');
          requests.add(Map.of(form!));
          if (form['client_secret'] == null) return {'error': 'invalid_client'};
          return {
            'access_token': 'synthetic-access',
            'expires_in': 3600,
            'scope': driveFileScope,
            'token_type': 'Bearer',
          };
        },
        browser: (_) async =>
            throw StateError('Not allowed during silent refresh'),
      );
      final auth = GoogleDriveAuth(
        backend: backend,
        store: _Store(),
        identity: identity,
      );
      expect(auth.supportsDesktopClientSecret, true);
      Future<DriveTokens?> refresh() => backend.request(
        interactive: false,
        chooseAccount: false,
        email: 'a@example.test',
        refreshToken: 'synthetic-refresh',
      );
      await expectLater(
        refresh(),
        throwsA(
          isA<DriveAuthException>().having(
            (e) => e.code,
            'code',
            DriveAuthCode.desktopClientSecret,
          ),
        ),
      );
      expect(requests.single.containsKey('client_secret'), false);
      await expectLater(
        auth.saveDesktopClientSecret('bad\nvalue'),
        throwsA(isA<DriveAuthException>()),
      );
      expect(localConfig.value, isNull);
      await auth.saveDesktopClientSecret('synthetic-client-secret');
      expect(
        jsonDecode(localConfig.value!)['clientId'],
        '123-qa.apps.googleusercontent.com',
      );
      expect((await refresh())?.accessToken, 'synthetic-access');
      expect(requests.last['client_secret'], 'synthetic-client-secret');
      await auth.clearDesktopClientSecret();
      expect(localConfig.value, isNull);
      await expectLater(refresh(), throwsA(isA<DriveAuthException>()));
      expect(requests.last.containsKey('client_secret'), false);
    },
  );
  test(
    'Actual Google HTTP400 missing-client-secret subtype prompts secure local setup, unrelated errors stay redacted',
    () async {
      final localConfig = _Store();
      final pending = <Map<String, dynamic>>[
        {
          'error': 'invalid_request',
          'error_description': 'client_secret is missing.',
          '_mangoHttpStatus': 400,
        },
        {
          'error': 'invalid_request',
          'error_description':
              'unrelated secret or literal client_secret is missing. with token=PRIVATE',
          '_mangoHttpStatus': 400,
        },
        {
          'error': 'invalid_client',
          'error_description': 'do not expose PRIVATE',
          '_mangoHttpStatus': 401,
        },
        {
          'access_token': 'synthetic-access',
          'expires_in': 3600,
          'scope': driveFileScope,
          'token_type': 'Bearer',
        },
      ];
      final forms = <Map<String, String>>[];
      final backend = DesktopDriveAuthBackend(
        clientId: '123-qa.apps.googleusercontent.com',
        clientConfigStore: localConfig,
        http: (method, uri, headers, form) async {
          expect(uri.toString(), 'https://oauth2.googleapis.com/token');
          forms.add(Map.of(form!));
          return pending.removeAt(0);
        },
        browser: (_) async => throw StateError('No browser on refresh'),
      );
      final auth = GoogleDriveAuth(
        backend: backend,
        store: _Store(),
        identity: identity,
      );
      Future<DriveTokens?> refresh() => backend.request(
        interactive: false,
        chooseAccount: false,
        email: 'zero@example.test',
        refreshToken: 'synthetic-refresh',
      );
      await expectLater(
        refresh(),
        throwsA(
          isA<DriveAuthException>()
              .having((e) => e.code, 'code', DriveAuthCode.desktopClientSecret)
              .having(
                (e) => e.safeDiagnostic,
                'diagnostic',
                'tokenExchange · HTTP 400 · missingClientSecret',
              ),
        ),
      );
      expect(localConfig.value, isNull);
      await expectLater(
        refresh(),
        throwsA(
          isA<DriveAuthException>()
              .having((e) => e.code, 'code', DriveAuthCode.invalidResponse)
              .having(
                (e) => e.safeDiagnostic,
                'diagnostic',
                'tokenExchange · HTTP 400 · invalidRequest',
              )
              .having(
                (e) => e.toString().contains('PRIVATE'),
                'no raw response',
                false,
              ),
        ),
      );
      await expectLater(
        refresh(),
        throwsA(
          isA<DriveAuthException>()
              .having((e) => e.code, 'code', DriveAuthCode.desktopClientSecret)
              .having(
                (e) => e.safeDiagnostic,
                'diagnostic',
                'tokenExchange · HTTP 401 · invalidClient',
              ),
        ),
      );
      final json = jsonEncode({
        'installed': {
          'client_id': '123-qa.apps.googleusercontent.com',
          'client_secret': 'synthetic-client-secret',
          'token_uri': 'https://untrusted.example/should-not-be-used',
        },
      });
      await auth.importDesktopClientConfiguration(json);
      final persisted = jsonDecode(localConfig.value!);
      expect(persisted, {
        'clientId': '123-qa.apps.googleusercontent.com',
        'secret': 'synthetic-client-secret',
      });
      expect((await refresh())?.accessToken, 'synthetic-access');
      expect(forms.last['client_secret'], 'synthetic-client-secret');
      expect(
        forms.take(3).every((form) => !form.containsKey('client_secret')),
        true,
      );
    },
  );

  test('Rejected installed credential does not prompt or use local fallback', () async {
    final local = _Store()..value = 'stale local configuration';
    final backend = DesktopDriveAuthBackend(
      clientId: '123-qa.apps.googleusercontent.com',
      installedClientCredential: 'synthetic-build-credential',
      clientConfigStore: local,
      http: (method, uri, headers, form) async {
        expect(form!['client_secret'], 'synthetic-build-credential');
        return {
          'error': 'invalid_client',
          'error_description': 'synthetic-build-credential',
          '_mangoHttpStatus': 401,
        };
      },
    );
    final auth = GoogleDriveAuth(
      backend: backend,
      store: _Store(),
      identity: identity,
    );
    expect(auth.supportsDesktopClientSecret, false);
    await expectLater(
      backend.request(interactive: false, chooseAccount: false,
        email: 'a@example.test', refreshToken: 'synthetic-refresh'),
      throwsA(isA<DriveAuthException>()
        .having((e) => e.code, 'code', DriveAuthCode.desktopBuildConfig)
        .having((e) => e.requiresReauth, 'pauses automatic sync', true)
        .having((e) => e.safeDiagnostic, 'diagnostic',
          'tokenExchange · HTTP 401 · invalidClient')
        .having((e) => e.toString(), 'redacted',
          isNot(contains('synthetic-build-credential')))),
    );
    expect(local.reads, 0);
    await expectLater(
      auth.saveDesktopClientSecret('synthetic-fallback'),
      throwsA(isA<DriveAuthException>()),
    );
    expect(local.writes, 0);
  });

  test(
    'Import rejects wrong Desktop client, web client and malformed file without replacing config',
    () async {
      final store = _Store();
      final backend = DesktopDriveAuthBackend(
        clientId: '123-qa.apps.googleusercontent.com',
        clientConfigStore: store,
      );
      final auth = GoogleDriveAuth(
        backend: backend,
        store: _Store(),
        identity: identity,
      );
      await auth.saveDesktopClientSecret('synthetic-existing-secret');
      final before = store.value;
      for (final contents in [
        '{"installed":{"client_id":"OTHER","client_secret":"synthetic-wrong-secret"}}',
        '{"web":{"client_id":"123-qa.apps.googleusercontent.com","client_secret":"synthetic-web-secret"}}',
        '{}',
        'not JSON',
        List.filled(32769, 'x').join(),
      ]) {
        await expectLater(
          auth.importDesktopClientConfiguration(contents),
          throwsA(
            isA<DriveAuthException>().having(
              (e) => e.code,
              'code',
              DriveAuthCode.desktopClientSecret,
            ),
          ),
        );
        expect(store.value, before);
      }
    },
  );
}
