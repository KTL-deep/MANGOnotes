import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

final officialReleaseEndpoint = Uri.https(
  'api.github.com',
  '/repos/KTL-deep/MANGOnotes/releases/latest',
);

/// Stable three-part semantic versions only, with bounded numeric components.
/// No prereleases, build metadata, whitespace, path characters or leading zeroes.
class StableReleaseVersion implements Comparable<StableReleaseVersion> {
  const StableReleaseVersion(this.major, this.minor, this.patch);
  final int major, minor, patch;
  static final _pattern = RegExp(
    r'^v?(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$',
  );
  static StableReleaseVersion? parse(String raw) {
    final match = _pattern.firstMatch(raw);
    if (match == null || match.end != raw.length) return null;
    return StableReleaseVersion(
      int.parse(match[1]!),
      int.parse(match[2]!),
      int.parse(match[3]!),
    );
  }

  @override
  int compareTo(StableReleaseVersion other) {
    final a = major.compareTo(other.major);
    if (a != 0) return a;
    final b = minor.compareTo(other.minor);
    return b != 0 ? b : patch.compareTo(other.patch);
  }

  @override
  String toString() => '$major.$minor.$patch';
}

class OfficialRelease {
  const OfficialRelease._(this.version, this.url, this.notes);
  final StableReleaseVersion version;
  final Uri url;
  final List<String> notes;

  static List<String> _plainNotes(Object? raw) {
    if (raw is! String || raw.length > 64 * 1024) return const [];
    final lines = <String>[];
    var fenced = false;
    for (final source in raw.split(RegExp(r'\r?\n'))) {
      if (source.trimLeft().startsWith('```') ||
          source.trimLeft().startsWith('~~~')) {
        fenced = !fenced;
        continue;
      }
      if (fenced) continue;
      var line = source
          .replaceAll(
            RegExp(r'[\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069]'),
            ' ',
          )
          .replaceAll(RegExp(r'<[^>]*>'), '')
          .replaceAllMapped(
            RegExp(r'!?\[([^\]]*)\]\([^)]*\)'),
            (m) => m[1] ?? '',
          )
          .replaceAll(RegExp(r'https?://\S+', caseSensitive: false), '')
          .replaceFirst(RegExp(r'^\s*(?:#{1,6}\s+|[-*+]\s+|\d+[.)]\s+)'), '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (line.isEmpty || RegExp(r'^[-*_=` ]+$').hasMatch(line)) continue;
      if (line.length > 180) {
        final short = StringBuffer();
        for (final rune in line.runes) {
          if (short.length + (rune > 0xffff ? 2 : 1) > 175) break;
          short.writeCharCode(rune);
        }
        line = '$short\u2026';
      }
      lines.add(line);
      if (lines.length >= 8) break;
    }
    return List.unmodifiable(lines);
  }

  static OfficialRelease? parse(Object? json) {
    if (json is! Map<String, dynamic> ||
        json['draft'] != false ||
        json['prerelease'] != false ||
        json['tag_name'] is! String)
      return null;
    final tag = json['tag_name'] as String;
    final version = StableReleaseVersion.parse(tag);
    if (version == null) return null;
    final url = Uri.https(
      'github.com',
      '/KTL-deep/MANGOnotes/releases/tag/$tag',
    );
    // Never use a supplied link or asset URL to navigate. If GitHub includes
    // its canonical page, insist it agrees with our fixed, validated path.
    if (json.containsKey('html_url') && json['html_url'] != url.toString())
      return null;
    return OfficialRelease._(version, url, _plainNotes(json['body']));
  }
}

class ReleaseHttpResponse {
  const ReleaseHttpResponse(
    this.statusCode,
    this.body, {
    this.contentLength = -1,
  });
  final int statusCode, contentLength;
  final Stream<List<int>> body;
}

abstract interface class ReleaseTransport {
  Future<ReleaseHttpResponse> get(Uri uri);
  void close();
}

/// No account, cookies, user data or redirect can leave this single endpoint.
class GitHubReleaseTransport implements ReleaseTransport {
  HttpClient? _client;
  @override
  Future<ReleaseHttpResponse> get(Uri uri) async {
    if (uri != officialReleaseEndpoint)
      throw ArgumentError('Unexpected update endpoint');
    final client = _client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.userAgentHeader, 'MANGOnotes-Update-Check');
    request.headers.set(
      HttpHeaders.acceptHeader,
      'application/vnd.github+json',
    );
    request.headers.set('X-GitHub-Api-Version', '2022-11-28');
    final response = await request.close();
    return ReleaseHttpResponse(
      response.statusCode,
      response,
      contentLength: response.contentLength,
    );
  }

  @override
  void close() {
    _client?.close(force: true);
    _client = null;
  }
}

enum ReleaseCheckStatus { updateAvailable, upToDate, unavailable }

class ReleaseCheckResult {
  const ReleaseCheckResult(this.status, [this.release]);
  final ReleaseCheckStatus status;
  final OfficialRelease? release;
}

/// Device-local startup checker. It only announces versions and never downloads
/// or launches an installer. All persistence is explicit local DB settings.
class ReleaseUpdateChecker extends ChangeNotifier {
  ReleaseUpdateChecker({
    required this.currentVersion,
    required this.readSetting,
    required this.writeSetting,
    ReleaseTransport Function()? transportFactory,
    DateTime Function()? clock,
    this.timeout = const Duration(seconds: 8),
    this.maxBodyBytes = 64 * 1024,
    this.everyLaunch = false,
  }) : _transportFactory = transportFactory ?? GitHubReleaseTransport.new,
       _clock = clock ?? DateTime.now;

  static const enabledKey = 'updateCheckEnabled';
  static const lastCheckKey = 'updateCheckLastMs';
  static const dismissedKey = 'updateCheckDismissedVersion';
  static const checkInterval = Duration(hours: 24);

  final String currentVersion;
  final Future<String?> Function(String) readSetting;
  final Future<void> Function(String, String) writeSetting;
  final ReleaseTransport Function() _transportFactory;
  final DateTime Function() _clock;
  final Duration timeout;
  final int maxBodyBytes;
  final bool everyLaunch;
  bool _launchAttempted = false;

  bool _disposed = false, _started = false;
  bool initialized = false,
      automatic = true,
      checking = false,
      savingPreference = false;
  String? _dismissed;
  OfficialRelease? notice;
  ReleaseCheckResult? manualResult;
  ReleaseTransport? _activeTransport;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start() async {
    if (_disposed || _started) return;
    _started = true;
    try {
      if (!everyLaunch) {
        automatic = (await readSetting(enabledKey)) != 'false';
        _dismissed = await readSetting(dismissedKey);
      }
    } catch (_) {
      // Do not repeatedly hit the network if local throttle state is unavailable.
      automatic = false;
    }
    if (_disposed) return;
    initialized = true;
    _changed();
    if (automatic) await check();
  }

  Future<void> setAutomatic(bool value) async {
    if (everyLaunch ||
        _disposed ||
        !initialized ||
        savingPreference ||
        value == automatic)
      return;
    final before = automatic;
    savingPreference = true;
    automatic = value;
    if (!value) notice = null;
    _changed();
    try {
      await writeSetting(enabledKey, value.toString());
    } catch (_) {
      automatic = before;
    } finally {
      savingPreference = false;
      _changed();
    }
    if (!_disposed && automatic && !before) await check();
  }

  Future<void> dismiss() async {
    final release = notice;
    if (_disposed || release == null) return;
    _dismissed = release.version.toString();
    notice = null;
    _changed();
    if (everyLaunch) return;
    try {
      await writeSetting(dismissedKey, _dismissed!);
    } catch (_) {}
  }

  Future<void> check({bool manual = false}) async {
    if (_disposed || !initialized || checking || (!manual && !automatic))
      return;
    if (everyLaunch && !manual && _launchAttempted) return;
    if (everyLaunch && !manual) _launchAttempted = true;
    checking = true;
    if (manual) manualResult = null;
    _changed();
    try {
      final current = StableReleaseVersion.parse(currentVersion);
      if (current == null) {
        if (manual && !_disposed)
          manualResult = const ReleaseCheckResult(
            ReleaseCheckStatus.unavailable,
          );
        return;
      }
      if (!everyLaunch) {
        final now = _clock().toUtc().millisecondsSinceEpoch;
        final last = int.tryParse(await readSetting(lastCheckKey) ?? '');
        if (_disposed || (!manual && !automatic)) return;
        if (!manual &&
            last != null &&
            now >= last &&
            now - last < checkInterval.inMilliseconds)
          return;
        // Save the attempt first, including failed/rate-limited checks.
        await writeSetting(lastCheckKey, now.toString());
        if (_disposed || (!manual && !automatic)) return;
      }
      final result = await _fetch(current);
      if (_disposed) return;
      if (manual) {
        manualResult = result;
      } else if (automatic &&
          result.release != null &&
          result.release!.version.toString() != _dismissed) {
        notice = result.release;
      }
    } catch (_) {
      if (manual && !_disposed)
        manualResult = const ReleaseCheckResult(ReleaseCheckStatus.unavailable);
    } finally {
      checking = false;
      _changed();
    }
  }

  Future<ReleaseCheckResult> _fetch(StableReleaseVersion current) async {
    const unavailable = ReleaseCheckResult(ReleaseCheckStatus.unavailable);
    final transport = _activeTransport = _transportFactory();
    try {
      Future<ReleaseCheckResult> read() async {
        final response = await transport.get(officialReleaseEndpoint);
        if (response.statusCode != 200 || response.contentLength > maxBodyBytes)
          return unavailable;
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.body) {
          if (chunk.length > maxBodyBytes - bytes.length) return unavailable;
          bytes.add(chunk);
        }
        final release = OfficialRelease.parse(
          jsonDecode(utf8.decode(bytes.takeBytes())),
        );
        if (release == null) return unavailable;
        return release.version.compareTo(current) > 0
            ? ReleaseCheckResult(ReleaseCheckStatus.updateAvailable, release)
            : const ReleaseCheckResult(ReleaseCheckStatus.upToDate);
      }

      return await read().timeout(timeout);
    } catch (_) {
      return unavailable;
    } finally {
      if (identical(_activeTransport, transport)) {
        _activeTransport = null;
        transport.close();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    final transport = _activeTransport;
    _activeTransport = null;
    transport?.close();
    super.dispose();
  }
}
