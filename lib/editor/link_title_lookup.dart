import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A one-shot lookup for a URL the user has just pasted. Not a crawler:
/// callers must not use it to inspect existing notes or protected content.
/// A null result means the caller keeps the original URL as the visible label.
Future<String?> resolvePublicLinkTitle(String rawUrl) =>
    LinkTitleLookup.standard.lookup(rawUrl);

typedef LinkTitleDns = Future<List<InternetAddress>> Function(String host);
typedef LinkTitleTransport =
    Future<LinkTitleResponse> Function(
      Uri uri,
      InternetAddress pinnedAddress,
      Duration remaining,
    );

/// Injectable response for deterministic offline tests. The default transport
/// owns one fresh, direct HttpClient per hop and closes it even on errors.
class LinkTitleResponse {
  LinkTitleResponse({
    required this.statusCode,
    required this.body,
    required this.close,
    this.mediaType,
    this.charset,
    this.contentEncoding,
    this.location,
  });

  final int statusCode;
  final Stream<List<int>> body;
  final void Function() close;
  final String? mediaType;
  final String? charset;
  final String? contentEncoding;
  final String? location;
}

class LinkTitleLookup {
  LinkTitleLookup({
    LinkTitleDns? resolve,
    LinkTitleTransport? request,
    this.timeout = const Duration(seconds: 4),
    this.maxBytes = 128 * 1024,
    this.maxRedirects = 2,
  }) : _resolve = resolve ?? InternetAddress.lookup,
       _request = request ?? _requestPublic,
       assert(timeout > Duration.zero),
       assert(maxBytes > 0),
       assert(maxRedirects >= 0);

  static final standard = LinkTitleLookup();
  final LinkTitleDns _resolve;
  final LinkTitleTransport _request;
  final Duration timeout;
  final int maxBytes;
  final int maxRedirects;

  static final _disallowedUrlChar = RegExp(
    r'[\s\\\x00-\x1f\x7f]',
    unicode: true,
  );
  static final _dnsLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  static const _blockedSuffixes = [
    'local',
    'localhost',
    'localdomain',
    'internal',
    'intranet',
    'lan',
    'home',
    'home.arpa',
    'onion',
    'invalid',
    'test',
  ];

  static final _authority = RegExp(
    r'^(?:[a-z][a-z0-9+.-]*:)?//([^/?#]*)',
    caseSensitive: false,
  );
  static bool _hasRawUserInfo(String raw) =>
      _authority.firstMatch(raw)?.group(1)?.contains('@') ?? false;

  // Signed web links and URLs with explicit authentication parameters still
  // remain clickable, but the automatic lookup must not replay credentials.
  static const _credentialQueryKeys = {
    'access_token',
    'refresh_token',
    'id_token',
    'token',
    'password',
    'passwd',
    'pwd',
    'api_key',
    'apikey',
    'authorization',
    'auth_token',
    'session_id',
    'sessionid',
    'signature',
    'sig',
    'x-amz-signature',
    'x-amz-credential',
    'x-amz-security-token',
    'x-goog-signature',
    'x-goog-credential',
    'x-oss-signature',
    'x-oss-credential',
  };

  static Uri? _publicUri(String raw) {
    if (raw.isEmpty ||
        raw.length > 4096 ||
        _hasRawUserInfo(raw) ||
        _disallowedUrlChar.hasMatch(raw)) {
      return null;
    }
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        !uri.hasAuthority ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.authority.contains('@')) {
      return null;
    }
    if (uri.queryParametersAll.keys.any(
      (key) => _credentialQueryKeys.contains(key.trim().toLowerCase()),
    ))
      return null;
    // A title preview is not a request to arbitrary HTTP services/ports.
    final defaultPort = uri.scheme == 'https' ? 443 : 80;
    if (uri.port != defaultPort) return null;
    final host = uri.host.toLowerCase();
    if (host.contains('%') || host.endsWith('.')) return null;
    final ip = InternetAddress.tryParse(host);
    if (ip != null) {
      if (!isPublicAddress(ip)) return null;
    } else {
      final labels = host.split('.');
      if (host.length > 253 ||
          labels.length < 2 ||
          labels.any((label) => !_dnsLabel.hasMatch(label)) ||
          _blockedSuffixes.any(
            (suffix) => host == suffix || host.endsWith('.$suffix'),
          )) {
        return null;
      }
    }
    // Fragments never travel to the server.
    return uri.removeFragment();
  }

  /// Conservative public-unicast policy. Reject private, loopback, link-local,
  /// CGNAT, reserved/documentation/benchmark addresses, multicast, transition
  /// ranges and well-known cloud platform virtual endpoints. IPv6 is restricted
  /// to globally routable unicast; IPv4-mapped and NAT64 addresses are denied.
  static bool isPublicAddress(InternetAddress address) {
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4 && bytes.length == 4) {
      final a = bytes[0], b = bytes[1], c = bytes[2], d = bytes[3];
      if (a == 0 ||
          a == 10 ||
          a == 127 ||
          a >= 224 ||
          (a == 100 && b >= 64 && b < 128) ||
          (a == 169 && b == 254) ||
          (a == 172 && b >= 16 && b < 32) ||
          (a == 192 && b == 0 && (c == 0 || c == 2)) ||
          (a == 192 && b == 88 && c == 99) ||
          (a == 192 && b == 168) ||
          (a == 198 && (b == 18 || b == 19)) ||
          (a == 198 && b == 51 && c == 100) ||
          (a == 203 && b == 0 && c == 113) ||
          (a == 168 && b == 63 && c == 129 && d == 16)) {
        return false;
      }
      return true;
    }
    if (address.type == InternetAddressType.IPv6 && bytes.length == 16) {
      // Only 2000::/3; exclude special-purpose 2001::/23, documentation,
      // 6to4 and 3fff::/20 (conservatively exclude the entire 3fff prefix).
      if ((bytes[0] & 0xe0) != 0x20) return false;
      if (bytes[0] == 0x20 &&
          bytes[1] == 0x01 &&
          (bytes[2] < 2 || (bytes[2] == 0x0d && bytes[3] == 0xb8))) {
        return false;
      }
      if (bytes[0] == 0x20 && bytes[1] == 0x02) return false;
      if (bytes[0] == 0x3f && bytes[1] == 0xff) return false;
      return true;
    }
    return false;
  }

  Future<String?> lookup(String rawUrl) async {
    final watch = Stopwatch()..start();
    Duration remaining() {
      final left = timeout - watch.elapsed;
      if (left <= Duration.zero)
        throw TimeoutException('Title lookup deadline');
      return left;
    }

    try {
      // Reject malformed inputs rather than guessing schemes, hosts or paths.
      final initial = _publicUri(rawUrl.trim());
      if (initial == null) return null;
      Uri uri = initial;
      final seen = <String>{};
      for (var hop = 0; hop <= maxRedirects; hop++) {
        if (!seen.add(uri.toString())) return null;
        final numeric = InternetAddress.tryParse(uri.host);
        final resolved = numeric == null
            ? await _resolve(uri.host).timeout(remaining())
            : <InternetAddress>[numeric];
        // Reject mixed public/private DNS answers instead of hoping a client
        // selects the right address. Do not resolve again inside the socket.
        if (resolved.isEmpty ||
            resolved.length > 32 ||
            resolved.any((address) => !isPublicAddress(address))) {
          return null;
        }
        final address = resolved.firstWhere(
          (a) => a.type == InternetAddressType.IPv4,
          orElse: () => resolved.first,
        );
        final pending = _request(uri, address, remaining());
        final response = await pending.timeout(
          remaining(),
          onTimeout: () {
            // A test transport or a late platform response may complete after
            // the deadline. Close it rather than leaving a socket open.
            unawaited(
              pending.then<void>((r) {
                try {
                  r.close();
                } catch (_) {}
              }, onError: (Object _) {}),
            );
            throw TimeoutException('Title lookup deadline');
          },
        );
        try {
          if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
            final location = response.location;
            if (hop == maxRedirects ||
                location == null ||
                location.isEmpty ||
                location.length > 4096 ||
                _hasRawUserInfo(location) ||
                _disallowedUrlChar.hasMatch(location)) {
              return null;
            }
            final next = _publicUri(uri.resolve(location).toString());
            if (next == null ||
                (uri.scheme == 'https' && next.scheme != 'https')) {
              return null;
            }
            uri = next;
            continue;
          }
          if (response.statusCode < 200 ||
              response.statusCode >= 300 ||
              !const {
                'text/html',
                'application/xhtml+xml',
              }.contains(response.mediaType?.toLowerCase()) ||
              (response.contentEncoding != null &&
                  response.contentEncoding!.trim().toLowerCase() !=
                      'identity')) {
            return null;
          }

          final charset = response.charset?.trim().toLowerCase();
          final decoder = charset == null || charset.isEmpty
              ? utf8
              : Encoding.getByName(charset);
          if (decoder == null) return null;
          final bytes = BytesBuilder(copy: false);
          final input = StreamIterator<List<int>>(response.body);
          // Scan closing title markers in O(n); cap expensive parser calls
          // when a hostile page contains repeated fake titles.
          const closer = [60, 47, 116, 105, 116, 108, 101]; // </title
          var matched = 0;
          var parseAttempts = 0;
          String? titleFrom(List<int> raw) {
            String html;
            try {
              html = decoder.decode(raw);
            } on FormatException {
              if (decoder != utf8) return null;
              html = utf8.decode(raw, allowMalformed: true);
            }
            return parseTitle(html);
          }

          try {
            while (bytes.length < maxBytes &&
                await input.moveNext().timeout(remaining())) {
              final part = input.current;
              final left = maxBytes - bytes.length;
              final clipped = part.length <= left
                  ? part
                  : part.sublist(0, left);
              bytes.add(clipped);
              var canParse = false;
              for (final byte in clipped) {
                final lower = byte >= 65 && byte <= 90 ? byte + 32 : byte;
                if (matched == closer.length) {
                  if (lower == 62) {
                    canParse = true;
                    matched = 0;
                  } else if (lower != 32 &&
                      lower != 9 &&
                      lower != 10 &&
                      lower != 13 &&
                      lower != 12) {
                    matched = lower == 60 ? 1 : 0;
                  }
                } else if (lower == closer[matched]) {
                  matched++;
                } else {
                  matched = lower == 60 ? 1 : 0;
                }
              }
              if (canParse && parseAttempts < 8) {
                parseAttempts++;
                final title = titleFrom(bytes.toBytes());
                if (title != null) return title;
              }
            }
            return titleFrom(bytes.takeBytes());
          } finally {
            // Do not drain an arbitrarily large or stalled body.
            unawaited(input.cancel().catchError((Object _) {}));
          }
        } finally {
          response.close();
        }
      }
    } catch (_) {
      // Offline, rejected destination, invalid response or timeout: the
      // caller's original URL remains a usable link.
      return null;
    }
    return null;
  }

  static Future<LinkTitleResponse> _requestPublic(
    Uri uri,
    InternetAddress pinnedAddress,
    Duration remaining,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = remaining
      ..autoUncompress = false
      ..findProxy = (_) => 'DIRECT';
    // The address returned by the OS lookup contains the original hostname.
    // Passing the address object to SecureSocket pins the resolved address
    // while TLS SNI/certificate verification still uses its original hostname.
    final literal = InternetAddress.tryParse(uri.host);
    if (literal == null &&
        pinnedAddress.host.toLowerCase() != uri.host.toLowerCase()) {
      client.close(force: true);
      throw const SocketException('DNS hostname mismatch');
    }
    client.connectionFactory = (requested, proxyHost, proxyPort) async {
      if (proxyHost != null ||
          proxyPort != null ||
          requested.host != uri.host ||
          requested.port != uri.port ||
          requested.scheme != uri.scheme ||
          !isPublicAddress(pinnedAddress)) {
        throw const SocketException('Unapproved connection');
      }
      final ConnectionTask<Socket> task = requested.scheme == 'https'
          ? await SecureSocket.startConnect(
              pinnedAddress,
              requested.port,
              supportedProtocols: ['http/1.1'],
            )
          : await Socket.startConnect(pinnedAddress, requested.port);
      var cancelled = false;
      Socket? opened;
      final socket = task.socket.then<Socket>((value) {
        opened = value;
        if (cancelled) {
          value.destroy();
          throw const SocketException('Title lookup cancelled');
        }
        return value;
      });
      return ConnectionTask.fromSocket(socket, () {
        cancelled = true;
        task.cancel();
        opened?.destroy();
      });
    };
    final budget = Stopwatch()..start();
    Duration left() {
      final duration = remaining - budget.elapsed;
      if (duration <= Duration.zero)
        throw TimeoutException('Title request deadline');
      return duration;
    }

    try {
      final req = await client.getUrl(uri).timeout(left());
      req.followRedirects = false;
      req.maxRedirects = 0;
      req.persistentConnection = false;
      req.headers.set(HttpHeaders.userAgentHeader, 'MANGOnotes link title');
      req.headers.set(
        HttpHeaders.acceptHeader,
        'text/html, application/xhtml+xml',
      );
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final res = await req.close().timeout(left());
      final type = res.headers.contentType;
      return LinkTitleResponse(
        statusCode: res.statusCode,
        mediaType: type?.mimeType,
        charset: type?.charset,
        contentEncoding: res.headers.value(HttpHeaders.contentEncodingHeader),
        location: res.headers.value(HttpHeaders.locationHeader),
        body: res,
        close: () => client.close(force: true),
      );
    } catch (_) {
      client.close(force: true);
      rethrow;
    }
  }

  // This small tokenizer handles actual title tags before the body, ignoring
  // comments, raw script/style and inert template contents. It does not execute
  // HTML or follow OpenGraph assets, meta-refreshes, or embedded resources.
  static final _tag = RegExp(
    r'''<!--[\s\S]*?(?:-->|$)|<(?:"[^"]*"|'[^']*'|[^'"<>])*?>''',
  );
  static final _tagName = RegExp(
    r'^<\s*(/?)\s*([a-z][a-z0-9:-]*)\b',
    caseSensitive: false,
  );
  static final _titleClose = RegExp(r'</title\s*>', caseSensitive: false);

  static String? parseTitle(String html) {
    var skipUntil = 0;
    final inert = <String>[];
    for (final tag in _tag.allMatches(html)) {
      if (tag.start < skipUntil) continue;
      final name = _tagName.firstMatch(tag.group(0)!);
      if (name == null) continue;
      final closing = name.group(1) == '/';
      final element = name.group(2)!.toLowerCase();
      if (!closing &&
          const {
            'script',
            'style',
            'noscript',
            'textarea',
            'iframe',
            'xmp',
            'noembed',
            'noframes',
          }.contains(element)) {
        final end = RegExp(
          '</$element\\s*>',
          caseSensitive: false,
        ).firstMatch(html.substring(tag.end));
        if (end == null) return null;
        skipUntil = tag.end + end.end;
        continue;
      }
      if (element == 'template' || element == 'svg') {
        if (!closing) {
          inert.add(element);
        } else if (inert.isNotEmpty && inert.last == element) {
          inert.removeLast();
        }
        continue;
      }
      if (inert.isNotEmpty) continue;
      if ((!closing && element == 'body') || (closing && element == 'head')) {
        return null;
      }
      if (!closing && element == 'title') {
        final end = _titleClose.firstMatch(html.substring(tag.end));
        if (end == null) return null;
        final text = html.substring(tag.end, tag.end + end.start);
        return _normalizeTitle(text);
      }
    }
    return null;
  }

  static const _entities = <String, String>{
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'nbsp': ' ',
    'mdash': '—',
    'ndash': '–',
    'laquo': '«',
    'raquo': '»',
    'lsquo': '‘',
    'rsquo': '’',
    'ldquo': '“',
    'rdquo': '”',
    'hellip': '…',
    'middot': '·',
    'bull': '•',
    'copy': '©',
    'reg': '®',
    'trade': '™',
    'ensp': ' ',
    'emsp': ' ',
    'thinsp': ' ',
    'euro': '€',
    'pound': '£',
  };
  static final _entity = RegExp(
    r'&(#(?:[xX][0-9a-fA-F]+|[0-9]+)|[a-zA-Z][a-zA-Z0-9]*);',
  );
  static final _controls = RegExp(
    r'[\u0000-\u0008\u000E-\u001F\u007F-\u009F\u200B\u200E-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]',
    unicode: true,
  );
  static final _spaces = RegExp(r'\s+', unicode: true);

  static String? _normalizeTitle(String text) {
    final decoded = text.replaceAllMapped(_entity, (m) {
      final name = m.group(1)!;
      if (!name.startsWith('#')) return _entities[name] ?? m.group(0)!;
      final hex = name.length > 2 && name[1].toLowerCase() == 'x';
      final value = int.tryParse(
        name.substring(hex ? 2 : 1),
        radix: hex ? 16 : 10,
      );
      if (value == null ||
          value <= 0 ||
          value > 0x10ffff ||
          (value >= 0xd800 && value <= 0xdfff)) {
        return ' ';
      }
      return String.fromCharCode(value);
    });
    final normalized = decoded
        .replaceAll(_controls, '')
        .replaceAll(_spaces, ' ')
        .trim();
    if (normalized.isEmpty || normalized.contains('\uFFFD')) return null;
    // Keep an inline link label readable, without truncating surrogate pairs.
    return String.fromCharCodes(normalized.runes.take(180));
  }
}
