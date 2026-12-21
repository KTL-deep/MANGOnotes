import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/webdav_diagnostics.dart';
import 'package:folio/data/webdav_probe.dart';
import 'package:folio/data/webdav_sessions.dart';
import 'package:folio/data/webdav_incremental.dart';

void main() {
  test('consecutive HEAD then GET keep one live socket, separated drafts do not', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final endpoint = Uri.parse('http://127.0.0.1:${server.port}/notes');
    final ports = <int>[];
    final methods = <String>[];
    server.listen((r) async {
      ports.add(r.connectionInfo!.remotePort);
      methods.add(r.method);
      r.response.headers.set('ETag', '"test"');
      r.response.contentLength = 0;
      await r.response.close();
    });
    final pool = DavSessions();
    addTearDown(() async { pool.dispose(); await server.close(force: true); });
    Future<void> request(String method, {required bool eligible, required bool reused,
        bool healthy = true}) async {
      final lease = pool.take(eligible: eligible, timeout: const Duration(seconds: 2));
      expect(lease.reusedClient, reused);
      try {
        final response = await (await lease.client.openUrl(method, endpoint)).close();
        expect(response.statusCode, 200);
        await response.drain<void>();
      } finally { lease.finish(healthy: healthy); }
    }
    await request('HEAD', eligible: true, reused: false);
    await request('HEAD', eligible: false, reused: false); // draft never touches saved pool
    await request('GET', eligible: true, reused: true, healthy: false);
    await request('HEAD', eligible: true, reused: false);
    expect(ports[0], ports[2]); // real TCP port, not merely client identity
    expect(ports[0], isNot(ports[1]));
    expect(ports[0], isNot(ports[3]));
    expect(methods, ['HEAD','HEAD','GET','HEAD']);
  });

  test('lifecycle/profile changes invalidate in-flight leases without aborting them', () async {
    final pool = DavSessions(idle: const Duration(milliseconds: 10));
    addTearDown(pool.dispose);
    DavSession take() => pool.take(eligible: true, timeout: const Duration(seconds: 2));
    final prior = take();
    pool.clear();
    prior.finish(healthy: true);
    final fresh = take();
    expect(fresh.reusedClient, false);
    fresh.finish(healthy: true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final expired = take();
    expect(expired.reusedClient, false);
    expired.finish(healthy: false);
  });

  test('a stalled GET open uses a fresh client once before sending auth', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final endpoint = Uri.parse('http://127.0.0.1:${server.port}/notes');
    final received = <String?>[];
    server.listen((r) async {
      received.add(r.headers.value('Authorization'));
      r.response.contentLength = 0;
      await r.response.close();
    });
    final pool = DavSessions();
    final openedWith = <HttpClient>[];
    late DavReadOpen operation;
    addTearDown(() async {
      operation.finish(healthy: false);
      pool.dispose();
      await server.close(force: true);
    });
    DavSession take({bool fresh = false}) => pool.take(
      eligible: true, fresh: fresh, timeout: const Duration(seconds: 2),
    );
    final d = WebDavDiagnostics()..enabled = true;
    final initial = take();
    operation = DavReadOpen(initial, d.start(DavFlow.sync, DavMode.v2),
      firstBudget: const Duration(milliseconds: 25),
      freshSession: () => take(fresh: true),
      open: (c, method, uri) {
        openedWith.add(c);
        if (openedWith.length == 1) return Completer<HttpClientRequest>().future;
        if (openedWith.length > 2) throw const SocketException('later');
        return c.openUrl(method, uri);
      },
    );
    final transport = DavTransport(initial.client, 'test-auth',
        endpoint, openRequest: operation.open);
    await transport.request('GET', endpoint);
    expect(received, ['test-auth']);
    expect(openedWith, hasLength(2));
    expect(identical(openedWith[0], openedWith[1]), false);
    await expectLater(Future.sync(() => openedWith[0].getUrl(endpoint)), throwsStateError);
    expect(d.report, contains('freshClientRetry'));
    await expectLater(transport.request('HEAD', endpoint), throwsA(isA<SocketException>()));
    expect(openedWith, hasLength(3)); // No third client or retry loop.
    expect(received, ['test-auth']);
  });

  test('never retries a write open, a rejected certificate, or background change', () async {
    final pool = DavSessions();
    addTearDown(pool.dispose);
    final uri = Uri.parse('https://example.test/notes');
    var issued = 0;
    for (final (method, error, foreground) in [
      ('PUT', const SocketException('disconnected'), true),
      ('HEAD', const HandshakeException('certificate'), true),
      ('GET', const SocketException('went away'), false),
    ]) {
      var opens = 0;
      DavSession take() => pool.take(eligible: true, timeout: const Duration(seconds: 2));
      final op = DavReadOpen(take(), null,
        freshSession: () { issued++; return take(); },
        retryStillAllowed: () => foreground,
        open: (_, _, _) async { opens++; throw error; },
      );
      try {
        await expectLater(op.open(method, uri, const Duration(seconds: 12)), throwsA(same(error)));
      } finally {
        op.finish(healthy: false);
      }
      expect(opens, 1);
    }
    expect(issued, 0);
  });

  test('probe never bypasses a proxy; failing lookup is recorded without private data', () async {
    final d = WebDavDiagnostics()..enabled = true;
    final uri = Uri.parse('https://private-name.example/private-account/notes');
    var count = 0;
    Future<List<InternetAddress>> lookup(String _) async {
      count++;
      throw const SocketException('private-secret');
    }
    await probeDavNetwork(uri, d.start(DavFlow.probe, DavMode.v2)!,
      proxyFor: (_) => 'PROXY proxy.invalid:80', lookup: lookup);
    expect(count, 0);
    expect(d.report, contains('proxySkipped'));
    await probeDavNetwork(uri, d.start(DavFlow.probe, DavMode.v2)!,
      proxyFor: (_) => 'DIRECT', lookup: lookup);
    expect(count, 1);
    expect(d.report, contains('dns'));
    expect(d.report, contains('socket'));
    expect(d.report, isNot(contains('private')));
  });

  test('probe reports TCP separately from a TLS timeout and sends no application data', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4,0);
    final seen = <Socket>[];
    final received = <int>[];
    final disconnected = Completer<void>();
    server.listen((s) {
      seen.add(s);
      s.listen(received.addAll, onError: (Object _) {}, onDone: () {
        if (!disconnected.isCompleted) disconnected.complete();
      });
    });
    addTearDown(() async { for(final s in seen) { s.destroy(); } await server.close(); });
    final d = WebDavDiagnostics()..enabled = true;
    final uri = Uri.parse('https://localhost:${server.port}/private-account');
    await probeDavNetwork(uri, d.start(DavFlow.probe, DavMode.v2)!,
        proxyFor: (_) => 'DIRECT', lookup: (_) async => [InternetAddress.loopbackIPv4],
        timeout: const Duration(milliseconds: 350));
    expect(d.report, matches(r'tcp4 \d+ms ok'));
    expect(d.report, matches(r'tls4 \d+ms timeout'));
    expect(d.report, isNot(contains('localhost')));
    expect(String.fromCharCodes(received), isNot(contains('/private-account')));
    await disconnected.future.timeout(const Duration(seconds: 4));
  });
}
