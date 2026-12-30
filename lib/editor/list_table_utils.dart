import 'table_clipboard.dart';

typedef PastedListPrefix = ({String kind, int length, int indent, bool done});

/// Pure deterministic utilities for multi-level lists, checklist sorting,
/// and table manipulation (rows, columns, styles, TSV/Excel paste, text conversion).
class ListUtils {
  static final _pastedPrefix = RegExp(
    r'^([ \t]*)(?:[-*+] \[([ xX])\]|([*+•◦▪☐☑—–-])|(\d+)[.)])[ \t]+(?=\S)',
  );

  static PastedListPrefix? detectPastedListPrefix(String line) {
    final hit = _pastedPrefix.firstMatch(line);
    if (hit == null) return null;
    final kind = switch ((hit[2], hit[3], hit[4])) {
      (final String _, _, _) || (_, '☐' || '☑', _) => 'check',
      (_, '—' || '–', _) => 'dash',
      (_, _, final String _) => 'number',
      _ => 'bullet',
    };
    return (
      kind: kind,
      length: hit.end,
      indent: (hit[1]!.replaceAll('\t', '  ').length ~/ 2).clamp(0, 5),
      done: hit[2]?.toLowerCase() == 'x' || hit[3] == '☑',
    );
  }

  /// Returns the 1-based ordinal for a numbered list block at [index],
  /// resetting cleanly whenever a non-numbered block or lower indent precedes it.
  static int numberFor(List<Map<String, dynamic>> blocks, int index) {
    if (index < 0 || index >= blocks.length) return 1;
    final current = blocks[index];
    if (current['list'] != 'number') return 1;
    final level = (current['indent'] as int? ?? 0);
    int count = 1;
    for (int i = index - 1; i >= 0; i--) {
      final b = blocks[i];
      if (b['type'] != 'text' || b['list'] != 'number') break;
      final bLevel = (b['indent'] as int? ?? 0);
      if (bLevel < level) break;
      if (bLevel == level) count++;
    }
    return count;
  }

  /// Returns a crisp bullet glyph by nesting depth.
  static String bulletGlyph(int indent) => switch (indent % 3) {
    0 => '•',
    1 => '◦',
    _ => '▪',
  };

  /// Moves block at [index] by [delta] (-1 up, +1 down), returning new index.
  static int moveBlock(List<Map<String, dynamic>> blocks, int index, int delta) {
    final target = index + delta;
    if (index < 0 || index >= blocks.length) return index;
    if (target < 0 || target >= blocks.length) return index;
    final item = blocks.removeAt(index);
    blocks.insert(target, item);
    return target;
  }

  /// Visual Markdown: consume only a completed marker, never the user's text.
  static ({String kind, int prefixLength})? detectAutoListPrefix(String line) {
    final hit = RegExp(r'^([-*+] \[([ xX])\] |[-*+] |[0-9]{1,9}[.)] )').firstMatch(line);
    if (hit == null) return null;
    final task = hit[2];
    return (kind: task != null ? (task == ' ' ? 'check' : 'checked')
        : RegExp(r'^[0-9]').hasMatch(line) ? 'number' : 'bullet',
        prefixLength: hit.end);
  }

}

class ChecklistUtils {
  /// Marks all checklist blocks in [blocks] as [done].
  static bool setAll(List<Map<String, dynamic>> blocks, bool done) {
    bool changed = false;
    for (final b in blocks) {
      if (b['type'] == 'check' && (b['done'] == true) != done) {
        b['done'] = done;
        changed = true;
      }
    }
    return changed;
  }

  static int _depth(Map<String, dynamic> block) =>
      (block['indent'] as num?)?.toInt() ?? 0;

  /// Render-only completion. A deeper block belongs to the nearest preceding
  /// shallower block, until a sibling or ancestor level is reached.
  /// Neither a child's own done flag nor persisted marks are modified.
  static Set<String> completedTextIds(List<Map<String, dynamic>> blocks) {
    final active = <int>[];
    final result = <String>{};
    for (final block in blocks) {
      final depth = _depth(block);
      while (active.isNotEmpty && active.last >= depth) {
        active.removeLast();
      }
      final own = block['type'] == 'check' && block['done'] == true;
      if ((own || active.isNotEmpty) &&
          (block['type'] == 'check' || block['type'] == 'text')) {
        result.add(block['id'] as String);
      }
      if (own) active.add(depth);
    }
    return result;
  }

  /// Stable partition of adjacent *sibling* checklists at the toggled depth.
  /// Move a task's entire subtree, including nested prose and mixed lists,
  /// never an isolated checkbox. Non-task sibling/ancestor blocks delimit runs.
  static bool sortContiguousRun(
    List<Map<String, dynamic>> blocks,
    int toggledIndex,
  ) {
    if (toggledIndex < 0 || toggledIndex >= blocks.length ||
        blocks[toggledIndex]['type'] != 'check') return false;
    final level = _depth(blocks[toggledIndex]);
    bool sibling(int i) => i >= 0 && i < blocks.length &&
        _depth(blocks[i]) == level && blocks[i]['type'] == 'check';
    int start = toggledIndex;
    while (start > 0) {
      int prev = start - 1;
      while (prev >= 0 && _depth(blocks[prev]) > level) {
        prev--;
      }
      if (!sibling(prev)) break;
      start = prev;
    }

    int end = start;
    final pending = <Map<String,dynamic>>[];
    final done = <Map<String,dynamic>>[];
    while (sibling(end)) {
      final root = end++;
      while (end < blocks.length && _depth(blocks[end]) > level) {
        end++;
      }
      (blocks[root]['done'] == true ? done : pending)
          .addAll(blocks.getRange(root,end));
    }
    final sorted = [...pending,...done];
    if (sorted.asMap().entries.every((entry) =>
        identical(entry.value,blocks[start+entry.key]))) return false;
    blocks.replaceRange(start,end,sorted);
    return true;
  }
}

class TableUtils {
  static List<List<String>> cellsOf(Map<String, dynamic> block) {
    final raw = block['cells'] as List;
    return [
      for (final r in raw)
        [for (final c in (r as List)) (c ?? '').toString()],
    ];
  }

  static void writeCells(
    Map<String, dynamic> block,
    List<List<String>> cells,
  ) {
    block['cells'] = [
      for (final r in cells) List<String>.from(r, growable: true),
    ];
  }

  static Map<String, Map<String, dynamic>> stylesOf(
    Map<String, dynamic> block,
  ) {
    final raw = block['cellStyles'];
    if (raw is! Map) return {};
    return {
      for (final e in raw.entries)
        e.key.toString(): Map<String, dynamic>.from(e.value as Map),
    };
  }

  static void writeStyles(
    Map<String, dynamic> block,
    Map<String, Map<String, dynamic>> styles,
  ) {
    if (styles.isEmpty) {
      block.remove('cellStyles');
    } else {
      block['cellStyles'] = styles;
    }
  }

  static String key(int r, int c) => '$r:$c';

  static Map<String, dynamic> cellStyle(
    Map<String, dynamic> block,
    int r,
    int c,
  ) {
    final raw = block['cellStyles'];
    if (raw is Map && raw[key(r, c)] is Map) {
      return Map<String, dynamic>.from(raw[key(r, c)] as Map);
    }
    return const {};
  }

  static void applyStyleToSelection(
    Map<String, dynamic> block,
    Iterable<(int, int)> coords, {
    bool? toggleBold,
    bool? toggleItalic,
    String? align,
    String? verticalAlign,
  }) {
    final list = coords.toList();
    if (list.isEmpty) return;
    final styles = stylesOf(block);
    final allBold = list.every((p) => styles[key(p.$1, p.$2)]?['bold'] == true);
    final allItalic = list.every(
      (p) => styles[key(p.$1, p.$2)]?['italic'] == true,
    );

    for (final p in list) {
      final k = key(p.$1, p.$2);
      final cur = Map<String, dynamic>.from(styles[k] ?? const {});
      if (toggleBold == true) {
        if (allBold) {
          cur.remove('bold');
        } else {
          cur['bold'] = true;
        }
      }
      if (toggleItalic == true) {
        if (allItalic) {
          cur.remove('italic');
        } else {
          cur['italic'] = true;
        }
      }
      if (align != null) {
        if (align == 'left') {
          cur.remove('align');
        } else {
          cur['align'] = align;
        }
      }
      if (verticalAlign == 'top') {
        cur.remove('verticalAlign');
      } else if (verticalAlign == 'middle' || verticalAlign == 'bottom') {
        cur['verticalAlign'] = verticalAlign;
      }
      if (cur.isEmpty) {
        styles.remove(k);
      } else {
        styles[k] = cur;
      }
    }
    writeStyles(block, styles);
  }

  static void insertRow(Map<String, dynamic> block, int atIndex) {
    final cells = cellsOf(block);
    if (cells.isEmpty) return;
    final colCount = cells.first.length;
    final idx = atIndex.clamp(0, cells.length);
    cells.insert(idx, List<String>.filled(colCount, '', growable: true));
    writeCells(block, cells);

    final oldStyles = stylesOf(block);
    final nextStyles = <String, Map<String, dynamic>>{};
    for (final entry in oldStyles.entries) {
      final parts = entry.key.split(':');
      final r = int.parse(parts[0]);
      final c = int.parse(parts[1]);
      nextStyles[key(r >= idx ? r + 1 : r, c)] = entry.value;
    }
    writeStyles(block, nextStyles);
  }

  static void insertColumn(Map<String, dynamic> block, int atIndex) {
    final cells = cellsOf(block);
    if (cells.isEmpty) return;
    final idx = atIndex.clamp(0, cells.first.length);
    for (final r in cells) {
      r.insert(idx, '');
    }
    writeCells(block, cells);

    final oldStyles = stylesOf(block);
    final nextStyles = <String, Map<String, dynamic>>{};
    for (final entry in oldStyles.entries) {
      final parts = entry.key.split(':');
      final r = int.parse(parts[0]);
      final c = int.parse(parts[1]);
      nextStyles[key(r, c >= idx ? c + 1 : c)] = entry.value;
    }
    writeStyles(block, nextStyles);
  }

  static bool removeRow(Map<String, dynamic> block, int rowIndex) {
    final cells = cellsOf(block);
    if (cells.length <= 1 || rowIndex < 0 || rowIndex >= cells.length) {
      return false;
    }
    cells.removeAt(rowIndex);
    writeCells(block, cells);

    final oldStyles = stylesOf(block);
    final nextStyles = <String, Map<String, dynamic>>{};
    for (final entry in oldStyles.entries) {
      final parts = entry.key.split(':');
      final r = int.parse(parts[0]);
      final c = int.parse(parts[1]);
      if (r == rowIndex) continue;
      nextStyles[key(r > rowIndex ? r - 1 : r, c)] = entry.value;
    }
    writeStyles(block, nextStyles);
    return true;
  }

  static bool removeColumn(Map<String, dynamic> block, int colIndex) {
    final cells = cellsOf(block);
    if (cells.isEmpty ||
        cells.first.length <= 1 ||
        colIndex < 0 ||
        colIndex >= cells.first.length) {
      return false;
    }
    for (final r in cells) {
      r.removeAt(colIndex);
    }
    writeCells(block, cells);

    final oldStyles = stylesOf(block);
    final nextStyles = <String, Map<String, dynamic>>{};
    for (final entry in oldStyles.entries) {
      final parts = entry.key.split(':');
      final r = int.parse(parts[0]);
      final c = int.parse(parts[1]);
      if (c == colIndex) continue;
      nextStyles[key(r, c > colIndex ? c - 1 : c)] = entry.value;
    }
    writeStyles(block, nextStyles);
    return true;
  }

  static bool moveRow(Map<String, dynamic> block, int from, int to) {
    final cells = cellsOf(block);
    if (from < 0 ||
        from >= cells.length ||
        to < 0 ||
        to >= cells.length ||
        from == to) {
      return false;
    }
    final moved = cells.removeAt(from);
    cells.insert(to, moved);
    writeCells(block, cells);

    final oldStyles = stylesOf(block);
    final nextStyles = <String, Map<String, dynamic>>{};
    int mapRow(int r) {
      if (r == from) return to;
      if (from < to && r > from && r <= to) return r - 1;
      if (to < from && r >= to && r < from) return r + 1;
      return r;
    }

    for (final entry in oldStyles.entries) {
      final parts = entry.key.split(':');
      final r = int.parse(parts[0]);
      final c = int.parse(parts[1]);
      nextStyles[key(mapRow(r), c)] = entry.value;
    }
    writeStyles(block, nextStyles);
    return true;
  }

  static bool moveColumn(Map<String, dynamic> block, int from, int to) {
    final cells = cellsOf(block);
    if (cells.isEmpty) return false;
    final colCount = cells.first.length;
    if (from < 0 ||
        from >= colCount ||
        to < 0 ||
        to >= colCount ||
        from == to) {
      return false;
    }
    for (final r in cells) {
      final v = r.removeAt(from);
      r.insert(to, v);
    }
    writeCells(block, cells);

    final oldStyles = stylesOf(block);
    final nextStyles = <String, Map<String, dynamic>>{};
    int mapCol(int c) {
      if (c == from) return to;
      if (from < to && c > from && c <= to) return c - 1;
      if (to < from && c >= to && c < from) return c + 1;
      return c;
    }

    for (final entry in oldStyles.entries) {
      final parts = entry.key.split(':');
      final r = int.parse(parts[0]);
      final c = int.parse(parts[1]);
      nextStyles[key(r, mapCol(c))] = entry.value;
    }
    writeStyles(block, nextStyles);
    return true;
  }

  /// Parse exact rectangular Excel TSV, including quoted multiline cells.
  static List<List<String>> parseTsv(String raw) =>
      parseTsvTable(raw, requireGrid: false)?.cells ?? const [];

  /// Pasting into an existing table accepts a single row/column and does not
  /// silently discard malformed input. Callers can preserve it as literal text.
  static bool pasteTsv(
    Map<String, dynamic> block,
    String tsv, {
    int startRow = 0,
    int startCol = 0,
  }) {
    final incoming = parseTsvTable(tsv, requireGrid: false);
    return incoming != null &&
        pasteTable(block, incoming, startRow: startRow, startCol: startCol);
  }

  /// Place verified cells at the selected anchor. Keep existing cell styles
  /// unless the rich incoming table provides an explicit supported style.
  static bool pasteTable(
    Map<String, dynamic> block,
    ClipboardTable incoming, {
    int startRow = 0,
    int startCol = 0,
  }) {
    final cells = cellsOf(block);
    final matrix = incoming.cells;
    if (startRow < 0 || startCol < 0 || cells.isEmpty ||
        cells.first.isEmpty || matrix.isEmpty || matrix.first.isEmpty ||
        matrix.any((r) => r.length != matrix.first.length)) return false;
    final curRows = cells.length;
    final curCols = cells.first.length;
    final neededRows = startRow + matrix.length;
    final neededCols = startCol + matrix.first.length;
    final targetRows = neededRows > curRows ? neededRows : curRows;
    final targetCols = neededCols > curCols ? neededCols : curCols;
    // New contents are bounded without reducing a previously large table.
    if (targetRows > (curRows > maxClipboardTableRows
            ? curRows : maxClipboardTableRows) ||
        targetCols > (curCols > maxClipboardTableColumns
            ? curCols : maxClipboardTableColumns) ||
        targetRows * targetCols >
            (curRows * curCols > maxClipboardTableCells
                ? curRows * curCols : maxClipboardTableCells)) return false;
    for (final r in cells) {
      while (r.length < targetCols) {
        r.add('');
      }
    }
    while (cells.length < targetRows) {
      cells.add(List<String>.filled(targetCols, '', growable: true));
    }
    final styles = stylesOf(block);
    for (var r = 0; r < matrix.length; r++) {
      for (var c = 0; c < matrix[r].length; c++) {
        cells[startRow + r][startCol + c] = matrix[r][c];
        final incomingStyle = incoming.cellStyles[key(r,c)];
        if (incomingStyle != null && incomingStyle.isNotEmpty) {
          styles[key(startRow + r,startCol + c)] = {
            ...?styles[key(startRow + r,startCol + c)],
            ...incomingStyle,
          };
        }
      }
    }
    writeCells(block, cells);
    writeStyles(block, styles);
    return true;
  }

  static String encodeTsvCell(String value) =>
      value.contains(RegExp(r'["\t\r\n]'))
          ? '"${value.replaceAll('"', '""')}"'
          : value;

  static String exportTsv(
    List<List<String>> cells, {
    int? r1,
    int? r2,
    int? c1,
    int? c2,
  }) {
    if (cells.isEmpty) return '';
    final startR = (r1 ?? 0).clamp(0, cells.length - 1);
    final endR = (r2 ?? cells.length - 1).clamp(startR, cells.length - 1);
    final startC = (c1 ?? 0).clamp(0, cells.first.length - 1);
    final endC = (c2 ?? cells.first.length - 1).clamp(
      startC,
      cells.first.length - 1,
    );
    return [
      for (int r = startR; r <= endR; r++)
        [
          for (int c = startC; c <= endC; c++)
            encodeTsvCell(cells[r][c]),
        ].join('\t'),
    ].join('\n');
  }

  static String htmlCellText(String value, Map<String, dynamic> style) {
    var text = value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\n', '<br>');
    if (style['bold'] == true) text = '<b>$text</b>';
    if (style['italic'] == true) text = '<i>$text</i>';
    return text;
  }

  static String htmlCellAttributes(Map<String, dynamic> style, String value) {
    final align = style['align'];
    final css = StringBuffer();
    if (value.contains('\t') || value.contains('  ') || value.trim() != value) {
      css.write('white-space:pre-wrap;');
    }
    if (const {'left','center','right'}.contains(align)) {
      css.write('text-align:$align;');
    }
    final vertical = style['verticalAlign'];
    css.write('vertical-align:${const {'top','middle','bottom'}.contains(vertical) ? vertical : 'top'};');
    return ' style="$css"';
  }

  static String exportHtml(
    List<List<String>> cells, {
    Map<String, Map<String, dynamic>> cellStyles = const {},
    int? r1,
    int? r2,
    int? c1,
    int? c2,
  }) {
    if (cells.isEmpty) return '';
    final startR = (r1 ?? 0).clamp(0, cells.length - 1);
    final endR = (r2 ?? cells.length - 1).clamp(startR, cells.length - 1);
    final startC = (c1 ?? 0).clamp(0, cells.first.length - 1);
    final endC = (c2 ?? cells.first.length - 1).clamp(
      startC,
      cells.first.length - 1,
    );
    final buf = StringBuffer('<table>');
    for (int r = startR; r <= endR; r++) {
      buf.write('<tr>');
      for (int c = startC; c <= endC; c++) {
        final tag = r == 0 ? 'th' : 'td';
        final style = cellStyles[key(r,c)] ?? const <String,dynamic>{};
        buf.write('<$tag${htmlCellAttributes(style,cells[r][c])}>${htmlCellText(cells[r][c],style)}</$tag>');
      }
      buf.write('</tr>');
    }
    buf.write('</table>');
    return buf.toString();
  }

  /// Converts plain text (tab-, pipe-, or semicolon-separated, or plain lines) into table cells.
  static List<List<String>> textToCells(String text) {
    final lines = text
        .replaceAll('\r\n', '\n')
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) {
      return [
        ['', ''],
        ['', ''],
      ];
    }
    final String sep = lines.any((l) => l.contains('\t'))
        ? '\t'
        : lines.any((l) => l.contains('|'))
        ? '|'
        : lines.any((l) => l.contains(';'))
        ? ';'
        : '';
    final rows = <List<String>>[
      for (final l in lines)
        sep.isEmpty
            ? [l]
            : l
                  .split(sep)
                  .map((s) => s.trim())
                  .where((s) => !(sep == '|' && s.isEmpty))
                  .toList(),
    ];
    final maxCols = rows
        .map((r) => r.length)
        .reduce((a, b) => a > b ? a : b)
        .clamp(1, 20);
    return [
      for (final r in rows)
        [...r, for (int i = r.length; i < maxCols; i++) ''],
    ];
  }

  /// Converts table cells back into clean tab-separated plain text lines.
  static String cellsToText(List<List<String>> cells) => [
    for (final r in cells)
      r.map((c) => c.replaceAll('\n', ' ').trim()).join('\t'),
  ].join('\n');
}
