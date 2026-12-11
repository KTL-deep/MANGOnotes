import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../io/pdf_utils.dart';
import '../library.dart';
import '../platform.dart';
import 'icons.dart';
import 'image_transform.dart';
import 'motion.dart';
import 'theme.dart';

/// Opens the built-in PDF viewer dialog/screen with multi-page navigation,
/// zoom, thumbnail strip, text-layer search, rotate/reorder/crop/delete page
/// editing, and external app / Downloads actions.
Future<void> showBuiltInPdfViewer({
  required BuildContext context,
  required Library lib,
  required String fileName,
  required String base64Pdf,
  Future<void> Function(String updatedBase64Pdf)? onSaveModified,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => _BuiltInPdfViewerPage(
        lib: lib,
        fileName: fileName,
        base64Pdf: base64Pdf,
        onSaveModified: onSaveModified,
      ),
    ),
  );
}

class _PdfPageSpec {
  final int originalIndex;
  int quarterTurns;
  NormalizedCrop crop;

  _PdfPageSpec({
    required this.originalIndex,
    this.quarterTurns = 0,
    this.crop = NormalizedCrop.full,
  });
}

class _BuiltInPdfViewerPage extends StatefulWidget {
  final Library lib;
  final String fileName;
  final String base64Pdf;
  final Future<void> Function(String updatedBase64Pdf)? onSaveModified;

  const _BuiltInPdfViewerPage({
    required this.lib,
    required this.fileName,
    required this.base64Pdf,
    this.onSaveModified,
  });

  @override
  State<_BuiltInPdfViewerPage> createState() => _BuiltInPdfViewerPageState();
}

class _BuiltInPdfViewerPageState extends State<_BuiltInPdfViewerPage> {
  final TransformationController _zoomCtrl = TransformationController();
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _jumpCtrl = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  List<_PdfPageSpec> _pages = [];
  int _currentPos = 0;
  bool _showThumbnails = true;
  bool _showSearch = false;
  bool _showCropControls = false;
  bool _dirty = false;

  // Caches keyed by original page index.
  final Map<int, Uint8List> _pageCache = {};
  final Map<int, Uint8List> _thumbCache = {};
  final Set<int> _renderingPages = {};
  final Set<int> _renderingThumbs = {};

  // Text-layer search state.
  List<String> _extractedPages = const [];
  List<PdfSearchHit> _searchHits = const [];
  int _activeHitIdx = 0;

  Library get lib => widget.lib;

  @override
  void initState() {
    super.initState();
    _initPdf();
  }

  @override
  void dispose() {
    _zoomCtrl.dispose();
    _searchCtrl.dispose();
    _jumpCtrl.dispose();
    super.dispose();
  }

  Future<void> _initPdf() async {
    try {
      final info = await Native.pdfInfo(widget.base64Pdf);
      final count = (info['pageCount'] as num?)?.toInt() ?? 0;
      if (count <= 0) {
        throw StateError(
          lib.t('PDF contains no pages.', 'PDF не содержит страниц.'),
        );
      }
      final rawBytes = base64Decode(widget.base64Pdf);
      final textPages = PdfTextExtractor.extractPages(rawBytes);
      if (!mounted) return;
      setState(() {
        _pages = List.generate(count, (i) => _PdfPageSpec(originalIndex: i));
        _extractedPages = textPages;
        _showThumbnails = MediaQuery.sizeOf(context).width >= 760;
        _loading = false;
      });
      _ensurePageRendered(0);
      _prefetchNeighbors(0);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = e.toString();
      });
    }
  }

  Future<void> _ensurePageRendered(int originalIndex) async {
    if (_pageCache.containsKey(originalIndex) ||
        !_renderingPages.add(originalIndex)) {
      return;
    }
    try {
      final res = await Native.pdfRenderPage(
        widget.base64Pdf,
        originalIndex,
        width: 1400,
      );
      final data = (res['data'] as String?) ?? '';
      if (data.isNotEmpty) {
        final bytes = base64Decode(data);
        if (_pageCache.length > 16) {
          _pageCache.remove(_pageCache.keys.first);
        }
        _pageCache[originalIndex] = bytes;
      }
    } catch (_) {
      // Handled gracefully in UI with retry/open externally option.
    } finally {
      _renderingPages.remove(originalIndex);
      if (mounted) setState(() {});
    }
  }

  Future<void> _ensureThumbRendered(int originalIndex) async {
    if (_thumbCache.containsKey(originalIndex) ||
        !_renderingThumbs.add(originalIndex)) {
      return;
    }
    try {
      final res = await Native.pdfRenderPage(
        widget.base64Pdf,
        originalIndex,
        width: 220,
      );
      final data = (res['data'] as String?) ?? '';
      if (data.isNotEmpty) {
        _thumbCache[originalIndex] = base64Decode(data);
      }
    } catch (_) {
    } finally {
      _renderingThumbs.remove(originalIndex);
      if (mounted) setState(() {});
    }
  }

  void _prefetchNeighbors(int pos) {
    if (pos < 0 || pos >= _pages.length) return;
    _ensurePageRendered(_pages[pos].originalIndex);
    if (pos + 1 < _pages.length) {
      _ensurePageRendered(_pages[pos + 1].originalIndex);
    }
    if (pos - 1 >= 0) {
      _ensurePageRendered(_pages[pos - 1].originalIndex);
    }
  }

  void _goToPos(int next) {
    if (_pages.isEmpty) return;
    final clamped = next.clamp(0, _pages.length - 1);
    setState(() {
      _currentPos = clamped;
      _zoomCtrl.value = Matrix4.identity();
    });
    _prefetchNeighbors(clamped);
  }

  void _setZoom(double factor) {
    final current = _zoomCtrl.value.getMaxScaleOnAxis();
    final next = (current * factor).clamp(1.0, 5.0);
    setState(() {
      _zoomCtrl.value = Matrix4.diagonal3Values(next, next, 1.0);
    });
  }

  void _resetZoom() {
    setState(() => _zoomCtrl.value = Matrix4.identity());
  }

  void _runSearch(String query) {
    final hits = PdfTextExtractor.search(_extractedPages, query);
    setState(() {
      _searchHits = hits;
      _activeHitIdx = 0;
    });
    if (hits.isNotEmpty) {
      _jumpToOriginalPage(hits.first.pageIndex);
    }
  }

  void _jumpToOriginalPage(int origIdx) {
    final pos = _pages.indexWhere((p) => p.originalIndex == origIdx);
    if (pos >= 0) _goToPos(pos);
  }

  void _stepSearchHit(int delta) {
    if (_searchHits.isEmpty) return;
    final next = (_activeHitIdx + delta) % _searchHits.length;
    final wrapped = next < 0 ? _searchHits.length - 1 : next;
    setState(() => _activeHitIdx = wrapped);
    _jumpToOriginalPage(_searchHits[wrapped].pageIndex);
  }

  void _rotateCurrent() {
    if (_pages.isEmpty) return;
    AppMotion.hapticSelection();
    setState(() {
      _pages[_currentPos].quarterTurns =
          (_pages[_currentPos].quarterTurns + 1) % 4;
      _dirty = true;
    });
  }

  void _moveCurrentPage(int delta) {
    final target = _currentPos + delta;
    if (target < 0 || target >= _pages.length) return;
    AppMotion.hapticSelection();
    setState(() {
      final moved = _pages.removeAt(_currentPos);
      _pages.insert(target, moved);
      _currentPos = target;
      _dirty = true;
    });
  }

  void _deleteCurrentPage() {
    if (_pages.length <= 1) return;
    AppMotion.hapticSelection();
    setState(() {
      _pages.removeAt(_currentPos);
      if (_currentPos >= _pages.length) _currentPos = _pages.length - 1;
      _dirty = true;
    });
    _prefetchNeighbors(_currentPos);
  }

  Future<void> _showJumpDialog() async {
    _jumpCtrl.text = '${_currentPos + 1}';
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(lib.t('Go to page', 'Перейти к странице')),
        content: TextField(
          controller: _jumpCtrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            hintText: '1–${_pages.length}',
          ),
          onSubmitted: (v) {
            final n = int.tryParse(v.trim());
            if (n != null) Navigator.pop(ctx, n);
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(lib.t('Cancel', 'Отмена')),
          ),
          FilledButton(
            onPressed: () {
              final n = int.tryParse(_jumpCtrl.text.trim());
              if (n != null) Navigator.pop(ctx, n);
            },
            child: Text(lib.t('Go', 'Перейти')),
          ),
        ],
      ),
    );
    if (picked != null && mounted) {
      _goToPos(picked - 1);
    }
  }

  Future<void> _saveModifiedPdf() async {
    if (_saving || widget.onSaveModified == null || _pages.isEmpty) return;
    setState(() => _saving = true);
    try {
      final builtPages = <PdfImagePage>[];
      for (final spec in _pages) {
        final res = await Native.pdfRenderPage(
          widget.base64Pdf,
          spec.originalIndex,
          width: 1450,
        );
        final pngB64 = (res['data'] as String?) ?? '';
        if (pngB64.isEmpty) continue;
        final pngBytes = base64Decode(pngB64);
        builtPages.add(
          await RasterImageTransform.renderToPdfPage(
            pngBytes,
            crop: spec.crop,
            quarterTurns: spec.quarterTurns,
            maxDimension: 1500,
          ),
        );
      }
      if (builtPages.isEmpty) {
        throw StateError(lib.t('No pages to save.', 'Нет страниц для сохранения.'));
      }
      final pdfBytes = PdfImageBuilder.build(builtPages);
      final encoded = base64Encode(pdfBytes);
      await widget.onSaveModified!(encoded);
      if (!mounted) return;
      setState(() {
        _saving = false;
        _dirty = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            lib.t('PDF changes saved to note', 'Изменения PDF сохранены в заметке'),
          ),
        ),
      );
      Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final canEdit = widget.onSaveModified != null && !_loading && _pages.isNotEmpty;
    final activeSpec = _pages.isNotEmpty ? _pages[_currentPos] : null;
    final activeBytes =
        activeSpec == null ? null : _pageCache[activeSpec.originalIndex];

    return Scaffold(
      backgroundColor: cs.surfaceContainerLow,
      appBar: AppBar(
        backgroundColor: cs.surface,
        surfaceTintColor: Colors.transparent,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.fileName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
            ),
            if (!_loading && _pages.isNotEmpty)
              Text(
                lib.t(
                  'Page ${_currentPos + 1} of ${_pages.length}',
                  'Страница ${_currentPos + 1} из ${_pages.length}',
                ),
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
              ),
          ],
        ),
        actions: [
          if (!_loading && _pages.isNotEmpty) ...[
            IconButton(
              tooltip: lib.t('Thumbnails', 'Миниатюры'),
              onPressed: () => setState(() => _showThumbnails = !_showThumbnails),
              icon: Icon(
                Icons.view_sidebar_outlined,
                color: _showThumbnails ? cs.primary : null,
              ),
            ),
            IconButton(
              tooltip: lib.t('Search text in PDF', 'Поиск по тексту PDF'),
              onPressed: () => setState(() => _showSearch = !_showSearch),
              icon: Icon(
                AppIcons.search,
                color: _showSearch ? cs.primary : null,
              ),
            ),
            if (canEdit) ...[
              IconButton(
                tooltip: lib.t('Rotate page 90°', 'Повернуть страницу на 90°'),
                onPressed: _rotateCurrent,
                icon: const Icon(Icons.rotate_right_rounded),
              ),
              IconButton(
                tooltip: lib.t('Crop page', 'Обрезать страницу'),
                onPressed: () =>
                    setState(() => _showCropControls = !_showCropControls),
                icon: Icon(
                  Icons.crop_rounded,
                  color: _showCropControls || (activeSpec != null && !activeSpec.crop.isFull)
                      ? cs.primary
                      : null,
                ),
              ),
            ],
            if (_dirty && canEdit)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: FilledButton.icon(
                  onPressed: _saving ? null : _saveModifiedPdf,
                  icon: _saving
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check_rounded, size: 17),
                  label: Text(lib.t('Save PDF', 'Сохранить')),
                ),
              ),
          ],
          PopupMenuButton<String>(
            icon: const Icon(AppIcons.more),
            onSelected: (v) async {
              if (v == 'open_ext') {
                try {
                  await Native.open(widget.fileName, widget.base64Pdf);
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(e.toString())),
                    );
                  }
                }
              } else if (v == 'download') {
                try {
                  final saved = await Native.saveToDownloads(
                    widget.fileName,
                    widget.base64Pdf,
                  );
                  if (saved != null && mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        duration: const Duration(seconds: 2),
                        content: Text(
                          lib.t('Saved to Downloads', 'Сохранено в Загрузки'),
                        ),
                      ),
                    );
                  }
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(e.toString())),
                    );
                  }
                }
              } else if (v == 'move_prev') {
                _moveCurrentPage(-1);
              } else if (v == 'move_next') {
                _moveCurrentPage(1);
              } else if (v == 'delete_page') {
                _deleteCurrentPage();
              }
            },
            itemBuilder: (_) => [
              if (canEdit && _pages.length > 1) ...[
                PopupMenuItem(
                  value: 'move_prev',
                  enabled: _currentPos > 0,
                  child: Text(lib.t('Move page earlier', 'Переместить страницу раньше')),
                ),
                PopupMenuItem(
                  value: 'move_next',
                  enabled: _currentPos < _pages.length - 1,
                  child: Text(lib.t('Move page later', 'Переместить страницу позже')),
                ),
                PopupMenuItem(
                  value: 'delete_page',
                  child: Text(
                    lib.t('Delete current page', 'Удалить текущую страницу'),
                    style: TextStyle(color: cs.error),
                  ),
                ),
                const PopupMenuDivider(),
              ],
              PopupMenuItem(
                value: 'open_ext',
                child: Text(
                  lib.t('Open in external app', 'Открыть во внешнем приложении'),
                ),
              ),
              PopupMenuItem(
                value: 'download',
                child: Text(lib.t('Save to Downloads', 'Сохранить в Загрузки')),
              ),
            ],
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.picture_as_pdf_rounded, size: 44, color: cs.error),
                    const SizedBox(height: 12),
                    Text(
                      lib.t(
                        'Could not render PDF inside the app.',
                        'Не удалось отобразить PDF во встроенном просмотрщике.',
                      ),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _loadError!,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: () =>
                          Native.open(widget.fileName, widget.base64Pdf),
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: Text(
                        lib.t('Open externally', 'Открыть во внешнем приложении'),
                      ),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              children: [
                if (_showSearch) _buildSearchBar(cs),
                if (_showCropControls && activeSpec != null)
                  _buildCropControls(cs, activeSpec),
                Expanded(
                  child: Row(
                    children: [
                      if (_showThumbnails && wide)
                        _buildThumbnailSidebar(cs),
                      Expanded(
                        child: _buildMainViewport(cs, activeSpec!, activeBytes),
                      ),
                    ],
                  ),
                ),
                if (_showThumbnails && !wide) _buildThumbnailStrip(cs),
                _buildBottomToolbar(cs),
              ],
            ),
    );
  }

  Widget _buildSearchBar(ColorScheme cs) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: .4))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  autofocus: true,
                  onChanged: _runSearch,
                  decoration: InputDecoration(
                    hintText: lib.t('Find text in PDF…', 'Поиск по тексту PDF…'),
                    prefixIcon: const Icon(AppIcons.search, size: 18),
                    isDense: true,
                    filled: true,
                    fillColor: cs.surfaceContainer,
                    border: OutlineInputBorder(
                      borderRadius: AppRadii.brMd,
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (_searchCtrl.text.trim().isNotEmpty) ...[
                Text(
                  _searchHits.isEmpty
                      ? '0'
                      : '${_activeHitIdx + 1}/${_searchHits.length}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: _searchHits.isEmpty ? null : () => _stepSearchHit(-1),
                  icon: const Icon(Icons.keyboard_arrow_up_rounded),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: _searchHits.isEmpty ? null : () => _stepSearchHit(1),
                  icon: const Icon(Icons.keyboard_arrow_down_rounded),
                ),
              ],
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() {
                  _showSearch = false;
                  _searchCtrl.clear();
                  _searchHits = const [];
                }),
                icon: const Icon(AppIcons.close, size: 18),
              ),
            ],
          ),
          if (_searchHits.isNotEmpty)
            SizedBox(
              height: 36,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.only(top: 6),
                itemCount: _searchHits.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, idx) {
                  final hit = _searchHits[idx];
                  final selected = idx == _activeHitIdx;
                  return ActionChip(
                    visualDensity: VisualDensity.compact,
                    backgroundColor: selected
                        ? cs.primary.withValues(alpha: 0.16)
                        : null,
                    label: Text(
                      '${lib.t('p.', 'с.')}${hit.pageIndex + 1}: ${hit.snippet}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    onPressed: () {
                      setState(() => _activeHitIdx = idx);
                      _jumpToOriginalPage(hit.pageIndex);
                    },
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCropControls(ColorScheme cs, _PdfPageSpec spec) {
    Widget slider(String label, double value, double max, ValueChanged<double> onChanged) =>
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 58,
              child: Text(label, style: const TextStyle(fontSize: 12)),
            ),
            SizedBox(
              width: 110,
              child: Slider(
                value: value.clamp(0.0, max),
                min: 0.0,
                max: max,
                onChanged: (v) {
                  setState(() {
                    onChanged(v);
                    _dirty = true;
                  });
                },
              ),
            ),
          ],
        );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: .4))),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          slider(
            lib.t('Left', 'Слева'),
            spec.crop.left,
            (spec.crop.right - 0.15).clamp(0.01, 0.45),
            (v) => spec.crop = spec.crop.copyWith(left: v),
          ),
          slider(
            lib.t('Right', 'Справа'),
            1.0 - spec.crop.right,
            (0.85 - spec.crop.left).clamp(0.01, 0.45),
            (v) => spec.crop = spec.crop.copyWith(right: 1.0 - v),
          ),
          slider(
            lib.t('Top', 'Сверху'),
            spec.crop.top,
            (spec.crop.bottom - 0.15).clamp(0.01, 0.45),
            (v) => spec.crop = spec.crop.copyWith(top: v),
          ),
          slider(
            lib.t('Bottom', 'Снизу'),
            1.0 - spec.crop.bottom,
            (0.85 - spec.crop.top).clamp(0.01, 0.45),
            (v) => spec.crop = spec.crop.copyWith(bottom: 1.0 - v),
          ),
          TextButton(
            onPressed: () => setState(() {
              spec.crop = NormalizedCrop.full;
              _dirty = true;
            }),
            child: Text(lib.t('Reset crop', 'Сбросить')),
          ),
        ],
      ),
    );
  }

  Widget _buildMainViewport(
    ColorScheme cs,
    _PdfPageSpec spec,
    Uint8List? pngBytes,
  ) {
    if (pngBytes == null) {
      _ensurePageRendered(spec.originalIndex);
      return const Center(child: CircularProgressIndicator());
    }
    Widget pageImg = Image.memory(
      pngBytes,
      gaplessPlayback: true,
      fit: BoxFit.contain,
    );
    if (!spec.crop.isFull) {
      pageImg = ClipRect(
        child: Align(
          alignment: Alignment(
            (spec.crop.left + spec.crop.right - 1.0),
            (spec.crop.top + spec.crop.bottom - 1.0),
          ),
          widthFactor: (spec.crop.right - spec.crop.left).clamp(0.15, 1.0),
          heightFactor: (spec.crop.bottom - spec.crop.top).clamp(0.15, 1.0),
          child: pageImg,
        ),
      );
    }
    if (spec.quarterTurns != 0) {
      pageImg = RotatedBox(quarterTurns: spec.quarterTurns, child: pageImg);
    }
    return InteractiveViewer(
      transformationController: _zoomCtrl,
      minScale: 1.0,
      maxScale: 5.0,
      boundaryMargin: const EdgeInsets.all(60),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: AppRadii.brSm,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.14),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: AppRadii.brSm,
              child: pageImg,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildThumbnailTile(int pos, ColorScheme cs, {required bool horizontal}) {
    final spec = _pages[pos];
    final thumb = _thumbCache[spec.originalIndex];
    if (thumb == null) _ensureThumbRendered(spec.originalIndex);
    final active = pos == _currentPos;
    return GestureDetector(
      onTap: () => _goToPos(pos),
      child: Container(
        width: horizontal ? 62 : null,
        margin: horizontal
            ? const EdgeInsets.symmetric(horizontal: 4, vertical: 6)
            : const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          color: active ? cs.primary.withValues(alpha: 0.14) : cs.surface,
          borderRadius: AppRadii.brSm,
          border: Border.all(
            color: active ? cs.primary : cs.outlineVariant.withValues(alpha: 0.5),
            width: active ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: horizontal ? 56 : 112,
              child: thumb != null
                  ? RotatedBox(
                      quarterTurns: spec.quarterTurns,
                      child: Image.memory(
                        thumb,
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                      ),
                    )
                  : const Center(
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      ),
                    ),
            ),
            const SizedBox(height: 3),
            Text(
              '${pos + 1}',
              style: TextStyle(
                fontSize: 11,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? cs.primary : cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildThumbnailSidebar(ColorScheme cs) {
    return Container(
      width: 126,
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(
          right: BorderSide(color: cs.outlineVariant.withValues(alpha: .45)),
        ),
      ),
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: _pages.length,
        itemBuilder: (_, pos) => _buildThumbnailTile(pos, cs, horizontal: false),
      ),
    );
  }

  Widget _buildThumbnailStrip(ColorScheme cs) {
    return Container(
      height: 92,
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(
          top: BorderSide(color: cs.outlineVariant.withValues(alpha: .45)),
        ),
      ),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        itemCount: _pages.length,
        itemBuilder: (_, pos) => _buildThumbnailTile(pos, cs, horizontal: true),
      ),
    );
  }

  Widget _buildBottomToolbar(ColorScheme cs) {
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(
            top: BorderSide(color: cs.outlineVariant.withValues(alpha: .45)),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: lib.t('Previous page', 'Предыдущая страница'),
              onPressed: _currentPos > 0 ? () => _goToPos(_currentPos - 1) : null,
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            TextButton(
              onPressed: _showJumpDialog,
              child: Text(
                '${_currentPos + 1} / ${_pages.length}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            IconButton(
              tooltip: lib.t('Next page', 'Следующая страница'),
              onPressed: _currentPos < _pages.length - 1
                  ? () => _goToPos(_currentPos + 1)
                  : null,
              icon: const Icon(Icons.chevron_right_rounded),
            ),
            const SizedBox(width: 12),
            IconButton(
              tooltip: lib.t('Zoom out', 'Уменьшить'),
              onPressed: () => _setZoom(0.8),
              icon: const Icon(Icons.zoom_out_rounded),
            ),
            IconButton(
              tooltip: lib.t('Reset zoom', 'Сбросить масштаб'),
              onPressed: _resetZoom,
              icon: const Icon(Icons.fit_screen_rounded, size: 20),
            ),
            IconButton(
              tooltip: lib.t('Zoom in', 'Увеличить'),
              onPressed: () => _setZoom(1.25),
              icon: const Icon(Icons.zoom_in_rounded),
            ),
          ],
        ),
      ),
    );
  }
}
