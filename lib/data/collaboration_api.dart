import 'dart:async';
import 'dart:convert';
import 'dart:io';

const _maxContentBytes = 1024 * 1024;
const _maxResponseBytes = _maxContentBytes + 8192;
const _requestTimeout = Duration(seconds: 10);
final _credentialPattern = RegExp(r'^[A-Za-z0-9_-]+$');
final _dotSegment = RegExp(r'/(?:\.|%2e){1,2}(?=/|$)', caseSensitive: false);

class CollaborationException implements Exception {
  final int? statusCode;
  final String message;

  const CollaborationException(this.message, {this.statusCode});

  @override
  String toString() => 'CollaborationException: $message';
}

class CollaborationAddress {
  final Uri server;
  final String id;
  final String token;

  CollaborationAddress(Uri server, this.id, this.token)
    : server = parseServer(server.toString()) {
    if (!_credentialPattern.hasMatch(id) ||
        !_credentialPattern.hasMatch(token)) {
      throw const CollaborationException('Invalid collaboration invitation.');
    }
  }

  static Uri parseServer(String text) {
    final trimmed = text.trim();
    final Uri uri;
    try {
      uri = Uri.parse(trimmed);
    } on FormatException {
      throw const CollaborationException('Invalid collaboration server URL.');
    }
    final loopback =
        uri.host == 'localhost' ||
        uri.host == '127.0.0.1' ||
        uri.host == '[::1]' ||
        uri.host == '::1';
    if (!uri.hasAuthority ||
        uri.host.isEmpty ||
        (uri.scheme != 'https' && !(uri.scheme == 'http' && loopback)) ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        trimmed.contains('\\') ||
        _dotSegment.hasMatch(trimmed) ||
        uri.pathSegments.any(
          (segment) => segment.contains('/') || segment.contains('\\'),
        )) {
      throw const CollaborationException('Invalid collaboration server URL.');
    }
    final path = uri.path.endsWith('/') ? uri.path : '${uri.path}/';
    return uri.replace(path: path);
  }

  static CollaborationAddress parse(String invitation) {
    final Uri uri;
    try {
      uri = Uri.parse(invitation.trim());
    } on FormatException {
      throw const CollaborationException('Invalid collaboration invitation.');
    }
    final fragment = uri.fragment;
    final match = RegExp(
      r'^mango-note=([A-Za-z0-9_-]+)\.([A-Za-z0-9_-]+)$',
    ).firstMatch(fragment);
    if (match == null) {
      throw const CollaborationException('Invalid collaboration invitation.');
    }
    return CollaborationAddress(
      uri.removeFragment(),
      match.group(1)!,
      match.group(2)!,
    );
  }

  String get invitation =>
      server.replace(fragment: 'mango-note=$id.$token').toString();
}

class CollaborationRevision {
  final int number;
  final Map<String, dynamic> content;

  const CollaborationRevision(this.number, this.content);
}

/// Returns only shareable editor fields, in a consistent insertion order.
Map<String, dynamic> validateCollaborationContent(
  Map<String, dynamic> content,
) {
  final title = content['title'] ?? '';
  final tags = content['tags'] ?? '';
  final rawBlocks = content['blocks'] ?? <dynamic>[];
  if (title is! String || tags is! String || rawBlocks is! List) {
    throw const FormatException('Invalid note content.');
  }
  final ids = <String>{};
  final blocks = <Map<String, dynamic>>[];
  for (final raw in rawBlocks) {
    if (raw is! Map ||
        raw['id'] is! String ||
        !_credentialPattern.hasMatch(raw['id'] as String) ||
        !ids.add(raw['id'] as String)) {
      throw const FormatException('Invalid note block ID.');
    }
    final type = raw['type'];
    if (type != 'text' && type != 'check' && type != 'divider') {
      throw const FormatException(
        'Only text, checklists and dividers can be shared.',
      );
    }
    final block = <String, dynamic>{'id': raw['id'], 'type': type};
    if (type != 'divider') {
      final text = raw['text'] ?? '';
      final rawMarks = raw['marks'] ?? <dynamic>[];
      if (text is! String || rawMarks is! List) {
        throw const FormatException('Invalid note text.');
      }
      final marks = <Map<String, dynamic>>[];
      for (final mark in rawMarks) {
        if (mark is! Map ||
            mark['a'] is! int ||
            mark['b'] is! int ||
            mark['s'] is! String ||
            (mark['a'] as int) < 0 ||
            (mark['b'] as int) > text.length ||
            (mark['a'] as int) >= (mark['b'] as int) ||
            !_safeMark(mark['s'] as String)) {
          throw const FormatException('Unsupported note formatting or link.');
        }
        marks.add({'a': mark['a'], 'b': mark['b'], 's': mark['s']});
      }
      block['text'] = text;
      block['marks'] = marks;
      for (final key in ['align', 'list', 'dir']) {
        final value = raw[key];
        if (value != null) {
          final allowed = switch (key) {
            'align' => const ['left', 'center', 'right', 'justify', 'start'],
            'list' => const ['bullet', 'dash', 'number'],
            _ => const ['ltr', 'rtl'],
          };
          if (value is! String || !allowed.contains(value)) {
            throw const FormatException('Invalid note formatting.');
          }
          block[key] = value;
        }
      }
      final indent = raw['indent'];
      if (indent != null) {
        if (indent is! int || indent < 0 || indent > 5) {
          throw const FormatException('Invalid note formatting.');
        }
        block['indent'] = indent;
      }
      for (final key in ['quote', 'collapsed', 'done']) {
        final value = raw[key];
        if (value != null) {
          if (value is! bool) {
            throw const FormatException('Invalid note formatting.');
          }
          if (key == 'done' && type != 'check') continue;
          block[key] = value;
        }
      }
    }
    blocks.add(block);
  }
  final result = <String, dynamic>{
    'title': title,
    'tags': tags,
    'blocks': blocks,
  };
  if (utf8.encode(jsonEncode(result)).length > _maxContentBytes) {
    throw const FormatException('Note exceeds the 1 MiB limit.');
  }
  return result;
}

bool _safeMark(String style) {
  if (const {
    'bold',
    'italic',
    'underline',
    'strike',
    'title',
    'heading',
    'subheading',
    'body',
    'mono',
    'highlight',
  }.contains(style))
    return true;
  if (RegExp(r'^(hl|color):[a-z]+$').hasMatch(style)) return true;
  if (style.startsWith('font:')) {
    return const [
      'default',
      'Segoe UI',
      'Georgia',
      'Consolas',
      'Arial',
      'Times New Roman',
    ].contains(style.substring(5));
  }
  if (style.startsWith('size:')) {
    return const [
      '12',
      '14',
      '16',
      '17',
      '20',
      '24',
      '28',
      '32',
    ].contains(style.substring(5));
  }
  if (style.startsWith('url:')) {
    final url = Uri.tryParse(style.substring(4));
    return url != null &&
        (url.scheme == 'https' ||
            url.scheme == 'http' ||
            url.scheme == 'mailto') &&
        url.userInfo.isEmpty &&
        (url.scheme == 'mailto' || url.host.isNotEmpty);
  }
  // Internal note links refer to local IDs and must not be shared as live links.
  return false;
}

class CollaborationApi {
  final HttpClient _client = HttpClient()..connectionTimeout = _requestTimeout;

  Future<
    ({
      CollaborationAddress address,
      String editToken,
      CollaborationRevision revision,
    })
  >
  create(Uri server, String creationKey, Map<String, dynamic> content) async {
    final base = CollaborationAddress.parseServer(server.toString());
    final data = await _request(
      base,
      'POST',
      'v1/notes',
      creationKey,
      body: {'content': validateCollaborationContent(content)},
      expected: {201},
    );
    final id = data['id'];
    final ownerToken = data['ownerToken'];
    final editToken = data['editToken'];
    if (id is! String ||
        ownerToken is! String ||
        editToken is! String ||
        !_credentialPattern.hasMatch(editToken)) {
      throw const CollaborationException('Invalid collaboration response.');
    }
    return (
      address: CollaborationAddress(base, id, ownerToken),
      editToken: editToken,
      revision: _revision(data),
    );
  }

  Future<CollaborationRevision> get(CollaborationAddress address) async =>
      _revision(
        await _request(
          address.server,
          'GET',
          'v1/notes/${address.id}',
          address.token,
          expected: {200},
        ),
      );

  Future<({bool conflict, CollaborationRevision revision})> put(
    CollaborationAddress address,
    int revision,
    Map<String, dynamic> content,
  ) async {
    if (revision < 0) throw const CollaborationException('Invalid revision.');
    final data = await _request(
      address.server,
      'PUT',
      'v1/notes/${address.id}',
      address.token,
      body: {
        'revision': revision,
        'content': validateCollaborationContent(content),
      },
      expected: {200, 409},
    );
    return (conflict: data['_status'] == 409, revision: _revision(data));
  }

  Future<void> revoke(CollaborationAddress address) async {
    await _request(
      address.server,
      'DELETE',
      'v1/notes/${address.id}',
      address.token,
      expected: {204, 404},
    );
  }

  void close() => _client.close(force: true);

  CollaborationRevision _revision(Map<String, dynamic> data) {
    final number = data['revision'];
    final content = data['content'];
    if (number is! int || number < 0 || content is! Map<String, dynamic>) {
      throw const CollaborationException('Invalid collaboration response.');
    }
    return CollaborationRevision(number, validateCollaborationContent(content));
  }

  Future<Map<String, dynamic>> _request(
    Uri base,
    String method,
    String path,
    String token, {
    Map<String, dynamic>? body,
    required Set<int> expected,
  }) async {
    if (token.isEmpty || token.contains('\r') || token.contains('\n')) {
      throw const CollaborationException('Invalid collaboration credential.');
    }
    final uri = base.resolve(path);
    final bytes = body == null ? null : utf8.encode(jsonEncode(body));
    if (bytes != null && bytes.length > _maxContentBytes) {
      throw const CollaborationException('Request exceeds the 1 MiB limit.');
    }
    HttpClientRequest? pending;
    try {
      final request = pending = await _client.openUrl(method, uri);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (bytes != null) {
        request.headers.contentType = ContentType.json;
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close().timeout(_requestTimeout);
      final collected = <int>[];
      await for (final chunk in response.timeout(_requestTimeout)) {
        if (collected.length + chunk.length > _maxResponseBytes) {
          throw const CollaborationException(
            'Collaboration response is too large.',
          );
        }
        collected.addAll(chunk);
      }
      final status = response.statusCode;
      if (!expected.contains(status)) {
        throw CollaborationException(switch (status) {
          401 || 403 => 'Collaboration access denied.',
          404 => 'Shared note not found.',
          413 => 'Note exceeds the server size limit.',
          _ => 'Collaboration request failed (HTTP $status).',
        }, statusCode: status);
      }
      if (status == 204 || (method == 'DELETE' && status == 404)) return {};
      final dynamic decoded = jsonDecode(utf8.decode(collected));
      if (decoded is! Map<String, dynamic>) {
        throw const CollaborationException('Invalid collaboration response.');
      }
      return {...decoded, '_status': status};
    } on CollaborationException {
      rethrow;
    } on FormatException {
      throw const CollaborationException('Invalid collaboration response.');
    } on TimeoutException {
      pending?.abort();
      throw const CollaborationException('Collaboration request timed out.');
    } on SocketException {
      throw const CollaborationException(
        'Could not reach collaboration server.',
      );
    } on HttpException {
      throw const CollaborationException('Collaboration connection failed.');
    } on HandshakeException {
      throw const CollaborationException(
        'Secure collaboration connection failed.',
      );
    }
  }
}
