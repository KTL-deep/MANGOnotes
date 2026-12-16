/// Coordinates use Dart/Flutter UTF-16 offsets, not folded-text offsets.
typedef NoteFindHit = ({int block, int? row, int? col, int start, int end});

List<NoteFindHit> findInNote(
  String title, List<Map<String, dynamic>> blocks, String query,
) {
  if (query.isEmpty) return [];
  final pattern = RegExp(RegExp.escape(query), caseSensitive: false, unicode: true);
  final hits = <NoteFindHit>[];
  void scan(String value, int block, [int? row, int? col]) {
    for (final m in pattern.allMatches(value)) {
      hits.add((block: block, row: row, col: col, start: m.start, end: m.end));
    }
  }

  scan(title, -1);
  for (var i = 0; i < blocks.length; i++) {
    final b = blocks[i];
    if (b['type'] == 'text' || b['type'] == 'check') {
      scan(b['text'] as String? ?? '', i);
    } else if (b['type'] == 'table' && b['cells'] is List) {
      final rows = b['cells'] as List;
      for (var r = 0; r < rows.length; r++) {
        final row = rows[r];
        if (row is! List) continue;
        for (var c = 0; c < row.length; c++) {
          scan(row[c]?.toString() ?? '', i, r, c);
        }
      }
    }
  }
  return hits;
}

String noteFindText(String title, List<Map<String, dynamic>> blocks, NoteFindHit hit) {
  if (hit.block < 0) return title;
  final b = blocks[hit.block];
  if (hit.row == null) return b['text'] as String? ?? '';
  return (b['cells'][hit.row][hit.col])?.toString() ?? '';
}

/// Apply from the end of the document so earlier offsets stay valid.
/// Keep each style's boundaries in the unchanged text; proportionally map
/// boundaries within replaced text into the replacement.
String replaceNoteHits(String title, List<Map<String, dynamic>> blocks,
    List<NoteFindHit> hits, String replacement) {
  for (final hit in hits.reversed) {
    final old = noteFindText(title, blocks, hit);
    final next = old.replaceRange(hit.start, hit.end, replacement);
    if (next == old) continue;
    if (hit.block < 0) {
      title = next;
    } else {
      final b = blocks[hit.block];
      if (hit.row != null) {
        b['cells'][hit.row][hit.col] = next;
      } else {
        b['text'] = next;
        final marks = b['marks'];
        if (marks is List) {
          int remap(int offset) {
            if (offset <= hit.start) return offset;
            if (offset >= hit.end) return offset + replacement.length - (hit.end - hit.start);
            var pos = (offset - hit.start) * replacement.length ~/ (hit.end - hit.start);
            if (pos > 0 && pos < replacement.length) {
              final here = replacement.codeUnitAt(pos);
              final prior = replacement.codeUnitAt(pos - 1);
              if (here >= 0xdc00 && here <= 0xdfff && prior >= 0xd800 && prior <= 0xdbff) pos++;
            }
            return hit.start + pos;
          }

          b['marks'] = [
            for (final m in marks)
              if (m is Map && m['a'] is int && m['b'] is int &&
                  remap(m['a'] as int) < remap(m['b'] as int))
                {...m, 'a': remap(m['a'] as int), 'b': remap(m['b'] as int)},
          ];
        }
      }
    }
  }
  return title;
}
