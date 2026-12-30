import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../library.dart';
import '../data/search_query.dart';
import '../ui/search_highlight.dart';
import '../platform.dart';
import 'list_table_utils.dart';
import 'table_clipboard.dart';
import 'selection_menu.dart';

/// Full-featured interactive table block supporting cell/range/row/column/all
/// selection, keyboard navigation (Tab auto-row, Shift+Tab, Alt+Enter,
/// Ctrl+Alt+Arrows), per-cell formatting, Excel TSV paste/copy, and text conversion.
class TableBlockWidget extends StatefulWidget {
  final Map<String, dynamic> block;
  final Library lib;
  final int restoreVersion;
  final VoidCallback onChanged;
  final VoidCallback onConvertToText;
  final Set<(int, int)> findCells;
  final SearchQuery? globalSearch;

  const TableBlockWidget({
    super.key,
    required this.block,
    required this.lib,
    required this.restoreVersion,
    required this.onChanged,
    required this.onConvertToText,
    this.findCells = const {},
    this.globalSearch,
  });

  @override
  State<TableBlockWidget> createState() => TableBlockWidgetState();
}

class TableBlockWidgetState extends State<TableBlockWidget> {
  int anchorRow = 0;
  int anchorCol = 0;
  int endRow = 0;
  int endCol = 0;
  int _structureVersion = 0;

  final Map<String, SearchHighlightController> _controllers = {};
  final Map<String, FocusNode> _focuses = {};

  Library get lib => widget.lib;
  String get blockId => widget.block['id'] as String;
  List<dynamic> get rawCells => widget.block['cells'] as List;
  int get rowCount => rawCells.length;
  int get colCount => rawCells.isEmpty ? 0 : (rawCells.first as List).length;

  int get minRow => math.min(anchorRow, endRow).clamp(0, math.max(0, rowCount - 1));
  int get maxRow => math.max(anchorRow, endRow).clamp(0, math.max(0, rowCount - 1));
  int get minCol => math.min(anchorCol, endCol).clamp(0, math.max(0, colCount - 1));
  int get maxCol => math.max(anchorCol, endCol).clamp(0, math.max(0, colCount - 1));

  bool isCellSelected(int r, int c) =>
      r >= minRow && r <= maxRow && c >= minCol && c <= maxCol;

  List<(int, int)> selectedCoords() => [
    for (int r = minRow; r <= maxRow; r++)
      for (int c = minCol; c <= maxCol; c++) (r, c),
  ];

  void _clampSelection() {
    if (rowCount == 0 || colCount == 0) return;
    anchorRow = anchorRow.clamp(0, rowCount - 1);
    endRow = endRow.clamp(0, rowCount - 1);
    anchorCol = anchorCol.clamp(0, colCount - 1);
    endCol = endCol.clamp(0, colCount - 1);
  }

  SearchHighlightController _ctrlFor(int r, int c) {
    final k = '$r:$c';
    final text = (rawCells[r] as List)[c]?.toString() ?? '';
    final existing = _controllers[k];
    if (existing != null) {
      if (existing.text != text) {
        existing.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      }
      return existing;
    }
    final ctrl = SearchHighlightController(text: text);
    _controllers[k] = ctrl;
    return ctrl;
  }

  FocusNode _focusFor(int r, int c) {
    final k = '$r:$c';
    return _focuses.putIfAbsent(k, () {
      final node = FocusNode(
        debugLabel: 'tbl-$blockId-$r-$c',
        onKeyEvent: (_, event) => _handleCellKey(r, c, event),
      );
      node.addListener(() {
        if (node.hasFocus && mounted) {
          if (anchorRow != r || anchorCol != c) {
            setState(() {
              anchorRow = r;
              anchorCol = c;
              endRow = r;
              endCol = c;
            });
          }
        }
      });
      return node;
    });
  }

  void _resetControllers() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _controllers.clear();
    for (final f in _focuses.values) {
      f.dispose();
    }
    _focuses.clear();
    _structureVersion++;
    _clampSelection();
  }

  void _focusCell(int r, int c) {
    _clampSelection();
    final rr = r.clamp(0, rowCount - 1);
    final cc = c.clamp(0, colCount - 1);
    setState(() {
      anchorRow = rr;
      anchorCol = cc;
      endRow = rr;
      endCol = cc;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctrl = _ctrlFor(rr, cc);
      ctrl.selection = TextSelection.collapsed(offset: ctrl.text.length);
      _focusFor(rr, cc).requestFocus();
    });
  }

  KeyEventResult _handleCellKey(int r, int c, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final ctrlPressed = HardwareKeyboard.instance.isControlPressed;
    final altPressed = HardwareKeyboard.instance.isAltPressed;
    final shiftPressed = HardwareKeyboard.instance.isShiftPressed;

    if (ctrlPressed && !altPressed && !shiftPressed &&
        event.logicalKey == LogicalKeyboardKey.keyV) {
      if (event is KeyDownEvent) unawaited(_pasteClipboardAt(r,c));
      return KeyEventResult.handled;
    }

    // Alt + Enter -> newline inside cell
    if (altPressed && !ctrlPressed && event.logicalKey == LogicalKeyboardKey.enter) {
      final ctrl = _ctrlFor(r, c);
      final sel = ctrl.selection;
      final a = sel.isValid ? sel.start : ctrl.text.length;
      final b = sel.isValid ? sel.end : ctrl.text.length;
      final next = ctrl.text.replaceRange(a, b, '\n');
      ctrl.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: a + 1),
      );
      (rawCells[r] as List)[c] = next;
      widget.onChanged();
      return KeyEventResult.handled;
    }

    // Ctrl + Alt + Arrows -> insert row/col relative to active cell
    if (ctrlPressed && altPressed) {
      if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
        insertRowAt(r);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
        insertRowAt(r + 1);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
        insertColumnAt(c);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
        insertColumnAt(c + 1);
        return KeyEventResult.handled;
      }
    }

    // Tab / Shift+Tab cell navigation + auto-add row on leaving last cell
    if (event.logicalKey == LogicalKeyboardKey.tab && !ctrlPressed && !altPressed) {
      tabStep(fromRow: r, fromCol: c, reverse: shiftPressed);
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  /// Advances cell focus via Tab / Shift+Tab, appending a new row when
  /// stepping past the very last cell of the table.
  void tabStep({int? fromRow, int? fromCol, bool reverse = false}) {
    final int r = (fromRow ?? anchorRow).clamp(0, math.max(0, rowCount - 1)).toInt();
    final int c = (fromCol ?? anchorCol).clamp(0, math.max(0, colCount - 1)).toInt();
    if (reverse) {
      if (c > 0) {
        _focusCell(r, c - 1);
      } else if (r > 0) {
        _focusCell(r - 1, colCount - 1);
      }
    } else {
      if (c + 1 < colCount) {
        _focusCell(r, c + 1);
      } else if (r + 1 < rowCount) {
        _focusCell(r + 1, 0);
      } else {
        insertRowAt(rowCount, focusRow: rowCount, focusCol: 0);
      }
    }
  }

  void insertRowAt(int index, {int? focusRow, int? focusCol}) {
    setState(() {
      TableUtils.insertRow(widget.block, index);
      _resetControllers();
    });
    widget.onChanged();
    if (focusRow != null) {
      _focusCell(focusRow, focusCol ?? anchorCol);
    }
  }

  // Compact rails are real layout dimensions, not just thinner glyphs.
  static const double _rowSelectionRailWidth = 14;
  static const double _columnSelectionRailHeight = 12;
  static const double _tableWidthResizeZone = 12;
  static const double _defaultColWidth = 165.0;
  static const double _minColWidth = 72.0;
  static const double _maxColWidth = 540.0;
  double? _lastAvailableWidth;

  List<double> _colWidths([double? availableWidth]) {
    final effWidth = availableWidth ?? _lastAvailableWidth;
    final raw = widget.block['colWidths'];
    final widths = <double>[];
    if (raw is List && raw.isNotEmpty) {
      for (final item in raw) {
        if (item is num) {
          widths.add(item.toDouble().clamp(_minColWidth, _maxColWidth));
        }
      }
    } else if (effWidth != null && effWidth.isFinite && colCount > 0) {
      // By default, fit the table cleanly to the available screen/editor width.
      const handlesReserve = _rowSelectionRailWidth + _tableWidthResizeZone + 4;
      final targetCol = ((effWidth - handlesReserve) / colCount)
          .clamp(_minColWidth, _maxColWidth);
      return List<double>.filled(colCount, targetCol);
    }
    while (widths.length < colCount) {
      widths.add(_defaultColWidth);
    }
    if (widths.length > colCount) {
      widths.removeRange(colCount, widths.length);
    }
    return widths;
  }

  void _saveColWidths(List<double> widths) {
    widget.block['colWidths'] = [
      for (final w in widths) double.parse(w.toStringAsFixed(1)),
    ];
  }

  void resizeColumn(int colIndex, double delta) {
    if (colIndex < 0 || colIndex >= colCount) return;
    final widths = _colWidths();
    final next = (widths[colIndex] + delta).clamp(_minColWidth, _maxColWidth);
    if ((next - widths[colIndex]).abs() < 0.25) return;
    setState(() {
      widths[colIndex] = next;
      _saveColWidths(widths);
    });
  }

  void resizeTableWidth(double delta) {
    if (colCount <= 0) return;
    final widths = _colWidths();
    final perCol = delta / colCount;
    bool changed = false;
    for (int i = 0; i < widths.length; i++) {
      final next = (widths[i] + perCol).clamp(_minColWidth, _maxColWidth);
      if ((next - widths[i]).abs() >= 0.25) {
        widths[i] = next;
        changed = true;
      }
    }
    if (!changed) return;
    setState(() {
      _saveColWidths(widths);
    });
  }

  void resetTableWidths() {
    setState(() {
      widget.block.remove('colWidths');
    });
    widget.onChanged();
  }

  void insertColumnAt(int index, {int? focusRow, int? focusCol}) {
    setState(() {
      final widths = _colWidths();
      final idx = index.clamp(0, widths.length);
      TableUtils.insertColumn(widget.block, index);
      if (widget.block['colWidths'] is List) {
        widths.insert(idx, _defaultColWidth);
        _saveColWidths(widths);
      }
      _resetControllers();
    });
    widget.onChanged();
    if (focusCol != null) {
      _focusCell(focusRow ?? anchorRow, focusCol);
    }
  }

  void removeActiveRow() {
    if (rowCount <= 1) return;
    setState(() {
      TableUtils.removeRow(widget.block, anchorRow);
      _resetControllers();
    });
    widget.onChanged();
  }

  void removeActiveColumn() {
    if (colCount <= 1) return;
    setState(() {
      final widths = _colWidths();
      final rm = anchorCol.clamp(0, widths.length - 1);
      TableUtils.removeColumn(widget.block, anchorCol);
      if (widget.block['colWidths'] is List && rm < widths.length) {
        widths.removeAt(rm);
        _saveColWidths(widths);
      }
      _resetControllers();
    });
    widget.onChanged();
  }

  void moveActiveRow(int delta) {
    final target = anchorRow + delta;
    if (target < 0 || target >= rowCount) return;
    setState(() {
      TableUtils.moveRow(widget.block, anchorRow, target);
      anchorRow = target;
      endRow = target;
      _resetControllers();
    });
    widget.onChanged();
  }

  void moveActiveColumn(int delta) {
    final target = anchorCol + delta;
    if (target < 0 || target >= colCount) return;
    setState(() {
      final widths = _colWidths();
      TableUtils.moveColumn(widget.block, anchorCol, target);
      if (widget.block['colWidths'] is List &&
          anchorCol < widths.length &&
          target < widths.length) {
        final w = widths.removeAt(anchorCol);
        widths.insert(target, w);
        _saveColWidths(widths);
      }
      anchorCol = target;
      endCol = target;
      _resetControllers();
    });
    widget.onChanged();
  }

  void selectAll() {
    setState(() {
      anchorRow = 0;
      anchorCol = 0;
      endRow = math.max(0, rowCount - 1);
      endCol = math.max(0, colCount - 1);
    });
  }

  void selectRow(int r) {
    final shift = HardwareKeyboard.instance.isShiftPressed;
    setState(() {
      if (!shift) {
        anchorRow = r;
        endRow = r;
      } else {
        endRow = r;
      }
      anchorCol = 0;
      endCol = math.max(0, colCount - 1);
    });
  }

  void selectColumn(int c) {
    final shift = HardwareKeyboard.instance.isShiftPressed;
    setState(() {
      if (!shift) {
        anchorCol = c;
        endCol = c;
      } else {
        endCol = c;
      }
      anchorRow = 0;
      endRow = math.max(0, rowCount - 1);
    });
  }

  Future<void> copySelection({bool entireTable = false}) async {
    final matrix = TableUtils.cellsOf(widget.block);
    final tsv = entireTable
        ? TableUtils.exportTsv(matrix)
        : TableUtils.exportTsv(
            matrix,
            r1: minRow,
            r2: maxRow,
            c1: minCol,
            c2: maxCol,
          );
    final styles = TableUtils.stylesOf(widget.block);
    final html = entireTable
        ? TableUtils.exportHtml(matrix,cellStyles: styles)
        : TableUtils.exportHtml(
            matrix,
            cellStyles: styles,
            r1: minRow,
            r2: maxRow,
            c1: minCol,
            c2: maxCol,
          );
    await Native.writeClipboardRich(tsv, html: html);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            lib.t('Table copied to clipboard', 'Таблица скопирована в буфер'),
          ),
          duration: const Duration(seconds: 1),
        ),
      );
    }
  }

  Future<void> pasteFromExcel() =>
      _pasteClipboardAt(anchorRow, anchorCol, explicit: true);

  Future<void> _pasteClipboardAt(int r, int c, {bool explicit = false}) async {
    final block = widget.block;
    final restore = widget.restoreVersion;
    final structure = _structureVersion;
    final controller = _ctrlFor(r,c);
    final before = controller.value;
    final origin = (anchorRow, anchorCol, endRow, endCol);
    final clip = await Native.readClipboardRich();
    if (!mounted || !identical(widget.block,block) ||
        widget.restoreVersion != restore || _structureVersion != structure ||
        (anchorRow, anchorCol, endRow, endCol) != origin ||
        controller.value != before) return;
    final html = clip.html;
    final hasHtmlTable = html != null &&
        RegExp(r'<table\b',caseSensitive:false).hasMatch(html);
    final incoming = hasHtmlTable
        ? parseHtmlTable(html, plainText: clip.text)
        : ((explicit || clip.text.contains('\t'))
            ? parseTsvTable(clip.text,requireGrid:false)
            : null);
    if (incoming != null &&
        (explicit || hasHtmlTable ||
            incoming.cells.length * incoming.cells.first.length > 1) &&
        TableUtils.pasteTable(block,incoming,startRow:r,startCol:c)) {
      setState(_resetControllers);
      widget.onChanged();
      _focusCell(r,c);
      return;
    }
    // A non-table or unsupported fragment remains literal. Do not lose data
    // because parsing failed, or because a grid would exceed table bounds.
    final text = clip.text.isNotEmpty ? clip.text : html ?? '';
    if (text.isEmpty) return;
    final selection = before.selection;
    final start = selection.isValid ? selection.start : before.text.length;
    final end = selection.isValid ? selection.end : start;
    final next = before.text.replaceRange(start,end,text);
    controller.value = TextEditingValue(text:next,
        selection:TextSelection.collapsed(offset:start+text.length));
    (rawCells[r] as List)[c] = next;
    widget.onChanged();
  }

  void _applyFormatting({bool? bold, bool? italic, String? align}) {
    setState(() {
      TableUtils.applyStyleToSelection(
        widget.block,
        selectedCoords(),
        toggleBold: bold,
        toggleItalic: italic,
        align: align,
      );
    });
    widget.onChanged();
  }

  @override
  void didUpdateWidget(covariant TableBlockWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.restoreVersion != widget.restoreVersion) {
      _resetControllers();
    } else {
      _clampSelection();
    }
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    for (final f in _focuses.values) {
      f.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    _clampSelection();
    final activeStyle = TableUtils.cellStyle(widget.block, anchorRow, anchorCol);
    final multiSelection = maxRow > minRow || maxCol > minCol;

    return LayoutBuilder(
      builder: (context, constraints) {
        _lastAvailableWidth = constraints.maxWidth;
        final widths = _colWidths(constraints.maxWidth);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: IntrinsicHeight(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Table(
                      key: ValueKey(
                        '$blockId-${widget.restoreVersion}-$_structureVersion',
                      ),
                      columnWidths: {
                        0: const FixedColumnWidth(_rowSelectionRailWidth),
                        for (int c = 0; c < colCount; c++)
                          c + 1: FixedColumnWidth(widths[c]),
                      },
                  border: TableBorder.all(
                    color: cs.outlineVariant.withValues(alpha: .75),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  children: [
                    // Column selection handle header row + per-column width drag handle
                    TableRow(
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerLow.withValues(alpha: .85),
                      ),
                      children: [
                        Tooltip(
                          message: lib.t(
                            'Select entire table',
                            'Выделить всю таблицу',
                          ),
                          child: InkWell(
                            key: ValueKey('tbl-all-$blockId'),
                            onTap: selectAll,
                            child: SizedBox(
                              height: _columnSelectionRailHeight,
                              child: Icon(
                                Icons.select_all,
                                size: 11,
                                color: (minRow == 0 &&
                                        maxRow == rowCount - 1 &&
                                        minCol == 0 &&
                                        maxCol == colCount - 1)
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                        for (int c = 0; c < colCount; c++)
                          SizedBox(
                            height: _columnSelectionRailHeight,
                            child: Stack(
                              children: [
                                Positioned.fill(
                                  child: Tooltip(
                                    message: lib.t(
                                      'Select column ${c + 1}',
                                      'Выделить столбец ${c + 1}',
                                    ),
                                    child: InkWell(
                                      key: ValueKey('tbl-col-$blockId-$c'),
                                      onTap: () => selectColumn(c),
                                      child: Container(
                                        alignment: Alignment.center,
                                        color: (minRow == 0 &&
                                                maxRow == rowCount - 1 &&
                                                c >= minCol &&
                                                c <= maxCol)
                                            ? cs.primary.withValues(alpha: .16)
                                            : null,
                                        child: Container(
                                          width: 24,
                                          height: 3,
                                          decoration: BoxDecoration(
                                            color: c >= minCol && c <= maxCol
                                                ? cs.primary
                                                : cs.outlineVariant,
                                            borderRadius: BorderRadius.circular(
                                              2,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                Positioned(
                                  right: 0,
                                  top: 0,
                                  bottom: 0,
                                  width: 10,
                                  child: Tooltip(
                                    message: lib.t(
                                      'Drag to resize column',
                                      'Потяните для изменения ширины столбца',
                                    ),
                                    child: MouseRegion(
                                      cursor: SystemMouseCursors.resizeColumn,
                                      child: GestureDetector(
                                        key: ValueKey(
                                          'tbl-col-resize-$blockId-$c',
                                        ),
                                        behavior: HitTestBehavior.opaque,
                                        onHorizontalDragUpdate: (d) =>
                                            resizeColumn(c, d.delta.dx),
                                        onHorizontalDragEnd: (_) =>
                                            widget.onChanged(),
                                        child: Align(
                                          alignment: Alignment.centerRight,
                                          child: Container(
                                            width: 2,
                                            height: 12,
                                            margin: const EdgeInsets.only(
                                              right: 1,
                                            ),
                                            decoration: BoxDecoration(
                                              color: cs.outlineVariant
                                                  .withValues(alpha: .8),
                                              borderRadius:
                                                  BorderRadius.circular(2),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    // Data rows
                    for (int r = 0; r < rowCount; r++)
                      TableRow(
                        decoration: BoxDecoration(
                          color: r == 0 ? cs.surfaceContainerLow : null,
                        ),
                        children: [
                          Tooltip(
                            message: lib.t(
                              'Select row ${r + 1}',
                              'Выделить строку ${r + 1}',
                            ),
                            child: InkWell(
                              key: ValueKey('tbl-row-$blockId-$r'),
                              onTap: () => selectRow(r),
                              child: Container(
                                height: 40,
                                alignment: Alignment.center,
                                color: (minCol == 0 &&
                                        maxCol == colCount - 1 &&
                                        r >= minRow &&
                                        r <= maxRow)
                                    ? cs.primary.withValues(alpha: .16)
                                    : null,
                                child: Container(
                                  width: 3,
                                  height: 18,
                                  decoration: BoxDecoration(
                                    color: r >= minRow && r <= maxRow
                                        ? cs.primary
                                        : cs.outlineVariant,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          for (int c = 0; c < colCount; c++)
                            _buildCell(r, c, cs),
                        ],
                      ),
                  ],
                ),
                Tooltip(
                  message: lib.t(
                    'Drag to resize table width (double-click to reset)',
                    'Потяните для изменения ширины таблицы (двойной клик — сброс)',
                  ),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.resizeLeftRight,
                    child: GestureDetector(
                      key: ValueKey('tbl-width-resize-$blockId'),
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragUpdate: (d) =>
                          resizeTableWidth(d.delta.dx),
                      onHorizontalDragEnd: (_) => widget.onChanged(),
                      onDoubleTap: resetTableWidths,
                      child: Container(
                        width: _tableWidthResizeZone,
                        alignment: Alignment.center,
                        child: Container(
                          width: 3,
                          height: 28,
                          decoration: BoxDecoration(
                            color: cs.outlineVariant.withValues(alpha: .8),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 2,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton.icon(
              onPressed: () => insertRowAt(rowCount),
              icon: const Icon(Icons.add, size: 13),
              label: Text(
                lib.t('Row', 'Строка'),
                style: const TextStyle(fontSize: 11),
              ),
            ),
            TextButton.icon(
              onPressed: () => insertColumnAt(colCount),
              icon: const Icon(Icons.add, size: 13),
              label: Text(
                lib.t('Column', 'Столбец'),
                style: const TextStyle(fontSize: 11),
              ),
            ),
            if (rowCount > 1)
              IconButton(
                tooltip: lib.t('Remove row', 'Удалить строку'),
                onPressed: removeActiveRow,
                icon: const Icon(Icons.remove, size: 14),
              ),
            if (colCount > 1)
              IconButton(
                tooltip: lib.t('Remove column', 'Удалить столбец'),
                onPressed: removeActiveColumn,
                icon: const Icon(Icons.view_column_outlined, size: 14),
              ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: lib.t('Bold cell', 'Жирный в ячейке'),
              onPressed: () => _applyFormatting(bold: true),
              icon: const Icon(Icons.format_bold, size: 15),
              style: IconButton.styleFrom(
                foregroundColor: activeStyle['bold'] == true
                    ? cs.primary
                    : cs.onSurfaceVariant,
              ),
            ),
            IconButton(
              tooltip: lib.t('Italic cell', 'Курсив в ячейке'),
              onPressed: () => _applyFormatting(italic: true),
              icon: const Icon(Icons.format_italic, size: 15),
              style: IconButton.styleFrom(
                foregroundColor: activeStyle['italic'] == true
                    ? cs.primary
                    : cs.onSurfaceVariant,
              ),
            ),
            IconButton(
              tooltip: lib.t('Align center', 'По центру'),
              onPressed: () => _applyFormatting(
                align: activeStyle['align'] == 'center' ? 'left' : 'center',
              ),
              icon: const Icon(Icons.format_align_center, size: 15),
              style: IconButton.styleFrom(
                foregroundColor: activeStyle['align'] == 'center'
                    ? cs.primary
                    : cs.onSurfaceVariant,
              ),
            ),
            PopupMenuButton<String>(
              key: ValueKey('tbl-menu-$blockId'),
              tooltip: lib.t('Table actions', 'Действия с таблицей'),
              icon: const Icon(Icons.more_horiz, size: 16),
              onSelected: (v) async {
                switch (v) {
                  case 'row_above':
                    insertRowAt(anchorRow);
                  case 'row_below':
                    insertRowAt(anchorRow + 1);
                  case 'col_left':
                    insertColumnAt(anchorCol);
                  case 'col_right':
                    insertColumnAt(anchorCol + 1);
                  case 'row_up':
                    moveActiveRow(-1);
                  case 'row_down':
                    moveActiveRow(1);
                  case 'col_move_left':
                    moveActiveColumn(-1);
                  case 'col_move_right':
                    moveActiveColumn(1);
                  case 'copy_sel':
                    await copySelection(entireTable: !multiSelection);
                  case 'paste_tsv':
                    await pasteFromExcel();
                  case 'reset_width':
                    resetTableWidths();
                  case 'to_text':
                    widget.onConvertToText();
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'row_above',
                  child: Text(
                    lib.t(
                      'Insert row above',
                      'Строка сверху',
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'row_below',
                  child: Text(
                    lib.t(
                      'Insert row below',
                      'Строка снизу',
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'col_left',
                  child: Text(
                    lib.t(
                      'Insert column left',
                      'Столбец слева',
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'col_right',
                  child: Text(
                    lib.t(
                      'Insert column right',
                      'Столбец справа',
                    ),
                  ),
                ),
                const PopupMenuDivider(),
                if (anchorRow > 0)
                  PopupMenuItem(
                    value: 'row_up',
                    child: Text(lib.t('Move row up', 'Переместить строку вверх')),
                  ),
                if (anchorRow < rowCount - 1)
                  PopupMenuItem(
                    value: 'row_down',
                    child: Text(
                      lib.t('Move row down', 'Переместить строку вниз'),
                    ),
                  ),
                if (anchorCol > 0)
                  PopupMenuItem(
                    value: 'col_move_left',
                    child: Text(
                      lib.t('Move column left', 'Переместить столбец влево'),
                    ),
                  ),
                if (anchorCol < colCount - 1)
                  PopupMenuItem(
                    value: 'col_move_right',
                    child: Text(
                      lib.t('Move column right', 'Переместить столбец вправо'),
                    ),
                  ),
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: 'copy_sel',
                  child: Text(
                    lib.t(
                      multiSelection ? 'Copy selected cells' : 'Copy table',
                      multiSelection
                          ? 'Копировать выделенные ячейки'
                          : 'Копировать таблицу',
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'paste_tsv',
                  child: Text(
                    lib.t(
                      'Paste from Excel (TSV)',
                      'Вставить из Excel (TSV)',
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'reset_width',
                  child: Text(
                    lib.t('Reset table width', 'Сбросить ширину таблицы'),
                  ),
                ),
                PopupMenuItem(
                  value: 'to_text',
                  child: Text(
                    lib.t('Convert table to text', 'Преобразовать таблицу в текст'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );
      },
    );
  }

  final _findCellKeys = <(int, int), GlobalKey>{};

  void revealFindCell(int row, int col) {
    final context = _findCellKeys[(row, col)]?.currentContext;
    if (context == null) return;
    Scrollable.ensureVisible(context, alignment: .35,
        duration: const Duration(milliseconds: 150));
  }

  Widget _buildCell(int r, int c, ColorScheme cs) {
    final selected = isCellSelected(r, c);
    final isAnchor = r == anchorRow && c == anchorCol;
    final style = TableUtils.cellStyle(widget.block, r, c);
    final align = switch (style['align']) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      _ => TextAlign.start,
    };
    final ctrl = _ctrlFor(r, c)..searchQuery = widget.globalSearch;
    return GestureDetector(
      key: widget.findCells.contains((r, c))
          ? _findCellKeys.putIfAbsent((r, c), () => GlobalKey())
          : null,
      behavior: HitTestBehavior.translucent,
      onTapDown: (_) {
        final shift = HardwareKeyboard.instance.isShiftPressed;
        setState(() {
          if (shift) {
            endRow = r;
            endCol = c;
          } else {
            anchorRow = r;
            anchorCol = c;
            endRow = r;
            endCol = c;
          }
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: widget.findCells.contains((r, c))
              ? cs.tertiaryContainer
              : selected
              ? cs.primary.withValues(alpha: isAnchor ? .12 : .18)
              : null,
          border: isAnchor
              ? Border.all(color: cs.primary.withValues(alpha: .6), width: 1.2)
              : null,
        ),
        child: TextFormField(
          key: ValueKey('$blockId-$r-$c'),
          contextMenuBuilder: (context,state) =>
              AdaptiveTextSelectionToolbar.buttonItems(
                anchors:state.contextMenuAnchors,
                buttonItems:documentSelectionItems(context,state.contextMenuButtonItems)
                    .map((item) => item.type == ContextMenuButtonType.paste
                      ? ContextMenuButtonItem(type:item.type,label:item.label,
                          onPressed:() {
                            state.hideToolbar();
                            unawaited(_pasteClipboardAt(r,c));
                          })
                      : item).toList(),
              ),
          controller: ctrl,
          focusNode: _focusFor(r, c),
          maxLines: null,
          textAlign: align,
          style: TextStyle(
            fontSize: 14,
            fontWeight: (style['bold'] == true || r == 0)
                ? FontWeight.w600
                : FontWeight.normal,
            fontStyle: style['italic'] == true ? FontStyle.italic : null,
          ),
          decoration: const InputDecoration(
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
          ),
          onChanged: (v) {
            // IMEs can commit plain text directly. Only recognize an unambiguous
            // grid into an empty cell; literal tabs in existing cells stay intact.
            if (((rawCells[r] as List)[c] ?? '').toString().isEmpty &&
                v.contains('\t')) {
              final incoming = parseTsvTable(v);
              if (incoming != null &&
                  TableUtils.pasteTable(widget.block,incoming,startRow:r,startCol:c)) {
                setState(_resetControllers);
                widget.onChanged();
                _focusCell(r,c);
                return;
              }
            }
            (rawCells[r] as List)[c] = v;
            widget.onChanged();
          },
        ),
      ),
    );
  }
}
