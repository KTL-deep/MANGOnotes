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
  GlobalKey _gridLayoutKey=GlobalKey();
  // intrinsicHeight first measures cells naturally then lays each out at full
  // row height. Its second pass does not depend on child size; explicit
  // invalidation is required when editable content changes.
  void _invalidateGridLayout() {
    _gridLayoutKey.currentContext?.findRenderObject()?.markNeedsLayout();
  }
  bool _controlsVisible=false;
  (int,int)? _rangeOrigin;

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
    var previousText=text;
    ctrl.addListener(() {
      if(ctrl.text==previousText) return;
      previousText=ctrl.text;
      _invalidateGridLayout();
    });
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
          if (!_controlsVisible) setState(()=>_controlsVisible=true);
          if (_rangeOrigin != null || isCellSelected(r,c)) return;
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
    _rangeOrigin=null;
    _resizePreview=null;
    _resizeStart=null;
    _resizeBlock=null;
    _gridLayoutKey=GlobalKey();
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

  static const double _defaultColWidth = 165.0;
  static const double _minColWidth = 72.0;
  static const double _maxColWidth = 4096.0;
  double? _lastAvailableWidth;
  Map<String,dynamic>? _resizeBlock;
  List<double>? _resizePreview;
  List<double>? _resizeStart;
  void _startColumnDrag() {
    _resizeBlock=widget.block;
    _resizeStart=_colWidths();
    _resizePreview=List.of(_resizeStart!);
  }
  void _endColumnDrag({bool cancel=false}) {
    if (!identical(_resizeBlock,widget.block)) return;
    final widths=_resizePreview;
    final start=_resizeStart;
    final changed=!cancel && widths!=null && start!=null &&
        List.generate(widths.length,(i)=>(widths[i]-start[i]).abs()).any((d)=>d>.25);
    setState(() {
      if(changed) _saveColWidths(widths);
      _resizePreview=null;
      _resizeStart=null;
      _resizeBlock=null;
    });
    if(changed) widget.onChanged();
  }
  Widget _resizeBoundary(int c, double right) => Positioned(
    top:0,bottom:0,right:right,
    width:8,
    child:MouseRegion(cursor:SystemMouseCursors.resizeColumn,
      child:Listener(
        behavior:HitTestBehavior.opaque,
        onPointerCancel:(_)=>_endColumnDrag(cancel:true),
        onPointerUp:(_)=>_endColumnDrag(),
        child:GestureDetector(
        key:ValueKey('tbl-grid-resize-$blockId-$c'),
        behavior:HitTestBehavior.translucent,
        onHorizontalDragStart:(_)=>_startColumnDrag(),
        onHorizontalDragUpdate:(d) {
          if(!identical(_resizeBlock,widget.block)) return;
          final widths=_resizePreview!;
          final delta=d.delta.dx;
          final next=(widths[c]+delta).clamp(_minColWidth,_maxColWidth);
          var actual=next-widths[c];
          if (c+1<widths.length) {
            actual=actual.clamp(widths[c+1]-_maxColWidth,widths[c+1]-_minColWidth);
          }
          setState(() {
            widths[c]+=actual;
            if(c+1<widths.length) widths[c+1]-=actual;
          });
        },
        onHorizontalDragEnd:(_)=>scheduleMicrotask(()=>_endColumnDrag(cancel:true)),
        onHorizontalDragCancel:()=>_endColumnDrag(cancel:true),
      )),
    ),
  );

  List<double> _colWidths([double? availableWidth]) {
    if (_resizePreview != null && identical(_resizeBlock,widget.block)) return List.of(_resizePreview!);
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
      final targetCol = (effWidth / colCount)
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

  void _applyFormatting({bool? bold, bool? italic, String? align, String? verticalAlign}) {
    _invalidateGridLayout();
    setState(() {
      TableUtils.applyStyleToSelection(
        widget.block,
        selectedCoords(),
        toggleBold: bold,
        toggleItalic: italic,
        align: align,
        verticalAlign: verticalAlign,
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

  List<PopupMenuEntry<String>> _tableActions({int? row,int? col}) {
    final r=row ?? anchorRow;
    final c=col ?? anchorCol;
    PopupMenuItem<String> item(String value, String en, String ru) =>
        PopupMenuItem(value: value, child: Text(lib.t(en, ru)));
    return [
      item('select_row', 'Select row', 'Выделить строку'),
      item('select_col', 'Select column', 'Выделить столбец'),
      item('select_all', 'Select table', 'Выделить таблицу'),
      item('range_end', 'Select range (tap end cell)', 'Выделить диапазон (нажать конечную ячейку)'),
      const PopupMenuDivider(),
      item('row_above', 'Insert row above', 'Строка сверху'),
      item('row_below', 'Insert row below', 'Строка снизу'),
      item('col_left', 'Insert column left', 'Столбец слева'),
      item('col_right', 'Insert column right', 'Столбец справа'),
      if (rowCount > 1) item('remove_row', 'Remove row', 'Удалить строку'),
      if (colCount > 1) item('remove_col', 'Remove column', 'Удалить столбец'),
      if (r > 0) item('row_up', 'Move row up', 'Переместить строку вверх'),
      if (r < rowCount - 1) item('row_down', 'Move row down', 'Переместить строку вниз'),
      if (c > 0) item('col_move_left', 'Move column left', 'Переместить столбец влево'),
      if (c < colCount - 1) item('col_move_right', 'Move column right', 'Переместить столбец вправо'),
      const PopupMenuDivider(),
      item('bold', 'Bold cell', 'Жирный'),
      item('italic', 'Italic cell', 'Курсив'),
      item('align', 'Align center / left', 'По центру / по левому краю'),
      for (final (value, icon, en, ru) in [
        ('top', Icons.vertical_align_top, 'Align top', 'По верхнему краю'),
        ('middle', Icons.vertical_align_center, 'Align middle', 'По середине'),
        ('bottom', Icons.vertical_align_bottom, 'Align bottom', 'По нижнему краю'),
      ])
        PopupMenuItem<String>(
          value:'vertical_$value',
          child:Row(children:[Icon(icon,size:18),const SizedBox(width:8),
            Expanded(child:Text(lib.t(en,ru)))]),
        ),
      item('copy_sel', 'Copy selected cells', 'Копировать выделенное'),
      item('copy_all', 'Copy table', 'Копировать таблицу'),
      item('paste_tsv', 'Paste from Excel (TSV)', 'Вставить из Excel (TSV)'),
      item('resize_col', 'Column width', 'Ширина столбца'),
      item('resize_table', 'Table width', 'Ширина таблицы'),
      item('reset_width', 'Reset table width', 'Сбросить ширину таблицы'),
      item('to_text', 'Convert table to text', 'Преобразовать таблицу в текст'),
    ];
  }

  Future<void> _resizeDialog({required bool table}) async {
    final block=widget.block;
    final restore=widget.restoreVersion;
    final structure=_structureVersion;
    final column=anchorCol;
    final current = _colWidths();
    final count = colCount;
    final start = table ? current.reduce((a,b) => a+b) : current[column];
    final min = table ? _minColWidth * count : _minColWidth;
    final max = math.max(start*1.5, math.max(540.0,_lastAvailableWidth ?? 0)*(table?count:1)).clamp(min,_maxColWidth*(table?count:1));
    var value = start;
    final width = await showDialog<double>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, update) => AlertDialog(
        title: Text(table ? lib.t('Table width','Ширина таблицы') :
          lib.t('Column width','Ширина столбца')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('${value.round()}'),
          Slider(value: value.clamp(min,max), min:min, max:max,
            onChanged:(v)=>update(()=>value=v)),
        ]),
        actions: [
          TextButton(onPressed:()=>Navigator.pop(context), child:Text(lib.t('Cancel','Отмена'))),
          TextButton(onPressed:()=>Navigator.pop(context,value), child:Text(lib.t('Apply','Применить'))),
        ],
      )),
    );
    if (!mounted || !identical(widget.block,block) ||
        widget.restoreVersion!=restore || _structureVersion!=structure ||
        width == null || (width-start).abs() < .25) return;
    if (table) {
      final widths=_colWidths();
      var remaining=width-start;
      for (var pass=0; pass<count && remaining.abs()>.05;pass++) {
        final adjustable=[for(var i=0;i<count;i++)
          if(remaining>0 ? widths[i]<_maxColWidth : widths[i]>_minColWidth) i];
        if(adjustable.isEmpty) break;
        final delta=remaining/adjustable.length;
        for(final i in adjustable) {
          final next=(widths[i]+delta).clamp(_minColWidth,_maxColWidth);
          remaining-=next-widths[i];
          widths[i]=next;
        }
      }
      setState(()=>_saveColWidths(widths));
    } else {
      resizeColumn(column,width-start);
    }
    widget.onChanged();
  }

  Future<void> _runTableAction(String action, {int? row, int? col}) async {
    // When invoked from a cell, use that cell for structural actions. Selection
    // and clipboard actions retain the currently selected range.
    if (action == 'range_end') {
      _rangeOrigin = (row ?? anchorRow,col ?? anchorCol);
      return;
    }
    _rangeOrigin=null;
    const rangeActions = {'bold','italic','align','vertical_top','vertical_middle','vertical_bottom','copy_sel','copy_all'};
    if (row != null && col != null && (!rangeActions.contains(action) || !isCellSelected(row,col))) {
      setState(() { anchorRow=endRow=row; anchorCol=endCol=col; });
    }
    switch (action) {
      case 'select_row': selectRow(row ?? anchorRow);
      case 'select_col': selectColumn(col ?? anchorCol);
      case 'select_all': selectAll();
      case 'row_above': insertRowAt(row ?? anchorRow);
      case 'row_below': insertRowAt((row ?? anchorRow)+1);
      case 'col_left': insertColumnAt(col ?? anchorCol);
      case 'col_right': insertColumnAt((col ?? anchorCol)+1);
      case 'remove_row': removeActiveRow();
      case 'remove_col': removeActiveColumn();
      case 'row_up': moveActiveRow(-1);
      case 'row_down': moveActiveRow(1);
      case 'col_move_left': moveActiveColumn(-1);
      case 'col_move_right': moveActiveColumn(1);
      case 'bold': _applyFormatting(bold:true);
      case 'italic': _applyFormatting(italic:true);
      case 'align':
        final style=TableUtils.cellStyle(widget.block,anchorRow,anchorCol);
        _applyFormatting(align:style['align']=='center'?'left':'center');
      case 'vertical_top': _applyFormatting(verticalAlign:'top');
      case 'vertical_middle': _applyFormatting(verticalAlign:'middle');
      case 'vertical_bottom': _applyFormatting(verticalAlign:'bottom');
      case 'copy_sel': await copySelection();
      case 'copy_all': await copySelection(entireTable:true);
      case 'paste_tsv': await pasteFromExcel();
      case 'resize_col': await _resizeDialog(table:false);
      case 'resize_table': await _resizeDialog(table:true);
      case 'reset_width': resetTableWidths();
      case 'to_text': widget.onConvertToText();
    }
  }

  Future<void> _openTableActions(Offset point, int row, int col) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final local = overlay.globalToLocal(point);
    final action=await showMenu<String>(context:context,
      position:RelativeRect.fromRect(Rect.fromLTWH(local.dx,local.dy,1,1),
        Offset.zero & overlay.size),
      items:_tableActions(row:row,col:col));
    if (mounted && action != null) {
      await _runTableAction(action,row:row,col:col);
    }
  }

  Widget _toolbarButton(String id,IconData icon,String hint,VoidCallback action) =>
      IconButton(key:ValueKey('tbl-$id-$blockId'),tooltip:hint,
        icon:Icon(icon,size:17), onPressed:action,
        constraints:const BoxConstraints.tightFor(width:40,height:36),
        padding:EdgeInsets.zero);
  Widget _toolbarMenu(String id,IconData icon,String hint,Set<String>? choices) =>
      PopupMenuButton<String>(
          key:ValueKey('tbl-$id-$blockId'),tooltip:hint,
          padding:EdgeInsets.zero,icon:Icon(icon,size:17),
          iconSize:17,
          onSelected:_runTableAction,
          itemBuilder:(_)=>choices==null ? _tableActions() :
            _tableActions().where((entry)=>entry is PopupMenuItem<String> &&
              choices.contains(entry.value)).toList(),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    _clampSelection();
    return LayoutBuilder(builder: (context, constraints) {
      _lastAvailableWidth=constraints.maxWidth;
      final widths=_colWidths(constraints.maxWidth);
      return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        SingleChildScrollView(scrollDirection:Axis.horizontal,
          child:Stack(children:[Table(
            key: _gridLayoutKey,
            columnWidths:{for(int c=0;c<colCount;c++) c:FixedColumnWidth(widths[c])},
            border:TableBorder.all(color:cs.outlineVariant.withValues(alpha:.75),
                borderRadius:BorderRadius.circular(12)),
            children:[
              for(int r=0;r<rowCount;r++) TableRow(
                decoration:BoxDecoration(color:r==0?cs.surfaceContainerLow:null),
                children:[for(int c=0;c<colCount;c++) _buildCell(r,c,cs)],
              ),
            ],
          ),
          for(int c=0;c<colCount;c++) _resizeBoundary(c,
            c==colCount-1?0:math.max(0,widths.skip(c+1).fold<double>(0,(a,b)=>a+b)-4)),
          ])),
        Wrap(spacing:2,runSpacing:0,children:[
          if (_controlsVisible) ...[
            _toolbarButton('add-row',Icons.playlist_add,lib.t('Add row','Добавить строку'),
              ()=>insertRowAt(anchorRow+1)),
            _toolbarButton('add-col',Icons.view_column_outlined,lib.t('Add column','Добавить столбец'),
              ()=>insertColumnAt(anchorCol+1)),
            _toolbarMenu('delete',Icons.delete_outline,lib.t('Delete row / column','Удалить строку / столбец'),
              const {'remove_row','remove_col'}),
            _toolbarMenu('select',Icons.select_all,lib.t('Select table area','Выделить область таблицы'),
              const {'select_row','select_col','select_all','range_end'}),
            _toolbarMenu('format',Icons.format_bold,lib.t('Format cells','Форматировать ячейки'),
              const {'bold','italic','align','vertical_top','vertical_middle','vertical_bottom'}),
          ],
          _toolbarMenu('menu',Icons.more_horiz,lib.t('Table actions','Действия с таблицей'),
            _controlsVisible ? const {'row_above','col_left','row_up','row_down',
              'col_move_left','col_move_right','copy_sel','copy_all','paste_tsv',
              'resize_col','resize_table','reset_width','to_text'} : null),
        ]),
      ]);
    });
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
    void activateCell() {
      _controlsVisible=true;
        final shift = HardwareKeyboard.instance.isShiftPressed;
        setState(() {
          if (_rangeOrigin != null) {
            anchorRow=_rangeOrigin!.$1;
            anchorCol=_rangeOrigin!.$2;
            endRow=r;
            endCol=c;
            _rangeOrigin=null;
          } else if (shift) {
            endRow = r;
            endCol = c;
          } else {
            anchorRow = r;
            anchorCol = c;
            endRow = r;
            endCol = c;
          }
        });
    }
    final vertical = switch (style['verticalAlign']) {
      'middle' => Alignment.centerLeft,
      'bottom' => Alignment.bottomLeft,
      _ => Alignment.topLeft,
    };
    return TableCell(
      verticalAlignment: TableCellVerticalAlignment.intrinsicHeight,
      child: GestureDetector(
      key: widget.findCells.contains((r, c))
          ? _findCellKeys.putIfAbsent((r, c), () => GlobalKey())
          : null,
      behavior: HitTestBehavior.translucent,
      onLongPressStart: (d) => _openTableActions(d.globalPosition,r,c),
      onSecondaryTapDown: (d) => _openTableActions(d.globalPosition,r,c),
      onTap: () {
        activateCell();
        _focusFor(r,c).requestFocus();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: widget.findCells.contains((r, c))
              ? cs.tertiaryContainer
              : selected
              ? cs.primary.withValues(alpha: isAnchor ? .12 : .18)
              : null,
        ),
        foregroundDecoration: isAnchor ? BoxDecoration(
          border: Border.all(color: cs.primary.withValues(alpha: .6), width: 1.2),
        ) : null,
        child: Align(
          alignment: vertical,
          child: TextFormField(
          key: ValueKey('$blockId-$r-$c'),
          onTap: activateCell,
          contextMenuBuilder: (context,state) =>
              AdaptiveTextSelectionToolbar.buttonItems(
                anchors:state.contextMenuAnchors,
                buttonItems:[
                  ContextMenuButtonItem(label:lib.t('Table actions','Действия с таблицей'),
                    onPressed:() {
                      final point=state.contextMenuAnchors.primaryAnchor;
                      state.hideToolbar();
                      unawaited(_openTableActions(point,r,c));
                    }),
                  ...documentSelectionItems(context,state.contextMenuButtonItems)
                    .map((item) => item.type == ContextMenuButtonType.paste
                      ? ContextMenuButtonItem(type:item.type,label:item.label,
                          onPressed:() {
                            state.hideToolbar();
                            unawaited(_pasteClipboardAt(r,c));
                          })
                      : item),
                ],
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
        )),
      ),
    ));
  }
}
