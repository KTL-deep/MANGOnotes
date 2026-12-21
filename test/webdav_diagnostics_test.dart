import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/webdav_diagnostics.dart';
import '../lib/data/webdav_incremental.dart';

void main() {
  test(
    'diagnostics is opt-in and disabled collection clears prior entries',
    () async {
      final diagnostics = WebDavDiagnostics();
      expect(diagnostics.start(DavFlow.check, DavMode.v2), isNull);
      diagnostics.enabled = true;
      final trace = diagnostics.start(DavFlow.check, DavMode.v2)!;
      final pending = Completer<void>();
      final waiting = trace.measure(
        DavStage.open,
        'HEAD',
        () => pending.future,
      );
      diagnostics.enabled = false;
      diagnostics.enabled = true;
      pending.complete();
      await waiting;
      expect(diagnostics.report, isEmpty);
    },
  );

  test('records timeout stage without leaking an exception message', () async {
    final diagnostics = WebDavDiagnostics()..enabled = true;
    final trace = diagnostics.start(DavFlow.check, DavMode.legacy)!;
    await expectLater(
      trace.measure(DavStage.headers, 'user-secret', () async {
        throw TimeoutException('contains an address or password');
      }),
      throwsA(isA<TimeoutException>()),
    );
    expect(diagnostics.report, contains('check legacy - headers'));
    expect(diagnostics.report, contains('timeout'));
    expect(diagnostics.report, isNot(contains('secret')));
    expect(diagnostics.report, isNot(contains('password')));
  });

  test(
    'repeated authenticated requests have stage timings without private fields',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await server.close(force: true);
      });
      final credential =
          'Basic ${base64Encode(utf8.encode('private-user:private-password'))}';
      var authorized = 0;
      server.listen((request) async {
        if (request.headers.value('Authorization') != credential) {
          request.response.statusCode = HttpStatus.unauthorized;
        } else {
          authorized++;
          request.response.write('private payload');
        }
        await request.response.close();
      });
      final endpoint = Uri.parse(
        'http://127.0.0.1:${server.port}/private-file',
      );
      final diag = WebDavDiagnostics()..enabled = true;
      final trace = diag.start(DavFlow.sync, DavMode.v2)!;
      final transport = DavTransport(
        client,
        credential,
        endpoint,
        trace: trace,
      );
      for (final method in ['HEAD', 'GET', 'GET']) {
        await transport.request(method, endpoint);
      }
      expect(authorized, 3);
      expect(diag.report.split('\n'), hasLength(9));
      expect(diag.report, contains('sync v2 HEAD headers'));
      expect(diag.report, contains('HTTP 200'));
      expect(diag.report, contains('sync v2 GET body'));
      expect(diag.report, isNot(contains('private')));
    },
  );

  test('ring buffer is bounded', () async {
    final diag = WebDavDiagnostics()..enabled = true;
    final run = diag.start(DavFlow.sync, DavMode.v2)!;
    for (var i = 0; i < 100; i++) {
      await run.measure(DavStage.open, 'GET', () async {});
    }
    expect(diag.report.split('\n'), hasLength(80));
  });
}
