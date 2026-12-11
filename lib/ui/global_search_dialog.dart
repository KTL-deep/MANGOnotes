import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../data/search_index.dart';
import '../data/smart_search.dart';
import '../library.dart';
import '../models.dart';
import 'icons.dart';
import 'motion.dart';
import 'theme.dart';

class GlobalSearchSelection {
  final Note note;
  final String highlightQuery;

  const GlobalSearchSelection({
    required this.note,
    required this.highlightQuery,
  });
}

/// Opens the FTS5 + Smart Filter + OCR global search overlay (`Ctrl+Shift+F`).
Future<GlobalSearchSelection?> showGlobalSearchDialog({
  required BuildContext context,
  required Library lib,
  String initialQuery = '',
}) {
  final phone = MediaQuery.sizeOf(context).width < 600;
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<GlobalSearchSelection>(
    context: context,
    barrierDismissible: true,
    barrierLabel: lib.t('Global search', 'Глобальный поиск'),
    barrierColor: Colors.black.withValues(alpha: 0.38),
    transitionDuration: reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 190),
    pageBuilder: (ctx, anim, secAnim) => _GlobalSearchOverlay(
      lib: lib,
      initialQuery: initialQuery,
      phone: phone,
    ),
    transitionBuilder: (ctx, anim, secAnim, child) {
      if (reduceMotion) return child;
      final curved = CurvedAnimation(
        parent: anim,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _GlobalSearchOverlay extends StatefulWidget {
  final Library lib;
  final String initialQuery;
  final bool phone;

  const _GlobalSearchOverlay({
    required this.lib,
    required this.initialQuery,
    required this.phone,
  });

  @override
  State<_GlobalSearchOverlay> createState() => _GlobalSearchOverlayState();
}

class _GlobalSearchOverlayState extends State<_GlobalSearchOverlay> {
  late final TextEditingController _ctrl;
  final FocusNode _inputFocus = FocusNode();
  final ScrollController _scrollCtrl = ScrollController();

  final Set<SearchFilterKind> _explicitFilters = {};
  bool _includeTrash = true;
  List<SearchHit> _hits = const [];
  SmartSearchQuery _parsed = SmartSearchQuery.parse('');
  int _selectedIdx = 0;
  bool _searching = false;
  Timer? _debounce;

  Library get lib => widget.lib;
  bool get _ru => lib.language == 'ru';

  static const List<SearchFilterKind> _quickFilterOrder = [
    SearchFilterKind.createdToday,
    SearchFilterKind.last7Days,
    SearchFilterKind.attachments,
    SearchFilterKind.documents,
    SearchFilterKind.images,
    SearchFilterKind.uncheckedTasks,
    SearchFilterKind.pinned,
    SearchFilterKind.inTrash,
  ];

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialQuery);
    _runSearchNow();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inputFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    _inputFocus.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scheduleSearch() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 55), _runSearchNow);
  }

  Future<void> _runSearchNow() async {
    final raw = _ctrl.text;
    final parsed = SmartSearchQuery.parse(
      raw,
      explicitFilters: _explicitFilters,
      includeTrash: _includeTrash,
    );
    if (!mounted) return;
    setState(() {
      _parsed = parsed;
      _searching = parsed.hasAnyCriteria;
    });
    if (!parsed.hasAnyCriteria) {
      setState(() {
        _hits = const [];
        _selectedIdx = 0;
        _searching = false;
      });
      return;
    }
    final results = await lib.globalSearch(
      raw,
      filters: _explicitFilters,
      includeTrash: _includeTrash,
    );
    if (!mounted) return;
    setState(() {
      _hits = results;
      _selectedIdx = results.isEmpty
          ? 0
          : _selectedIdx.clamp(0, results.length - 1);
      _searching = false;
    });
  }

  Future<void> _selectHit(SearchHit hit) async {
    final raw = _ctrl.text.trim();
    if (raw.length >= 2) {
      await lib.recordSearchQuery(raw);
    }
    if (!mounted) return;
    Navigator.of(context).pop(
      GlobalSearchSelection(
        note: hit.note,
        highlightQuery: _parsed.textQuery,
      ),
    );
  }

  void _applyQueryText(String text) {
    _ctrl.text = text;
    _ctrl.selection = TextSelection.collapsed(offset: text.length);
    _runSearchNow();
    _inputFocus.requestFocus();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (_hits.isNotEmpty) {
        setState(() {
          _selectedIdx = (_selectedIdx + 1) % _hits.length;
        });
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      if (_hits.isNotEmpty) {
        setState(() {
          _selectedIdx = (_selectedIdx - 1 + _hits.length) % _hits.length;
        });
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      if (_hits.isNotEmpty && _selectedIdx < _hits.length) {
        unawaited(_selectHit(_hits[_selectedIdx]));
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Widget _highlightedText(
    String text,
    List<String> terms,
    TextStyle baseStyle,
    ColorScheme cs, {
    int maxLines = 2,
  }) {
    final ranges = SearchHighlightHelper.findRanges(text, terms);
    if (ranges.isEmpty) {
      return Text(
        text,
        style: baseStyle,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
      );
    }
    final spans = <TextSpan>[];
    int cursor = 0;
    final markBg = cs.primary.withValues(alpha: 0.22);
    final markStyle = baseStyle.copyWith(
      backgroundColor: markBg,
      fontWeight: FontWeight.w700,
      color: cs.onSurface,
    );
    for (final r in ranges) {
      if (r.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, r.start)));
      }
      spans.add(TextSpan(text: text.substring(r.start, r.end), style: markStyle));
      cursor = r.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }

  String _formatDate(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      final hh = dt.hour.toString().padLeft(2, '0');
      final mi = dt.minute.toString().padLeft(2, '0');
      return '$hh:$mi';
    }
    return '$dd.$mm.${dt.year}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final maxW = widget.phone ? size.width : 680.0;
    final maxH = widget.phone ? size.height : (size.height * 0.78).clamp(420.0, 680.0);
    final recent = lib.recentSearchQueries;
    final smartSuggestions = _ru
        ? const [
            'Созданные сегодня',
            'Заметки с документами',
            'Заметки с невыполненными задачами',
            'С изображениями',
            'Закреплённые',
          ]
        : const [
            'Created today',
            'Notes with documents',
            'Notes with unchecked tasks',
            'With images',
            'Pinned',
          ];

    return Focus(
      onKeyEvent: _handleKeyEvent,
      child: Align(
        alignment: widget.phone ? Alignment.center : const Alignment(0, -0.3),
        child: Material(
          color: cs.surface,
          surfaceTintColor: Colors.transparent,
          elevation: widget.phone ? 0 : 12,
          shadowColor: Colors.black.withValues(alpha: 0.22),
          borderRadius: widget.phone ? BorderRadius.zero : AppRadii.brXl,
          clipBehavior: Clip.antiAlias,
          child: Container(
            width: maxW,
            height: maxH,
            decoration: widget.phone
                ? null
                : BoxDecoration(
                    borderRadius: AppRadii.brXl,
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.55),
                    ),
                  ),
            child: SafeArea(
              bottom: widget.phone,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Search input bar
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
                    child: Row(
                      children: [
                        if (widget.phone)
                          IconButton(
                            onPressed: () => Navigator.of(context).pop(),
                            icon: const Icon(AppIcons.back, size: 22),
                            tooltip: lib.t('Back', 'Назад'),
                          ),
                        Expanded(
                          child: TextField(
                            key: const ValueKey('global-search-input'),
                            controller: _ctrl,
                            focusNode: _inputFocus,
                            onChanged: (_) => _scheduleSearch(),
                            textInputAction: TextInputAction.search,
                            style: const TextStyle(fontSize: 16.5),
                            decoration: InputDecoration(
                              hintText: lib.t(
                                'Search notes, tags, files & OCR…',
                                'Поиск по заметкам, тегам, файлам и OCR…',
                              ),
                              prefixIcon: const Icon(AppIcons.search, size: 20),
                              suffixIcon: _ctrl.text.isEmpty &&
                                      _explicitFilters.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: lib.t('Clear', 'Очистить'),
                                      onPressed: () {
                                        _ctrl.clear();
                                        _explicitFilters.clear();
                                        _runSearchNow();
                                        _inputFocus.requestFocus();
                                      },
                                      icon: const Icon(AppIcons.clear, size: 18),
                                    ),
                              filled: true,
                              fillColor: cs.surfaceContainer,
                              border: OutlineInputBorder(
                                borderRadius: AppRadii.brLg,
                                borderSide: BorderSide.none,
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 11,
                                horizontal: 12,
                              ),
                            ),
                          ),
                        ),
                        if (!widget.phone) ...[
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: lib.t('Close (Esc)', 'Закрыть (Esc)'),
                            onPressed: () => Navigator.of(context).pop(),
                            icon: const Icon(AppIcons.close, size: 20),
                          ),
                        ],
                      ],
                    ),
                  ),

                  // Filter chips strip
                  SizedBox(
                    height: 36,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      children: [
                        for (final kind in _quickFilterOrder)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: FilterChip(
                              selected: _explicitFilters.contains(kind) ||
                                  _parsed.parsedFilters.contains(kind),
                              showCheckmark: false,
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              shape: const StadiumBorder(),
                              side: BorderSide(
                                color: (_explicitFilters.contains(kind) ||
                                        _parsed.parsedFilters.contains(kind))
                                    ? cs.primary.withValues(alpha: 0.55)
                                    : cs.outlineVariant.withValues(alpha: 0.5),
                              ),
                              selectedColor: cs.primary.withValues(alpha: 0.14),
                              backgroundColor: cs.surfaceContainerLow,
                              label: Text(
                                kind.label(ru: _ru),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: (_explicitFilters.contains(kind) ||
                                          _parsed.parsedFilters.contains(kind))
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: (_explicitFilters.contains(kind) ||
                                          _parsed.parsedFilters.contains(kind))
                                      ? cs.primary
                                      : cs.onSurfaceVariant,
                                ),
                              ),
                              onSelected: (selected) {
                                setState(() {
                                  if (selected) {
                                    _explicitFilters.add(kind);
                                  } else {
                                    _explicitFilters.remove(kind);
                                  }
                                });
                                _runSearchNow();
                              },
                            ),
                          ),
                      ],
                    ),
                  ),

                  // Parsed smart-query / tags / include-trash status row
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 8, 18, 6),
                    child: Row(
                      children: [
                        if (_parsed.hasAnyCriteria)
                          Text(
                            _searching
                                ? lib.t('Searching…', 'Поиск…')
                                : lib.t(
                                    '${_hits.length} results',
                                    'Найдено: ${_hits.length}',
                                  ),
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurfaceVariant,
                            ),
                          )
                        else
                          Text(
                            lib.t(
                              'FTS5 full-text & smart search',
                              'Полнотекстовый FTS5 и умный поиск',
                            ),
                            style: TextStyle(
                              fontSize: 12.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        const Spacer(),
                        if (!_explicitFilters.contains(SearchFilterKind.inTrash) &&
                            !_parsed.parsedFilters
                                .contains(SearchFilterKind.inTrash))
                          InkWell(
                            borderRadius: AppRadii.brPill,
                            onTap: () {
                              setState(() => _includeTrash = !_includeTrash);
                              _runSearchNow();
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _includeTrash
                                        ? Icons.check_box_rounded
                                        : Icons.check_box_outline_blank_rounded,
                                    size: 16,
                                    color: _includeTrash
                                        ? cs.primary
                                        : cs.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    lib.t('Include Trash', 'Искать в корзине'),
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Divider(
                    height: 1,
                    color: cs.outlineVariant.withValues(alpha: 0.45),
                  ),

                  // Main body: recent queries + suggestions OR ranked results
                  Expanded(
                    child: !_parsed.hasAnyCriteria
                        ? ListView(
                            padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
                            children: [
                              if (recent.isNotEmpty) ...[
                                Row(
                                  children: [
                                    Text(
                                      lib.t('Recent searches', 'Недавние запросы'),
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                    const Spacer(),
                                    TextButton(
                                      onPressed: () async {
                                        await lib.clearSearchHistory();
                                        if (mounted) setState(() {});
                                      },
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                        ),
                                      ),
                                      child: Text(
                                        lib.t('Clear', 'Очистить'),
                                        style: const TextStyle(fontSize: 12.5),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    for (final q in recent)
                                      InputChip(
                                        avatar: Icon(
                                          Icons.history_rounded,
                                          size: 15,
                                          color: cs.onSurfaceVariant,
                                        ),
                                        label: Text(
                                          q,
                                          style: const TextStyle(fontSize: 13),
                                        ),
                                        shape: const StadiumBorder(),
                                        backgroundColor: cs.surfaceContainerLow,
                                        side: BorderSide(
                                          color: cs.outlineVariant.withValues(
                                            alpha: 0.45,
                                          ),
                                        ),
                                        onPressed: () => _applyQueryText(q),
                                        onDeleted: () async {
                                          await lib.removeSearchQuery(q);
                                          if (mounted) setState(() {});
                                        },
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 18),
                              ],
                              Text(
                                lib.t('Smart queries', 'Умные запросы'),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final s in smartSuggestions)
                                    ActionChip(
                                      avatar: Icon(
                                        Icons.auto_awesome_rounded,
                                        size: 15,
                                        color: cs.primary,
                                      ),
                                      label: Text(
                                        s,
                                        style: const TextStyle(fontSize: 13),
                                      ),
                                      shape: const StadiumBorder(),
                                      backgroundColor: cs.surfaceContainerLow,
                                      side: BorderSide(
                                        color: cs.outlineVariant.withValues(
                                          alpha: 0.45,
                                        ),
                                      ),
                                      onPressed: () => _applyQueryText(s),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 18),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: cs.surfaceContainerLow,
                                  borderRadius: AppRadii.brMd,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.lock_outline_rounded,
                                      size: 17,
                                      color: cs.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        lib.t(
                                          'Protected notes are strictly excluded from search and OCR indexing.',
                                          'Защищённые заметки строго исключены из поиска и индексации OCR.',
                                        ),
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          )
                        : _hits.isEmpty && !_searching
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  AppIcons.search,
                                  size: 40,
                                  color: cs.onSurfaceVariant.withValues(
                                    alpha: 0.5,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  lib.t('No matching notes', 'Ничего не найдено'),
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          )
                        : ListView.builder(
                            controller: _scrollCtrl,
                            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                            itemCount: _hits.length,
                            itemBuilder: (ctx, i) {
                              final hit = _hits[i];
                              final note = hit.note;
                              final isSelected =
                                  !widget.phone && i == _selectedIdx;
                              final title = note.effectiveTitle.isEmpty
                                  ? lib.t('Untitled', 'Без названия')
                                  : note.effectiveTitle;
                              final folderLabel = lib.folderLabelForNote(note);
                              final inTrash = note.deleted != null;

                              return Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Material(
                                  color: isSelected
                                      ? cs.primary.withValues(alpha: 0.13)
                                      : Colors.transparent,
                                  borderRadius: AppRadii.brMd,
                                  child: InkWell(
                                    borderRadius: AppRadii.brMd,
                                    onTap: () => _selectHit(hit),
                                    onHover: (h) {
                                      if (h && _selectedIdx != i) {
                                        setState(() => _selectedIdx = i);
                                      }
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 11,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              if (note.pinned) ...[
                                                Icon(
                                                  AppIcons.pinned,
                                                  size: 14,
                                                  color: cs.primary,
                                                ),
                                                const SizedBox(width: 6),
                                              ],
                                              Expanded(
                                                child: _highlightedText(
                                                  title,
                                                  _parsed.terms,
                                                  TextStyle(
                                                    fontSize: 15,
                                                    fontWeight: FontWeight.w600,
                                                    color: cs.onSurface,
                                                  ),
                                                  cs,
                                                  maxLines: 1,
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Text(
                                                _formatDate(note.updated),
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: cs.onSurfaceVariant,
                                                ),
                                              ),
                                            ],
                                          ),
                                          if (hit.snippet.isNotEmpty) ...[
                                            const SizedBox(height: 4),
                                            _highlightedText(
                                              hit.snippet,
                                              _parsed.terms,
                                              TextStyle(
                                                fontSize: 13.5,
                                                height: 1.35,
                                                color: cs.onSurfaceVariant,
                                              ),
                                              cs,
                                              maxLines: 2,
                                            ),
                                          ],
                                          const SizedBox(height: 6),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 4,
                                            crossAxisAlignment:
                                                WrapCrossAlignment.center,
                                            children: [
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 2,
                                                    ),
                                                decoration: BoxDecoration(
                                                  color: inTrash
                                                      ? cs.error.withValues(
                                                          alpha: 0.12,
                                                        )
                                                      : cs.surfaceContainer,
                                                  borderRadius: AppRadii.brPill,
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Icon(
                                                      inTrash
                                                          ? AppIcons.trash
                                                          : AppIcons.folder,
                                                      size: 12,
                                                      color: inTrash
                                                          ? cs.error
                                                          : cs.onSurfaceVariant,
                                                    ),
                                                    const SizedBox(width: 4),
                                                    Text(
                                                      folderLabel,
                                                      style: TextStyle(
                                                        fontSize: 11.5,
                                                        fontWeight:
                                                            FontWeight.w500,
                                                        color: inTrash
                                                            ? cs.error
                                                            : cs.onSurfaceVariant,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              if (hit.matchSource == 'ocr')
                                                Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 2,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    color: cs.primary.withValues(
                                                      alpha: 0.13,
                                                    ),
                                                    borderRadius:
                                                        AppRadii.brPill,
                                                  ),
                                                  child: Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Icon(
                                                        Icons
                                                            .text_snippet_rounded,
                                                        size: 12,
                                                        color: cs.primary,
                                                      ),
                                                      const SizedBox(width: 4),
                                                      Text(
                                                        hit.matchedAttachmentName !=
                                                                null
                                                            ? 'OCR · ${hit.matchedAttachmentName}'
                                                            : 'OCR',
                                                        style: TextStyle(
                                                          fontSize: 11.5,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: cs.primary,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              if (hit.matchSource ==
                                                      'attachment' &&
                                                  hit.matchedAttachmentName !=
                                                      null)
                                                Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 2,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    color: cs.surfaceContainer,
                                                    borderRadius:
                                                        AppRadii.brPill,
                                                  ),
                                                  child: Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Icon(
                                                        AppIcons.attachments,
                                                        size: 12,
                                                        color:
                                                            cs.onSurfaceVariant,
                                                      ),
                                                      const SizedBox(width: 4),
                                                      Text(
                                                        hit.matchedAttachmentName!,
                                                        style: TextStyle(
                                                          fontSize: 11.5,
                                                          color:
                                                              cs.onSurfaceVariant,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                  ),

                  // Subtle desktop keyboard hint footer
                  if (!widget.phone)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerLow,
                        border: Border(
                          top: BorderSide(
                            color: cs.outlineVariant.withValues(alpha: 0.45),
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          Text(
                            lib.t(
                              '↑↓ navigate · Enter open · Esc close',
                              '↑↓ выбор · Enter открыть · Esc закрыть',
                            ),
                            style: TextStyle(
                              fontSize: 11.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            lib.searchIndex?.backend.toUpperCase() ?? 'FTS',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
