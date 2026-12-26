import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor/link_title_lookup.dart';

final public4 = InternetAddress('93.184.216.34');
final public6 = InternetAddress('2606:4700:4700::1111');

LinkTitleResponse response(
  String html, {
  int status = 200,
  String? type = 'text/html',
  String? charset,
  String? compression,
  String? location,
  void Function()? onClose,
}) => LinkTitleResponse(
  statusCode: status,
  mediaType: type,
  charset: charset,
  contentEncoding: compression,
  location: location,
  body: Stream.value(utf8.encode(html)),
  close: onClose ?? () {},
);

void main() {
  test(
    'reads HTML title, not OG or body, and retains exact public URL path',
    () async {
      final resolved = <String>[];
      final requests = <Uri>[];
      var closed = 0;
      final service = LinkTitleLookup(
        resolve: (host) async {
          resolved.add(host);
          return [public6, public4];
        },
        request: (uri, ip, remaining) async {
          requests.add(uri);
          expect(ip, public4);
          expect(remaining, greaterThan(Duration.zero));
          return response(
            '<meta property="og:title" content="Wrong">'
            '<title>  Mango &amp; &#x1F96D; &nbsp; заметки\n&#169;  </title>'
            '<body><title>Wrong again</title>',
            onClose: () => closed++,
          );
        },
      );
      expect(
        await service.lookup('https://public.example/path?q=1#fragment'),
        'Mango & 🥭 заметки ©',
      );
      expect(resolved, ['public.example']);
      expect(requests, [Uri.parse('https://public.example/path?q=1')]);
      expect(closed, 1);
    },
  );

  test(
    'title parser ignores comments, attributes, scripts and nested inert HTML',
    () {
      expect(
        LinkTitleLookup.parseTitle(
          '<!-- <title>Comment</title> -->'
          '<meta content="<title>Attribute</title>">'
          '<script>const text = "<title>Script</title>"</script>'
          '<style>fake: "<title>Style</title>"</style>'
          '<template><template><title>Nested</title></template>'
          '<title>Template</title></template><svg><title>SVG</title></svg>'
          '<TITLE lang="ru">Реальное &laquo;название&raquo;</TiTlE >',
        ),
        'Реальное «название»',
      );
      expect(
        LinkTitleLookup.parseTitle('<body><title>Not the page title</title>'),
        isNull,
      );
      expect(
        LinkTitleLookup.parseTitle('<meta property="og:title" content="OG">'),
        isNull,
      );
      expect(LinkTitleLookup.parseTitle('<title>Incomplete'), isNull);
      expect(
        LinkTitleLookup.parseTitle('<title>&nbsp; &#x110000; &#55296;</title>'),
        isNull,
      );
      expect(
        LinkTitleLookup.parseTitle('<title>one &amp;lt; two</title>'),
        'one &lt; two',
      );
      expect(
        LinkTitleLookup.parseTitle('<title>A\u202eB\u200b C</title>'),
        'AB C',
      );
      expect(
        LinkTitleLookup.parseTitle('<title>👩‍💻  A\fB</title>'),
        '👩‍💻 A B',
      );
      expect(
        LinkTitleLookup.parseTitle(
          '<title>${List.filled(200, '🥭').join()}</title>',
        )!.runes.length,
        180,
      );
    },
  );

  test(
    'invalid schemes, credentials, local names and nonstandard ports never resolve',
    () async {
      final service = LinkTitleLookup(
        resolve: (_) async => fail('DNS should not be called'),
        request: (_, _, _) async => fail('request not permitted'),
      );
      for (final url in [
        'example.com',
        'www.example.org',
        'ftp://public.example/a',
        'file:///etc/passwd',
        'javascript:alert(1)',
        'folio://note/123',
        'https://alice:secret@public.example/',
        'https://@public.example/',
        'https://public.example/?access_token=secret',
        'https://public.example/?API_KEY=secret',
        'https://public.example/?%74oken=secret',
        'https://public.example/?X-Amz-Signature=secret',
        'https://localhost/',
        'https://localhost./',
        'https://router/',
        'http://printer.local/',
        'http://metadata.google.internal/',
        'http://public.example:8080',
        'https://public.example:80',
        'http://public.example/white space',
        'http://public.example\\@other.example',
        'http://public.example/\npath',
        'http://127.0.0.1/',
        'http://[::1]/',
        'http://[::ffff:127.0.0.1]/',
        'https://169.254.169.254/latest/meta-data/',
        'https://168.63.129.16/',
        'http://2130706433/',
      ]) {
        expect(await service.lookup(url), isNull, reason: url);
      }
    },
  );

  test('private, metadata, reserved and IPv6 transition ranges are denied', () {
    for (final address in [
      '0.1.2.3',
      '10.0.0.1',
      '100.64.0.1',
      '100.100.100.200',
      '127.1.2.3',
      '169.254.1.1',
      '172.16.0.1',
      '172.31.255.255',
      '192.0.0.9',
      '192.0.2.1',
      '192.88.99.1',
      '192.168.1.1',
      '198.18.0.1',
      '198.19.255.255',
      '198.51.100.1',
      '203.0.113.1',
      '224.0.0.1',
      '240.0.0.1',
      '255.255.255.255',
      '168.63.129.16',
      '::',
      '::1',
      '::ffff:8.8.8.8',
      '64:ff9b::a9fe:a9fe',
      'fc00::1',
      'fd00:ec2::254',
      'fe80::1',
      'ff02::1',
      '2001::1',
      '2001:2::1',
      '2001:db8::1',
      '2002:7f00:1::1',
      '3fff::1',
    ]) {
      expect(
        LinkTitleLookup.isPublicAddress(InternetAddress(address)),
        false,
        reason: address,
      );
    }
    for (final address in [
      '8.8.8.8',
      '93.184.216.34',
      '172.15.0.1',
      '172.32.0.1',
      '100.63.255.255',
      '100.128.0.1',
      '2001:4860::8888',
      '2606:4700:4700::1111',
    ]) {
      expect(
        LinkTitleLookup.isPublicAddress(InternetAddress(address)),
        true,
        reason: address,
      );
    }
  });

  test(
    'mixed DNS and private redirects are rejected before connecting',
    () async {
      var attempts = 0;
      final mixed = LinkTitleLookup(
        resolve: (_) async => [public4, InternetAddress('192.168.1.5')],
        request: (_, _, _) async {
          attempts++;
          return response('<title>Leak</title>');
        },
      );
      expect(await mixed.lookup('https://public.example/'), isNull);
      expect(attempts, 0);
      for (final target in [
        'http://public.example/downgrade',
        'https://user@public.example/path',
        'https://public.example/path?password=secret',
        'https://@public.example/path',
        '//@public.example/path',
        'https://public.example/${List.filled(4100, 'a').join()}',
        'https://169.254.169.254/latest/meta-data/',
        'https://[::ffff:127.0.0.1]/',
        'file:///etc/passwd',
        'https://public.example:8443/path',
        'https://internal.example/path',
      ]) {
        final requests = <Uri>[];
        var closed = 0;
        final service = LinkTitleLookup(
          resolve: (host) async => host == 'internal.example'
              ? [InternetAddress('10.0.0.1')]
              : [public4],
          request: (uri, _, _) async {
            requests.add(uri);
            return response(
              '',
              status: 302,
              location: target,
              onClose: () => closed++,
            );
          },
        );
        expect(
          await service.lookup('https://public.example/start'),
          isNull,
          reason: target,
        );
        expect(requests, [
          Uri.parse('https://public.example/start'),
        ], reason: target);
        expect(closed, 1);
      }
    },
  );

  test(
    'each allowed redirect is independently resolved and pinned, bounded and closed',
    () async {
      final hosts = <String>[];
      final pairs = <(String, String)>[];
      var closed = 0;
      final service = LinkTitleLookup(
        resolve: (host) async {
          hosts.add(host);
          return [host == 'next.example' ? public6 : public4];
        },
        request: (uri, address, _) async {
          pairs.add((uri.toString(), address.address));
          return uri.host == 'public.example'
              ? response(
                  '',
                  status: 302,
                  location: 'https://next.example/landing',
                  onClose: () => closed++,
                )
              : response(
                  '<title>Redirect title</title>',
                  onClose: () => closed++,
                );
        },
      );
      expect(
        await service.lookup('http://public.example/start'),
        'Redirect title',
      );
      expect(hosts, ['public.example', 'next.example']);
      expect(pairs, [
        ('http://public.example/start', public4.address),
        ('https://next.example/landing', public6.address),
      ]);
      expect(closed, 2);

      var requests = 0;
      final loop = LinkTitleLookup(
        resolve: (_) async => [public4],
        request: (uri, _, _) async {
          requests++;
          return response('', status: 301, location: '/start');
        },
      );
      expect(await loop.lookup('https://public.example/start'), isNull);
      expect(requests, 1);

      requests = 0;
      final chain = LinkTitleLookup(
        resolve: (_) async => [public4],
        maxRedirects: 2,
        request: (_, _, _) async {
          requests++;
          return response('', status: 302, location: '/$requests');
        },
      );
      expect(await chain.lookup('https://public.example/start'), isNull);
      expect(requests, 3);
    },
  );

  test(
    'same hostname redirect is resolved again; DNS rebinding is rejected',
    () async {
      var dns = 0, requests = 0;
      final service = LinkTitleLookup(
        resolve: (_) async =>
            ++dns == 1 ? [public4] : [InternetAddress('127.0.0.1')],
        request: (_, _, _) async {
          requests++;
          return response('', status: 302, location: '/next');
        },
      );
      expect(await service.lookup('https://public.example/start'), isNull);
      expect(dns, 2);
      expect(requests, 1);
    },
  );

  test(
    'wrong media type, response errors, compression and unknown encoding fall back',
    () async {
      for (final result in [
        response('<title>PDF</title>', type: 'application/pdf'),
        response('<title>No type</title>', type: null),
        response('<title>Unauthorized</title>', status: 401),
        response('<title>Zip bomb</title>', compression: 'gzip'),
        response('<title>Not UTF-8</title>', charset: 'unknown-encoding'),
        response('<body><title>Body only</title></body>'),
      ]) {
        final service = LinkTitleLookup(
          resolve: (_) async => [public4],
          request: (_, _, _) async => result,
        );
        expect(await service.lookup('https://public.example'), isNull);
      }
    },
  );

  test(
    'response cap and early completion across split UTF-8/title closing tags',
    () async {
      final stream = StreamController<List<int>>();
      var closed = false, cancelled = false;
      stream.onCancel = () {
        cancelled = true;
      };
      final service = LinkTitleLookup(
        resolve: (_) async => [public4],
        request: (_, _, _) async => LinkTitleResponse(
          statusCode: 200,
          mediaType: 'text/html',
          body: stream.stream,
          close: () {
            closed = true;
          },
        ),
        timeout: const Duration(milliseconds: 100),
      );
      final lookup = service.lookup('https://public.example/');
      final data = utf8.encode('<TITLE>🥭 Mango</TITLE >');
      stream.add(data.sublist(0, 9));
      stream.add(data.sublist(9, data.length - 2));
      stream.add(data.sublist(data.length - 2));
      // The page never closes. A complete title is enough.
      expect(await lookup, '🥭 Mango');
      expect(closed, true);
      expect(cancelled, true);
      await stream.close();

      final capped = LinkTitleLookup(
        maxBytes: 64,
        resolve: (_) async => [public4],
        request: (_, _, _) async =>
            response('${List.filled(64, 'x').join()}<title>Beyond cap</title>'),
      );
      expect(await capped.lookup('https://public.example/'), isNull);
    },
  );

  test(
    'total deadline covers DNS, request and body; late response is closed',
    () async {
      final neverDns = Completer<List<InternetAddress>>();
      final lateResponse = Completer<LinkTitleResponse>();
      var requests = 0, lateClosed = false;
      const timeout = Duration(milliseconds: 30);
      expect(
        await LinkTitleLookup(
          timeout: timeout,
          resolve: (_) => neverDns.future,
          request: (_, _, _) async {
            requests++;
            return response('');
          },
        ).lookup('https://public.example/'),
        isNull,
      );
      expect(requests, 0);

      expect(
        await LinkTitleLookup(
          timeout: timeout,
          resolve: (_) async => [public4],
          request: (_, _, _) => lateResponse.future,
        ).lookup('https://public.example/'),
        isNull,
      );
      lateResponse.complete(
        response('<title>Late</title>', onClose: () => lateClosed = true),
      );
      await Future<void>.delayed(Duration.zero);
      expect(lateClosed, true);

      final drip = StreamController<List<int>>();
      var closed = false;
      final timer = Timer.periodic(
        const Duration(milliseconds: 8),
        (_) => drip.add([65]),
      );
      final lookup = LinkTitleLookup(
        timeout: timeout,
        resolve: (_) async => [public4],
        request: (_, _, _) async => LinkTitleResponse(
          statusCode: 200,
          mediaType: 'text/html',
          body: drip.stream,
          close: () {
            closed = true;
            timer.cancel();
          },
        ),
      ).lookup('https://public.example/');
      expect(await lookup, isNull);
      expect(closed, true);
      await drip.close();
    },
  );
}
