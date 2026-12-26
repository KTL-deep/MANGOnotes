/// The global note search uses case-insensitive AND substring matching.
/// Keep tokenization and presentation together; do not broaden the matcher.
typedef SearchRange = ({int start, int end});

class SearchQuery {
  SearchQuery(String query)
      : words = query.trim().isEmpty
            ? const []
            : query.toLowerCase().trim().split(RegExp(r'\s+')).toSet().toList();

  final List<String> words;
  bool get isEmpty => words.isEmpty;

  bool matches(String value) {
    final lower = value.toLowerCase();
    return words.every(lower.contains);
  }

  /// Merged, original UTF-16 ranges, including overlapping search terms.
  List<SearchRange> ranges(String value) {
    if (isEmpty || value.isEmpty) return const [];
    final lower = value.toLowerCase();
    // In case a Unicode lowercase mapping changes length, project each
    // folded character back onto the original rune; never split a surrogate.
    List<SearchRange>? offsets;
    if (lower.length != value.length) {
      final mapping = <SearchRange>[];
      final folded = StringBuffer();
      var pos = 0;
      for (final rune in value.runes) {
        final raw = String.fromCharCode(rune);
        final part = raw.toLowerCase();
        folded.write(part);
        for (var i = 0; i < part.length; i++) {
          mapping.add((start: pos, end: pos + raw.length));
        }
        pos += raw.length;
      }
      if (folded.toString() != lower) return const [];
      offsets = mapping;
    }
    final hits = <SearchRange>[];
    for (final word in words) {
      var from = 0;
      SearchRange? pending;
      while (from < lower.length) {
        final at = lower.indexOf(word, from);
        if (at < 0) break;
        final end = at + word.length;
        final next = (start: offsets?[at].start ?? at,
          end: offsets?[end - 1].end ?? end);
        if (pending != null && next.start <= pending.end) {
          pending = (start: pending.start, end: next.end > pending.end ? next.end : pending.end);
        } else {
          if (pending != null) hits.add(pending);
          pending = next;
        }
        from = at + 1;
      }
      if (pending != null) hits.add(pending);
    }
    hits.sort((a, b) => a.start.compareTo(b.start));
    final merged = <SearchRange>[];
    for (final hit in hits) {
      if (merged.isNotEmpty && hit.start <= merged.last.end) {
        final previous = merged.removeLast();
        merged.add((start: previous.start,
            end: previous.end > hit.end ? previous.end : hit.end));
      } else {
        merged.add(hit);
      }
    }
    return merged;
  }

  /// Binary lookup for the sorted, nonoverlapping ranges; rich-text rendering
  /// may query thousands of boundaries and must not scan every match each time.
  static bool containsOffset(List<SearchRange> hits, int offset) {
    var lo = 0;
    var hi = hits.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (hits[mid].end <= offset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo < hits.length && hits[lo].start <= offset;
  }

  /// Keep the first actual body/tag/file/link hit visible even if it is
  /// thousands of characters past the ordinary preview. Prefer a little
  /// leading context and never cut a surrogate pair.
  String snippet(String title, String preview, String Function() fullPreview) {
    if (isEmpty) return preview;
    var candidate = preview;
    var hits = ranges(candidate);
    final titleHits = ranges(title);
    if (hits.isEmpty && matches(title) && titleHits.isNotEmpty && titleHits.last.end <= 35) {
      return preview;
    }
    if (hits.isEmpty) {
      candidate = fullPreview();
      hits = ranges(candidate);
      if (hits.isEmpty && titleHits.isNotEmpty && titleHits.last.end > 35) {
        candidate = title;
        hits = titleHits.where((hit) => hit.end > 35).toList();
      }
    }
    if (hits.isEmpty) return preview;
    final first = hits.first.start;
    var start = first > 12 ? first - 12 : 0;
    if (start > 0) {
      final unit = candidate.codeUnitAt(start);
      if (unit >= 0xdc00 && unit <= 0xdfff) start--;
    }
    final tail = String.fromCharCodes(candidate.substring(start).runes.take(240));
    return start == 0 ? tail : '…$tail';
  }
}
