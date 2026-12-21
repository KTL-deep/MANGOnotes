import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/webdav_diagnostics.dart';
import 'package:folio/data/webdav_sessions.dart';
import 'package:folio/library.dart';
import 'package:folio/platform.dart';

import 'webdav_settings_test.dart' show button, panel, tap;

class _Headers implements HttpHeaders {
  final values = <String, String>{};
  @override
  String? value(String name) => values[name.toLowerCase()];
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value.toString();
  }
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Reply extends Stream<List<int>> implements HttpClientResponse {
  @override
  final headers = _Headers()..set('ETag', '"ok"');
  @override
  final int statusCode = 200;
  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
      {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
    const Stream<List<int>>.empty().listen(onData,
      onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Request implements HttpClientRequest {
  _Request(this.sent);
  final void Function(String?) sent;
  @override
  final headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  Future<HttpClientResponse> close() async {
    expect(followRedirects, false);
    sent(headers.value('Authorization'));
    return _Reply();
  }
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Client implements HttpClient {
  _Client(this.unreachable, this.sent);
  final bool unreachable;
  final void Function(String?) sent;
  bool closed = false;
  int openings = 0;
  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    expect(closed, false);
    openings++;
    expect(method, 'HEAD');
    expect(url.scheme, 'https');
    if (unreachable) throw const SocketException('private endpoint error');
    return _Request(sent);
  }
  @override
  void close({bool force = false}) => closed = true;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  testWidgets('Android draft check retries read-only without saving or pooling', (tester) async {
    final clients = <_Client>[];
    final sent = <String?>[];
    final lib = Library(androidDav: true, davSessions: DavSessions(newClient: () {
      final client = _Client(clients.length.isEven, sent.add);
      clients.add(client);
      return client;
    }));
    try {
      await tester.pumpWidget(panel(lib));
      await tester.enterText(button('webdav-url-input'), 'https://draft.example/dav/sync-v2.folio');
      await tester.enterText(button('webdav-user-input'), 'draft');
      await tester.enterText(button('webdav-password-input'), 'draft-secret');
      await tester.pumpAndSettle();
      await tap(tester, button('webdav-diagnostics'));
      expect(find.text('Android WebDAV R3'), findsOneWidget);
      await tap(tester, button('webdav-test-btn'));
      expect(find.textContaining('Connected ('), findsOneWidget);
      expect(lib.hasWebDavConfig, false);
      expect(lib.lastSyncedAt, isNull);
      await tap(tester, button('webdav-test-btn'));
      expect(clients, hasLength(4));
      expect(clients.every((c) => c.closed && c.openings == 1), true);
      expect(sent, List.filled(2, 'Basic ${base64Encode(utf8.encode('draft:draft-secret'))}'));
      expect(lib.webDavDiagnostics.labeledReport, startsWith('Android WebDAV R3\n'));
      expect('freshClientRetry'.allMatches(lib.webDavDiagnostics.report), hasLength(2));
      expect(lib.webDavDiagnostics.report, isNot(contains('draft')));
    } finally {
      lib.dispose();
    }
  });

  testWidgets('a changed draft uses an isolated pool; a normalized saved endpoint may reuse', (tester) async {
    final clients = <_Client>[];
    final passed = <String?>[];
    final lib = Library(androidDav: true, davSessions: DavSessions(newClient: () {
      final client = _Client(clients.length == 1, passed.add);
      clients.add(client);
      return client;
    }))
      ..webDavUrl = ' https://saved.example/dav/sync-v2.folio '
      ..webDavUser = 'saved'
      ..webDavPassword = 'saved-secret';
    try {
      await tester.pumpWidget(panel(lib));
      await tap(tester, button('webdav-test-btn'));
      await tester.enterText(button('webdav-url-input'), 'https://draft.example/dav/sync-v2.folio');
      await tester.pumpAndSettle();
      await tap(tester, button('webdav-test-btn'));
      await tester.enterText(button('webdav-url-input'), 'https://saved.example/dav/sync-v2.folio');
      await tester.pumpAndSettle();
      await tap(tester, button('webdav-test-btn'));
      expect(clients.map((c) => c.openings), [2, 1, 1]);
      expect(clients[0].closed, false);
      expect(clients[1].closed && clients[2].closed, true);
      expect(passed, hasLength(3));
      expect(lib.webDavUrl, ' https://saved.example/dav/sync-v2.folio ');
      expect(lib.webDavUser, 'saved');
      expect(lib.webDavPassword, 'saved-secret');
    } finally {
      lib.dispose();
    }
  });

  test('native comparator receives only exact HTTPS origin, never user info, path or query', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockDecodedMessageHandler<String>(Native.channel, (data) async {
      final op = jsonDecode(data!) as Map;
      expect(op, {
        'method': 'probeDavHttps',
        'args': {'origin': 'https://127.0.0.1:39741'},
      });
      return '{"value":{"outcome":"ok","elapsedMs":37,"status":401}}';
    });
    addTearDown(() => messenger.setMockDecodedMessageHandler(Native.channel, null));
    final lib = Library(androidDav: true);
    addTearDown(lib.dispose);
    lib.webDavDiagnostics.enabled = true;
    await lib.probeWebDavNetwork(
      'https://user:pass@127.0.0.1:39741/account/sync-v2.folio?session=private',
    );
    expect(lib.webDavDiagnostics.report, contains('nativeHttps 37ms HTTP 401'));
    expect(lib.webDavDiagnostics.report, isNot(contains('private')));
  });

  test('native diagnostic log only includes allow-listed outcomes and status', () {
    final d = WebDavDiagnostics()..enabled = true;
    final run = d.start(DavFlow.probe, DavMode.v2)!;
    run.nativeHttps('secret-url', 50, null);
    run.nativeHttps('ok', 3, 39999);
    expect(d.report, isNot(contains('secret')));
    expect(d.report, isNot(contains('39999')));
    expect('unavailable'.allMatches(d.report), hasLength(2));
  });
}
