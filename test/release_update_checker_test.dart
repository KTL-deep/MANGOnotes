import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/release_update_checker.dart';

Map<String, dynamic> release(
  String tag, {
  bool draft = false,
  bool prerelease = false,
  String? html,
}) => {
  'tag_name': tag,
  'draft': draft,
  'prerelease': prerelease,
  'html_url':
      html ?? 'https://github.com/KTL-deep/MANGOnotes/releases/tag/$tag',
  'assets': [
    {'browser_download_url': 'https://untrusted.invalid/installer.exe'},
  ],
};
ReleaseHttpResponse jsonResponse(Object json, {int status = 200}) =>
    ReleaseHttpResponse(status, Stream.value(utf8.encode(jsonEncode(json))));

class FakeTransport implements ReleaseTransport {
  FakeTransport(this.response);
  final Future<ReleaseHttpResponse> Function() response;
  int closes = 0;
  final requests = <Uri>[];
  @override
  Future<ReleaseHttpResponse> get(Uri uri) {
    requests.add(uri);
    return response();
  }

  @override
  void close() => closes++;
}

class Fixture {
  final settings = <String, String>{};
  final requests = <FakeTransport>[];
  DateTime now = DateTime.utc(2026, 12, 29);
  Future<ReleaseHttpResponse> Function() response = () async =>
      jsonResponse(release('v1.13.0'));
  ReleaseUpdateChecker checker({
    String current = '1.12.6',
    Duration timeout = const Duration(seconds: 1),
    int cap = 65536,
    bool everyLaunch = false,
  }) => ReleaseUpdateChecker(
    currentVersion: current,
    readSetting: (key) async => settings[key],
    writeSetting: (key, value) async {
      settings[key] = value;
    },
    clock: () => now,
    timeout: timeout,
    maxBodyBytes: cap,
    everyLaunch: everyLaunch,
    transportFactory: () {
      final t = FakeTransport(response);
      requests.add(t);
      return t;
    },
  );
  void advance(int hours) => now = now.add(Duration(hours: hours));
  void assertClosed() {
    for (final t in requests) {
      expect(t.requests, [officialReleaseEndpoint]);
      expect(t.closes, 1);
    }
  }
}

void main() {
  test(
    'Every cold launch ignores old toggles/dismiss/throttle, checks exactly once',
    () async {
      final f = Fixture();
      f.settings[ReleaseUpdateChecker.enabledKey] = 'false';
      f.settings[ReleaseUpdateChecker.dismissedKey] = '1.13.0';
      f.settings[ReleaseUpdateChecker.lastCheckKey] = f.now
          .toUtc()
          .millisecondsSinceEpoch
          .toString();
      var c = f.checker(everyLaunch: true);
      await c.start();
      expect(c.notice?.version.toString(), '1.13.0');
      expect(f.requests, hasLength(1));
      await c.start();
      await c.check();
      expect(f.requests, hasLength(1));
      await c.dismiss();
      c.dispose();
      expect(f.settings[ReleaseUpdateChecker.dismissedKey], '1.13.0');
      c = f.checker(everyLaunch: true);
      await c.start();
      expect(c.notice, isNotNull);
      expect(f.requests, hasLength(2));
      c.dispose();
      f.assertClosed();
    },
  );

  test(
    'release notes remain bounded plain text and cannot replace canonical URL',
    () {
      final parsed = OfficialRelease.parse({
        ...release('v1.13.0'),
        'body':
            '# Changes\n- Fixed [note](https://bad.example)\n<script>alert(1)</script>\n' +
            ('x' * 300) +
            '\n' +
            List.filled(20, 'extra').join('\n'),
      })!;
      expect(parsed.notes.length, 8);
      expect(parsed.notes[1], 'Fixed note');
      expect(parsed.notes.join(' '), isNot(contains('https://bad.example')));
      expect(parsed.notes.join(' '), isNot(contains('<script>')));
      expect(parsed.notes.every((l) => l.length <= 180), true);
      expect(parsed.url.host, 'github.com');
    },
  );

  test('Strict stable SemVer, numeric ordering, both canonical tag forms', () {
    expect(
      StableReleaseVersion.parse(
        'v1.12.10',
      )!.compareTo(StableReleaseVersion.parse('1.12.9')!),
      greaterThan(0),
    );
    expect(StableReleaseVersion.parse('0.0.0').toString(), '0.0.0');
    for (final raw in [
      'v01.2.3',
      '1.2',
      '1.2.3-rc.1',
      '1.2.3+build',
      ' v1.2.3',
      '1.2.3\n',
      'v1.2.3/evil',
      'v1.2.3?x',
      '1.1000000000.1',
    ]) {
      expect(StableReleaseVersion.parse(raw), isNull, reason: raw);
    }
    expect(
      OfficialRelease.parse(release('v1.12.7'))!.url.toString(),
      'https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.12.7',
    );
    expect(
      OfficialRelease.parse(release('1.12.7'))!.url.toString(),
      'https://github.com/KTL-deep/MANGOnotes/releases/tag/1.12.7',
    );
    expect(
      OfficialRelease.parse(release('v1.12.7', html: 'https://evil.invalid/')),
      isNull,
    );
  });

  test(
    'Newer release, daily local attempt, persistent dismiss and newer version reappears',
    () async {
      final f = Fixture();
      var c = f.checker();
      await c.start();
      expect(c.automatic, true);
      expect(c.notice!.version.toString(), '1.13.0');
      expect(
        f.settings[ReleaseUpdateChecker.lastCheckKey],
        f.now.millisecondsSinceEpoch.toString(),
      );
      expect(f.requests, hasLength(1));
      await c.dismiss();
      expect(c.notice, isNull);
      expect(f.settings[ReleaseUpdateChecker.dismissedKey], '1.13.0');
      c.dispose();
      f.advance(23);
      c = f.checker();
      await c.start();
      expect(f.requests, hasLength(1));
      expect(c.notice, isNull);
      c.dispose();
      f.advance(1);
      c = f.checker();
      await c.start();
      expect(f.requests, hasLength(2));
      expect(c.notice, isNull);
      await c.check(manual: true);
      expect(c.manualResult!.status, ReleaseCheckStatus.updateAvailable);
      expect(c.manualResult!.release!.version.toString(), '1.13.0');
      c.dispose();
      f.advance(24);
      f.response = () async => jsonResponse(release('v1.13.1'));
      c = f.checker();
      await c.start();
      expect(c.notice!.version.toString(), '1.13.1');
      c.dispose();
      f.assertClosed();
    },
  );

  test(
    'Default-on toggle persists optout; manual bypass and enabling respects throttle',
    () async {
      final f = Fixture();
      f.settings[ReleaseUpdateChecker.enabledKey] = 'false';
      final c = f.checker();
      await c.start();
      expect(c.automatic, false);
      expect(f.requests, isEmpty);
      await c.check(manual: true);
      expect(c.manualResult!.status, ReleaseCheckStatus.updateAvailable);
      expect(f.requests, hasLength(1));
      expect(c.notice, isNull);
      await c.setAutomatic(true);
      expect(f.settings[ReleaseUpdateChecker.enabledKey], 'true');
      expect(f.requests, hasLength(1));
      f.advance(24);
      await c.check();
      expect(c.notice, isNotNull);
      await c.setAutomatic(false);
      expect(c.notice, isNull);
      expect(f.settings[ReleaseUpdateChecker.enabledKey], 'false');
      c.dispose();
      final reopened = f.checker();
      await reopened.start();
      expect(f.requests, hasLength(2));
      expect(reopened.automatic, false);
      reopened.dispose();
      f.assertClosed();
    },
  );

  for (final tag in ['v1.12.6', 'v1.12.5', 'v1.11.99']) {
    test('Current/older $tag never announces update', () async {
      final f = Fixture();
      f.response = () async => jsonResponse(release(tag));
      final c = f.checker();
      await c.start();
      expect(c.notice, isNull);
      await c.check(manual: true);
      expect(c.manualResult!.status, ReleaseCheckStatus.upToDate);
      expect(c.manualResult!.release, isNull);
      c.dispose();
      f.assertClosed();
    });
  }
  final invalid = <Object>[
    release('v1.12.7', draft: true),
    release('v1.12.7', prerelease: true),
    release('v1.12.7-beta'),
    release('v01.12.7'),
    release(
      'v1.12.7',
      html: 'http://github.com/KTL-deep/MANGOnotes/releases/tag/v1.12.7',
    ),
    release(
      'v1.12.7',
      html:
          'https://github.com.evil.invalid/KTL-deep/MANGOnotes/releases/tag/v1.12.7',
    ),
    release(
      'v1.12.7',
      html: 'https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.12.8',
    ),
    {'tag_name': 'v9.0.0'},
    ['malformed'],
  ];
  for (var i = 0; i < invalid.length; i++) {
    test(
      'Malformed/draft/prerelease/untrusted link $i fails quietly',
      () async {
        final f = Fixture();
        f.response = () async => jsonResponse(invalid[i]);
        final c = f.checker();
        await c.start();
        expect(c.notice, isNull);
        expect(c.manualResult, isNull);
        await c.check(manual: true);
        expect(c.manualResult!.status, ReleaseCheckStatus.unavailable);
        c.dispose();
        f.assertClosed();
      },
    );
  }
  test(
    'Invalid JSON, redirects/rate limit, cap including streaming, network failure and timeout',
    () async {
      final f = Fixture();
      f.settings[ReleaseUpdateChecker.enabledKey] = 'false';
      final c = f.checker(timeout: const Duration(milliseconds: 20), cap: 256);
      await c.start();
      final scenarios = <Future<ReleaseHttpResponse> Function()>[
        () async => ReleaseHttpResponse(200, Stream.value([0xff, 0xff])),
        () async => jsonResponse(release('v9.0.0'), status: 302),
        () async => jsonResponse(release('v9.0.0'), status: 403),
        () async =>
            ReleaseHttpResponse(200, Stream.value([]), contentLength: 257),
        () async => ReleaseHttpResponse(
          200,
          Stream.fromIterable([List.filled(200, 32), List.filled(57, 32)]),
        ),
        () async => throw StateError('offline'),
        () => Completer<ReleaseHttpResponse>().future,
      ];
      for (final response in scenarios) {
        f.response = response;
        await c.check(manual: true);
        expect(c.manualResult!.status, ReleaseCheckStatus.unavailable);
        expect(c.notice, isNull);
        expect(c.checking, false);
      }
      expect(f.requests, hasLength(scenarios.length));
      f.assertClosed();
      c.dispose();
    },
  );
  test(
    'Failed attempt also throttled, failed storage never starts network',
    () async {
      final f = Fixture();
      f.response = () async => throw StateError('offline');
      var c = f.checker();
      await c.start();
      c.dispose();
      c = f.checker();
      await c.start();
      expect(f.requests, hasLength(1));
      c.dispose();
      f.assertClosed();
      int calls = 0;
      final broken = ReleaseUpdateChecker(
        currentVersion: '1.12.6',
        readSetting: (_) async => null,
        writeSetting: (_, __) async => throw StateError('db unavailable'),
        transportFactory: () {
          calls++;
          return FakeTransport(() async => jsonResponse(release('v9.0.0')));
        },
      );
      await broken.start();
      expect(calls, 0);
      expect(broken.notice, isNull);
      await broken.check(manual: true);
      expect(broken.manualResult!.status, ReleaseCheckStatus.unavailable);
      broken.dispose();
    },
  );
  test(
    'Optout while HTTP underway prevents announcement; disposal prevents late UI',
    () async {
      final f = Fixture();
      var gate = Completer<ReleaseHttpResponse>();
      f.response = () => gate.future;
      final c = f.checker();
      final started = c.start();
      await Future<void>.delayed(Duration.zero);
      expect(c.checking, true);
      await c.setAutomatic(false);
      gate.complete(jsonResponse(release('v9.0.0')));
      await started;
      expect(c.notice, isNull);
      c.dispose();
      f.assertClosed();
      final second = Fixture();
      gate = Completer<ReleaseHttpResponse>();
      second.response = () => gate.future;
      final disposed = second.checker();
      int changes = 0;
      disposed.addListener(() => changes++);
      final pending = disposed.start();
      await Future<void>.delayed(Duration.zero);
      final before = changes;
      disposed.dispose();
      expect(second.requests.single.closes, 1);
      gate.complete(jsonResponse(release('v9.0.0')));
      await pending;
      expect(changes, before);
      expect(disposed.notice, isNull);
    },
  );
}
