import 'dart:convert';
import 'dart:io';
import '../models.dart';
import 'rich_text_utils.dart';

/// Parsed representation of an inline link (external URL/app URI or internal
/// note/section link) inside a text/check block.
class ParsedLink {
  final int start;
  final int end;
  final String displayText;
  final bool isInternal;
  final bool isAutoDetected;
  final String? url;
  final String? noteId;
  final String? sectionBlockId;
  final bool autoTitle;
  final String? rawMarkStyle;

  /// A named link is explicit text addressing a target, rather than a raw
  /// displayed URL. Internal note links always use the real note identity.
  bool get isNamed => isInternal ||
      (!isAutoDetected && url != null && displayText.trim() != url!.trim());

  const ParsedLink({
    required this.start,
    required this.end,
    required this.displayText,
    required this.isInternal,
    this.isAutoDetected = false,
    this.url,
    this.noteId,
    this.sectionBlockId,
    this.autoTitle = false,
    this.rawMarkStyle,
  });
}

/// A navigation address contains no note content. Offsets are UTF-16, as
/// used by the editor; block ID and real link target are revalidated on entry.
typedef BacklinkLocation = ({
  String sourceNoteId,
  String targetNoteId,
  String? blockId,
  String? sectionBlockId,
  int? start,
  int? end,
});

/// The short, display-only context is never written to navigation history.
class BacklinkOccurrence {
  final BacklinkLocation location;
  final String before, match, after;
  const BacklinkOccurrence(this.location, {
    this.before = '', this.match = '', this.after = '',
  });
  bool get isCard => location.start == null;
}

/// Candidate target for `>>` autocomplete or the Link dialog (whole note or
/// specific heading/subheading section inside a note).
class LinkTarget {
  final String noteId;
  final String noteTitle;
  final String? sectionBlockId;
  final String? sectionTitle;

  const LinkTarget({
    required this.noteId,
    required this.noteTitle,
    this.sectionBlockId,
    this.sectionTitle,
  });

  String get displayLabel => sectionTitle == null
      ? noteTitle
      : '$noteTitle › $sectionTitle';
}

/// Parsed `folio://` URI payload (e.g. from browser bookmarklet or Windows shell).
class FolioUriAction {
  final String action; // 'quick-note' | 'note'
  final String? noteId;
  final String? sectionBlockId;
  final String? url;
  final String? title;
  final String? text;

  const FolioUriAction({
    required this.action,
    this.noteId,
    this.sectionBlockId,
    this.url,
    this.title,
    this.text,
  });
}

/// Pure utilities for external URLs, app URIs, internal note/section links,
/// `>>` target search, automatic title synchronization, and browser bookmarklets.
class LinkUtils {
  /// Matches http(s) URLs, mailto:, and custom app URIs (e.g. vscode://, notion://, folio://).
  static final RegExp urlPattern = RegExp(
    r'\b(?:https?://[^\s<>"\u0027]+|mailto:[^\s<>"\u0027]+|[a-zA-Z][a-zA-Z0-9+.-]{1,20}://[^\s<>"\u0027]+)',
    caseSensitive: false,
  );

  static bool isLinkStyle(String s) =>
      s.startsWith('url:') || s.startsWith('note:');

  static bool isExternalStyle(String s) => s.startsWith('url:');

  static bool isInternalStyle(String s) => s.startsWith('note:');

  /// Normalizes user-entered URL / app URI cleanly (adds `https://` for bare domains).
  static String normalizeExternalUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(trimmed)) {
      return trimmed;
    }
    return 'https://$trimmed';
  }

  static String encodeExternal(String rawUrl) =>
      'url:${normalizeExternalUrl(rawUrl)}';

  static String encodeNoteLink(
    String noteId, {
    String? sectionBlockId,
    bool autoTitle = false,
  }) {
    final buf = StringBuffer('note:$noteId');
    if (sectionBlockId != null && sectionBlockId.isNotEmpty) {
      buf.write('#$sectionBlockId');
    }
    if (autoTitle) buf.write('|auto');
    return buf.toString();
  }

  static ParsedLink? parseMark(Map<String, dynamic> mark, String text) {
    final s = mark['s'] as String?;
    if (s == null || !isLinkStyle(s)) return null;
    final a = (mark['a'] as num).toInt().clamp(0, text.length);
    final b = (mark['b'] as num).toInt().clamp(a, text.length);
    if (b <= a) return null;
    final label = text.substring(a, b);
    if (s.startsWith('url:')) {
      return ParsedLink(
        start: a,
        end: b,
        displayText: label,
        isInternal: false,
        url: s.substring(4),
        rawMarkStyle: s,
      );
    }
    // Format: note:<noteId>[#<blockId>][|auto]
    var body = s.substring(5);
    bool auto = false;
    if (body.endsWith('|auto')) {
      auto = true;
      body = body.substring(0, body.length - 5);
    }
    String noteId = body;
    String? sectionId;
    final hashIdx = body.indexOf('#');
    if (hashIdx >= 0) {
      noteId = body.substring(0, hashIdx);
      final rest = body.substring(hashIdx + 1);
      if (rest.isNotEmpty) sectionId = rest;
    }
    return ParsedLink(
      start: a,
      end: b,
      displayText: label,
      isInternal: true,
      noteId: noteId,
      sectionBlockId: sectionId,
      autoTitle: auto,
      rawMarkStyle: s,
    );
  }

  /// Finds all auto-detected external URLs / app URIs in [text], trimming
  /// trailing sentence punctuation.
  static List<({int start, int end, String url})> findUrls(String text) {
    final hits = <({int start, int end, String url})>[];
    for (final m in urlPattern.allMatches(text)) {
      var end = m.end;
      while (end > m.start && '.,;:!?)]}'.contains(text[end - 1])) {
        end--;
      }
      if (end > m.start) {
        hits.add((start: m.start, end: end, url: text.substring(m.start, end)));
      }
    }
    return hits;
  }

  /// Extracts every explicit link mark plus non-overlapping auto-detected URLs
  /// from a text/check block, ordered by position.
  static List<ParsedLink> extractBlockLinks(Map<String, dynamic> block) {
    if (block['type'] != 'text' && block['type'] != 'check') return const [];
    final text = (block['text'] as String?) ?? '';
    if (text.isEmpty) return const [];
    final marks = (block['marks'] as List? ?? const []);
    final out = <ParsedLink>[];
    for (final raw in marks) {
      if (raw is! Map) continue;
      final parsed = parseMark(Map<String, dynamic>.from(raw), text);
      if (parsed != null) out.add(parsed);
    }
    for (final hit in findUrls(text)) {
      final overlaps = out.any((l) => l.start < hit.end && l.end > hit.start);
      if (!overlaps) {
        out.add(
          ParsedLink(
            start: hit.start,
            end: hit.end,
            displayText: hit.url,
            isInternal: false,
            isAutoDetected: true,
            url: hit.url,
          ),
        );
      }
    }
    out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }

  /// Collects real internal targets, not plain text mentions or external URLs.
  static Set<String> internalTargetIds(Note note) {
    final ids = <String>{};
    for (final block in note.readBlocks) {
      if (block['type'] == 'link') {
        final id = block['noteId'];
        if (id is String && id.isNotEmpty) ids.add(id);
      } else if (block['type'] == 'text' || block['type'] == 'check') {
        final text = block['text'] as String? ?? '';
        if (text.isEmpty) continue;
        final marks = block['marks'];
        if (marks is! List) continue;
        for (final mark in marks) {
          if (mark is! Map ||
              mark['s'] is! String ||
              !(mark['s'] as String).startsWith('note:') ||
              mark['a'] is! num ||
              mark['b'] is! num) {
            continue;
          }
          final id = parseMark(Map<String, dynamic>.from(mark), text)?.noteId;
          if (id != null && id.isNotEmpty) ids.add(id);
        }
      }
    }
    return ids;
  }

  static bool _backlinkReadable(Note note) =>
      !note.locked && !note.purged && note.deleted == null;

  /// Slices without cutting a UTF-16 surrogate pair; the displayed context
  /// is bounded independently of the size of the source paragraph.
  static String _backlinkSlice(String text, int start, int end) {
    if (start > 0 && start < text.length &&
        text.codeUnitAt(start) >= 0xdc00 && text.codeUnitAt(start) <= 0xdfff) {
      start++;
    }
    if (end > start && end < text.length &&
        text.codeUnitAt(end) >= 0xdc00 && text.codeUnitAt(end) <= 0xdfff) {
      end--;
    }
    return start >= end ? '' : text.substring(start, end).replaceAll(RegExp(r'\s+'), ' ');
  }

  /// Enumerates actual note/section references, not name matches. Table
  /// cells currently store plain strings, so they cannot create backlinks.
  /// Only explicit text marks and internal link blocks are inspected; do not
  /// read attachment payloads, preview descriptions or protected bodies.
  static List<BacklinkOccurrence> backlinkOccurrences(Note source, Note target) {
    if (!_backlinkReadable(source) || !_backlinkReadable(target) ||
        source.id == target.id) return const [];
    final out = <BacklinkOccurrence>[];
    for (final block in source.readBlocks) {
      final blockId = block['id'] is String ? block['id'] as String : null;
      BacklinkLocation location(String? section, int? start, int? end) => (
        sourceNoteId: source.id, targetNoteId: target.id, blockId: blockId,
        sectionBlockId: section, start: start, end: end,
      );
      if (block['type'] == 'link' && block['noteId'] == target.id) {
        final section = block['sectionBlockId'] is String
            ? block['sectionBlockId'] as String : null;
        final rawTitle = block['title'] is String ? (block['title'] as String).trim() : '';
        final label = block['autoTitle'] == true || rawTitle.isEmpty
            ? resolveTargetLabel([target], target.id, sectionBlockId: section) ?? ''
            : rawTitle;
        final end = label.length.clamp(0, 76);
        out.add(BacklinkOccurrence(location(section, null, null),
            match: _backlinkSlice(label, 0, end) + (end < label.length ? '…' : '')));
        continue;
      }
      if (block['type'] != 'text' && block['type'] != 'check') continue;
      final text = block['text'] is String ? block['text'] as String : '';
      if (text.isEmpty || block['marks'] is! List) continue;
      final marks = <ParsedLink>[];
      for (final raw in block['marks'] as List) {
        if (raw is! Map || raw['s'] is! String || !isInternalStyle(raw['s']) ||
            raw['a'] is! num || raw['b'] is! num) continue;
        final link = parseMark(Map<String, dynamic>.from(raw), text);
        if (link != null && link.noteId == target.id) marks.add(link);
      }
      marks.sort((a, b) => a.start != b.start
          ? a.start.compareTo(b.start) : a.end.compareTo(b.end));
      final seen = <(int, int, String?)>{};
      for (final link in marks) {
        if (!seen.add((link.start, link.end, link.sectionBlockId))) continue;
        final from = (link.start - 25).clamp(0, link.start);
        final to = (link.end + 38).clamp(link.end, text.length);
        final labelEnd = (link.start + 52).clamp(link.start, link.end);
        out.add(BacklinkOccurrence(location(link.sectionBlockId, link.start, link.end),
          before: (from > 0 ? '…' : '') + _backlinkSlice(text, from, link.start),
          match: _backlinkSlice(text, link.start, labelEnd) + (labelEnd < link.end ? '…' : ''),
          after: _backlinkSlice(text, link.end, to) + (to < text.length ? '…' : ''),
        ));
      }
    }
    return out;
  }

  /// The original position may have moved after a rename/edit. Only reselect
  /// a different range if the same block has a single unambiguous reference
  /// to that target/section. Otherwise leave the source open without claiming
  /// to know which occurrence was meant.
  static BacklinkLocation? resolveBacklink(Note source, Note target, BacklinkLocation location) {
    if (location.sourceNoteId != source.id || location.targetNoteId != target.id ||
        location.blockId == null) return null;
    final matches = backlinkOccurrences(source, target).map((o) => o.location)
        .where((l) => l.blockId == location.blockId && l.sectionBlockId == location.sectionBlockId &&
            (l.start == null) == (location.start == null)).toList();
    if (matches.contains(location)) return location;
    return matches.length == 1 ? matches.single : null;
  }

  /// Returns all heading/subheading section targets inside [note].
  static List<({String blockId, String title, int level})> sectionsOf(Note note) {
    if (note.locked || note.purged) return const [];
    final out = <({String blockId, String title, int level})>[];
    for (final b in note.blocks) {
      final lvl = SectionTree.levelOf(b);
      if (lvl <= 2 && b['type'] == 'text') {
        final firstLine = ((b['text'] as String?) ?? '')
            .split('\n')
            .first
            .trim();
        if (firstLine.isNotEmpty) {
          out.add((blockId: b['id'] as String, title: firstLine, level: lvl));
        }
      }
    }
    return out;
  }

  /// Searches notes and their heading/subheading sections for `>>` autocomplete
  /// or the internal link picker.
  static List<LinkTarget> searchTargets(
    Iterable<Note> notes,
    String query, {
    String? excludeNoteId,
    int limit = 10,
  }) {
    final q = query.trim().toLowerCase();
    final noteHits = <LinkTarget>[];
    final sectionHits = <LinkTarget>[];
    for (final n in notes) {
      if (n.purged || n.deleted != null || n.locked) continue;
      final title = n.effectiveTitle.isEmpty ? 'Untitled' : n.effectiveTitle;
      if (n.id != excludeNoteId) {
        if (q.isEmpty || title.toLowerCase().contains(q)) {
          noteHits.add(LinkTarget(noteId: n.id, noteTitle: title));
        }
      }
      for (final sec in sectionsOf(n)) {
        final combined = '$title ${sec.title}'.toLowerCase();
        if (q.isNotEmpty && combined.contains(q)) {
          sectionHits.add(
            LinkTarget(
              noteId: n.id,
              noteTitle: title,
              sectionBlockId: sec.blockId,
              sectionTitle: sec.title,
            ),
          );
        }
      }
    }
    return [...noteHits, ...sectionHits].take(limit).toList();
  }

  /// Resolves the current expected display label for an internal note/section link.
  /// Returns null if the target note is deleted/purged/missing.
  static String? resolveTargetLabel(
    Iterable<Note> allNotes,
    String noteId, {
    String? sectionBlockId,
  }) {
    final target = allNotes
        .where((n) => n.id == noteId && !n.purged && n.deleted == null)
        .firstOrNull;
    if (target == null) return null;
    final title = target.locked
        ? 'Protected note'
        : target.effectiveTitle.isEmpty
        ? 'Untitled'
        : target.effectiveTitle;
    if (sectionBlockId == null || sectionBlockId.isEmpty || target.locked) {
      return title;
    }
    final secBlock = target.blocks
        .where((b) => b['id'] == sectionBlockId)
        .firstOrNull;
    if (secBlock == null) return title;
    final secLine = ((secBlock['text'] as String?) ?? '')
        .split('\n')
        .first
        .trim();
    return secLine.isEmpty ? title : '$title › $secLine';
  }

  /// Synchronizes the text of all `|auto` internal links inside [hostNote]
  /// when target notes or section headings have been renamed.
  /// Returns true if any block text/marks were updated.
  static bool syncNoteLinkTitles(Note hostNote, Iterable<Note> allNotes) {
    if (hostNote.locked || hostNote.purged) return false;
    bool changedAny = false;
    for (final b in hostNote.blocks) {
      if (b['type'] != 'text' && b['type'] != 'check') continue;
      final marksRaw = b['marks'];
      if (marksRaw is! List || marksRaw.isEmpty) continue;
      var text = (b['text'] as String?) ?? '';
      final marks = marksRaw
          .map((m) => Map<String, dynamic>.from(m as Map))
          .toList();

      // Process auto-title note links from right to left so shifting offsets stays exact.
      final autoLinks = <({int idx, ParsedLink parsed})>[];
      for (int i = 0; i < marks.length; i++) {
        final p = parseMark(marks[i], text);
        if (p != null && p.isInternal && p.autoTitle && p.noteId != null) {
          autoLinks.add((idx: i, parsed: p));
        }
      }
      if (autoLinks.isEmpty) continue;
      autoLinks.sort((x, y) => y.parsed.start.compareTo(x.parsed.start));

      bool blockChanged = false;
      for (final item in autoLinks) {
        final p = item.parsed;
        final expected = resolveTargetLabel(
          allNotes,
          p.noteId!,
          sectionBlockId: p.sectionBlockId,
        );
        if (expected == null || expected == p.displayText) continue;
        final delta = expected.length - (p.end - p.start);
        text = text.replaceRange(p.start, p.end, expected);
        for (int j = 0; j < marks.length; j++) {
          final ma = (marks[j]['a'] as num).toInt();
          final mb = (marks[j]['b'] as num).toInt();
          if (j == item.idx) {
            marks[j]['a'] = p.start;
            marks[j]['b'] = p.start + expected.length;
          } else {
            marks[j]['a'] = ma >= p.end ? ma + delta : ma;
            marks[j]['b'] = mb >= p.end ? mb + delta : mb;
          }
        }
        blockChanged = true;
      }
      if (blockChanged) {
        b['text'] = text;
        b['marks'] = marks;
        changedAny = true;
      }
    }
    return changedAny;
  }

  /// Extracts host name for a preview card subtitle.
  static String hostOf(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    if (uri.host.isNotEmpty) return uri.host;
    return uri.scheme.isNotEmpty ? '${uri.scheme}:' : url;
  }

  /// Generates a universal browser bookmarklet (works in Edge, Chrome, Firefox,
  /// Brave, Opera on Windows) that sends active tab URL + title + selection to Folio.
  static String browserBookmarklet() =>
      "javascript:void(location.href='folio://quick-note?url='+encodeURIComponent(location.href)+'&title='+encodeURIComponent(document.title)+'&text='+encodeURIComponent(window.getSelection().toString()));";

  /// Parses `folio://quick-note?...` or `folio://note/<id>[#<sectionId>]`.
  static FolioUriAction? parseFolioUri(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'folio') return null;
    final host = uri.host.toLowerCase();
    if (host == 'quick-note' || host == 'quicknote') {
      return FolioUriAction(
        action: 'quick-note',
        url: uri.queryParameters['url'],
        title: uri.queryParameters['title'],
        text: uri.queryParameters['text'],
      );
    }
    if (host == 'note') {
      final seg = uri.pathSegments.isNotEmpty ? uri.pathSegments.first : null;
      if (seg == null || seg.isEmpty) return null;
      return FolioUriAction(
        action: 'note',
        noteId: seg,
        sectionBlockId: uri.fragment.isEmpty ? null : uri.fragment,
      );
    }
    return null;
  }
}

/// Linear browser-style Back / Forward history for navigating between notes
/// and linked sections (`Alt+Left` / `Alt+Right`).
class NavigationHistory {
  final List<({String noteId, String? sectionBlockId, BacklinkLocation? backlink})> _entries = [];
  int _index = -1;

  bool get canGoBack => _index > 0;
  bool get canGoForward => _index >= 0 && _index + 1 < _entries.length;
  ({String noteId, String? sectionBlockId, BacklinkLocation? backlink})? get current =>
      _index >= 0 && _index < _entries.length ? _entries[_index] : null;

  void visit(String noteId, {String? sectionBlockId, BacklinkLocation? backlink}) {
    final cur = current;
    if (cur != null &&
        cur.noteId == noteId &&
        cur.sectionBlockId == sectionBlockId && cur.backlink == backlink) {
      return;
    }
    if (_index + 1 < _entries.length) {
      _entries.removeRange(_index + 1, _entries.length);
    }
    _entries.add((noteId: noteId, sectionBlockId: sectionBlockId, backlink: backlink));
    if (_entries.length > 80) {
      _entries.removeAt(0);
    }
    _index = _entries.length - 1;
  }

  ({String noteId, String? sectionBlockId, BacklinkLocation? backlink})? back() {
    if (!canGoBack) return null;
    _index--;
    return _entries[_index];
  }

  ({String noteId, String? sectionBlockId, BacklinkLocation? backlink})? forward() {
    if (!canGoForward) return null;
    _index++;
    return _entries[_index];
  }

  void clear() {
    _entries.clear();
    _index = -1;
  }
}

/// Cross-platform pure-Dart Auto Link Title & OpenGraph metadata fetcher.
/// Works identically on Android and Windows without native webview dependencies.
class LinkMetadataFetcher {
  static Future<Map<String, dynamic>> fetch(String rawUrl) async {
    final clean = LinkUtils.normalizeExternalUrl(rawUrl);
    final uri = Uri.tryParse(clean);
    final fallbackHost = LinkUtils.hostOf(clean);
    final fallback = <String, dynamic>{
      'url': clean,
      'host': fallbackHost,
      'title': fallbackHost.isNotEmpty ? fallbackHost : clean,
      'description': '',
    };
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return fallback;
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 4));
      req.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 MANGOnotes/1.2',
      );
      req.headers.set(
        HttpHeaders.acceptHeader,
        'text/html,application/xhtml+xml;q=0.9,*/*;q=0.5',
      );
      final res = await req.close().timeout(const Duration(seconds: 4));
      if (res.statusCode < 200 || res.statusCode >= 400) {
        await res.drain();
        return fallback;
      }
      // Read up to 128 KB so metadata parsing stays fast even on huge pages.
      final chunks = <int>[];
      await for (final part in res.timeout(const Duration(seconds: 4))) {
        final remaining = 131072 - chunks.length;
        if (remaining <= 0) break;
        chunks.addAll(part.length <= remaining ? part : part.sublist(0, remaining));
        if (chunks.length >= 131072) break;
      }
      final html = utf8.decode(chunks, allowMalformed: true);
      final parsed = parseHtmlMetadata(html, url: clean, host: fallbackHost);
      return parsed;
    } catch (_) {
      return fallback;
    } finally {
      client.close(force: true);
    }
  }

  /// Extracts `og:title` / `twitter:title` / `<title>` and description from HTML.
  static Map<String, dynamic> parseHtmlMetadata(
    String html, {
    required String url,
    String? host,
  }) {
    final resolvedHost = (host != null && host.isNotEmpty)
        ? host
        : LinkUtils.hostOf(url);

    String? metaContent(List<String> keys) {
      for (final key in keys) {
        final escaped = RegExp.escape(key);
        final r1 = RegExp(
          '<meta[^>]+(?:property|name)\\s*=\\s*["\']$escaped["\'][^>]+content\\s*=\\s*["\']([^"\']+)["\']',
          caseSensitive: false,
        ).firstMatch(html);
        if (r1 != null && r1.group(1)!.trim().isNotEmpty) {
          return _decodeEntities(r1.group(1)!.trim());
        }
        final r2 = RegExp(
          '<meta[^>]+content\\s*=\\s*["\']([^"\']+)["\'][^>]+(?:property|name)\\s*=\\s*["\']$escaped["\']',
          caseSensitive: false,
        ).firstMatch(html);
        if (r2 != null && r2.group(1)!.trim().isNotEmpty) {
          return _decodeEntities(r2.group(1)!.trim());
        }
      }
      return null;
    }

    String title =
        metaContent(['og:title', 'twitter:title']) ?? '';
    if (title.isEmpty) {
      final tMatch = RegExp(
        r'<title[^>]*>([\s\S]*?)</title>',
        caseSensitive: false,
      ).firstMatch(html);
      if (tMatch != null) {
        title = _decodeEntities(
          tMatch.group(1)!.replaceAll(RegExp(r'\s+'), ' ').trim(),
        );
      }
    }
    if (title.isEmpty) {
      title = resolvedHost.isNotEmpty ? resolvedHost : url;
    }
    final description =
        metaContent(['og:description', 'description', 'twitter:description']) ??
        '';
    return {
      'url': url,
      'host': resolvedHost,
      'title': title,
      'description': description,
    };
  }

  static String _decodeEntities(String s) {
    var out = s
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&mdash;', '—')
        .replaceAll('&ndash;', '–')
        .replaceAll('&laquo;', '«')
        .replaceAll('&raquo;', '»');
    out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1)!, radix: 16);
      return code == null ? m.group(0)! : String.fromCharCode(code);
    });
    out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1)!);
      return code == null ? m.group(0)! : String.fromCharCode(code);
    });
    return out;
  }
}
