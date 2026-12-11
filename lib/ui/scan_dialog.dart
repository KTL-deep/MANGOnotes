import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../io/pdf_utils.dart';
import '../library.dart';
import '../platform.dart';
import 'icons.dart';
import 'image_transform.dart';
import 'motion.dart';
import 'theme.dart';

/// Multi-page document scanner & scan-to-PDF workflow for Android (camera) and
/// Windows (WIA scanner + image import) with crop, rotate, and color/gray/B&W filters.
Future<({String name, String data})?> showDocumentScanner({
  required BuildContext context,
  required Library lib,
}) {
  return Navigator.of(context).push<({String name, String data})>(
    MaterialPageRoute<({String name, String data})>(
      fullscreenDialog: true,
      builder: (_) => _DocumentScannerPage(lib: lib),
    ),
  );
}

class _ScanPageItem {
  final Uint8List rawBytes;
  int quarterTurns;
  NormalizedCrop crop;
  ScanColorFilter filter;

  _ScanPageItem({
    required this.rawBytes,
    this.quarterTurns = 0,
    this.crop = NormalizedCrop.full,
    this.filter = ScanColorFilter.original,
  });
}

class _DocumentScannerPage extends StatefulWidget {
  final Library lib;

  const _DocumentScannerPage({required this.lib});

  @override
  State<_DocumentScannerPage> createState() => _DocumentScannerPageState();
}

class _DocumentScannerPageState extends State<_DocumentScannerPage> {
  final List<_ScanPageItem> _pages = [];
  int _activeIndex = 0;
  bool _capturing = false;
  bool _building = false;
  bool _showCrop = false;
  late final TextEditingController _nameCtrl;

  Library get lib => widget.lib;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_'
        '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    _nameCtrl = TextEditingController(text: 'scan_$stamp.pdf');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _captureNative() async {
    if (_capturing || _building) return;
    setState(() => _capturing = true);
    try {
      final res = await Native.scanDocument();
      if (res != null && mounted) {
        final b64 = (res['data'] as String?) ?? '';
        if (b64.isNotEmpty) {
          final bytes = base64Decode(b64);
          setState(() {
            _pages.add(_ScanPageItem(rawBytes: bytes));
            _activeIndex = _pages.length - 1;
          });
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  Future<void> _importPhotos() async {
    if (_capturing || _building) return;
    setState(() => _capturing = true);
    try {
      final picked = await Native.pickMultiple();
      final imgRe = RegExp(r'\.(png|jpe?g|webp|bmp|gif)$', caseSensitive: false);
      int added = 0;
      for (final f in picked) {
        final name = (f['name'] as String?) ?? '';
        final b64 = (f['data'] as String?) ?? '';
        if (b64.isEmpty || !imgRe.hasMatch(name)) continue;
        _pages.add(_ScanPageItem(rawBytes: base64Decode(b64)));
        added++;
      }
      if (mounted) {
        setState(() {
          if (added > 0) _activeIndex = _pages.length - 1;
        });
        if (picked.isNotEmpty && added == 0) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                lib.t(
                  'Please choose image files (PNG, JPG, WebP, BMP).',
                  'Выберите изображения (PNG, JPG, WebP, BMP).',
                ),
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  void _moveActive(int delta) {
    final target = _activeIndex + delta;
    if (target < 0 || target >= _pages.length) return;
    AppMotion.hapticSelection();
    setState(() {
      final item = _pages.removeAt(_activeIndex);
      _pages.insert(target, item);
      _activeIndex = target;
    });
  }

  void _deleteActive() {
    if (_pages.isEmpty) return;
    AppMotion.hapticSelection();
    setState(() {
      _pages.removeAt(_activeIndex);
      if (_activeIndex >= _pages.length && _pages.isNotEmpty) {
        _activeIndex = _pages.length - 1;
      }
    });
  }

  Future<void> _buildAndFinish() async {
    if (_pages.isEmpty || _building) return;
    setState(() => _building = true);
    try {
      final built = <PdfImagePage>[];
      for (final p in _pages) {
        built.add(
          await RasterImageTransform.renderToPdfPage(
            p.rawBytes,
            crop: p.crop,
            quarterTurns: p.quarterTurns,
            filter: p.filter,
            maxDimension: 1550,
          ),
        );
      }
      final pdfBytes = PdfImageBuilder.build(built);
      var rawName = _nameCtrl.text.trim();
      if (rawName.isEmpty) rawName = 'scan.pdf';
      if (!rawName.toLowerCase().endsWith('.pdf')) rawName = '$rawName.pdf';
      if (!mounted) return;
      Navigator.pop(context, (name: rawName, data: base64Encode(pdfBytes)));
    } catch (e) {
      if (mounted) {
        setState(() => _building = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final active = _pages.isNotEmpty ? _pages[_activeIndex] : null;
    final captureLabel = Platform.isAndroid
        ? lib.t('Camera', 'Камера')
        : lib.t('Scanner (WIA)', 'Сканер (WIA)');
    final captureIcon = Platform.isAndroid
        ? Icons.camera_alt_rounded
        : Icons.document_scanner_rounded;

    return Scaffold(
      backgroundColor: cs.surfaceContainerLow,
      appBar: AppBar(
        backgroundColor: cs.surface,
        surfaceTintColor: Colors.transparent,
        title: Text(
          lib.t('Scan Document', 'Сканировать документ'),
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        actions: [
          if (_pages.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: FilledButton.icon(
                key: const ValueKey('scan-save-pdf'),
                onPressed: _building ? null : _buildAndFinish,
                icon: _building
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.picture_as_pdf_rounded, size: 17),
                label: Text(
                  lib.t(
                    'Save PDF (${_pages.length})',
                    'Сохранить PDF (${_pages.length})',
                  ),
                ),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Container(
            color: cs.surface,
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey('scan-capture-native'),
                  onPressed: _capturing || _building ? null : _captureNative,
                  icon: Icon(captureIcon, size: 18),
                  label: Text(captureLabel),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('scan-import-photos'),
                  onPressed: _capturing || _building ? null : _importPhotos,
                  icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                  label: Text(lib.t('Add photo(s)', 'Добавить фото')),
                ),
                SizedBox(
                  width: 210,
                  child: TextField(
                    controller: _nameCtrl,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: lib.t('PDF file name', 'Имя PDF-файла'),
                      border: const OutlineInputBorder(),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (active != null && _showCrop) _buildCropBar(cs, active),
          Expanded(
            child: active == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.document_scanner_rounded,
                            size: 52,
                            color: cs.primary.withValues(alpha: 0.7),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            lib.t(
                              'Capture pages with camera/scanner or add photos to assemble a multi-page PDF scan.',
                              'Снимите страницы камерой или сканером либо добавьте фото, чтобы собрать многостраничный PDF-скан.',
                            ),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 14.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : _buildPreview(cs, active),
          ),
          if (active != null) ...[
            _buildPageControls(cs, active),
            if (_pages.length > 1) _buildPageStrip(cs),
          ],
        ],
      ),
    );
  }

  Widget _buildPreview(ColorScheme cs, _ScanPageItem item) {
    Widget img = Image.memory(
      item.rawBytes,
      gaplessPlayback: true,
      fit: BoxFit.contain,
    );
    final cf = RasterImageTransform.colorFilterFor(item.filter);
    if (cf != null) {
      img = ColorFiltered(colorFilter: cf, child: img);
    }
    if (!item.crop.isFull) {
      img = ClipRect(
        child: Align(
          alignment: Alignment(
            item.crop.left + item.crop.right - 1.0,
            item.crop.top + item.crop.bottom - 1.0,
          ),
          widthFactor: (item.crop.right - item.crop.left).clamp(0.15, 1.0),
          heightFactor: (item.crop.bottom - item.crop.top).clamp(0.15, 1.0),
          child: img,
        ),
      );
    }
    if (item.quarterTurns != 0) {
      img = RotatedBox(quarterTurns: item.quarterTurns, child: img);
    }
    return InteractiveViewer(
      minScale: 1.0,
      maxScale: 4.0,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: AppRadii.brMd,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.14),
                  blurRadius: 16,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            child: ClipRRect(borderRadius: AppRadii.brMd, child: img),
          ),
        ),
      ),
    );
  }

  Widget _buildCropBar(ColorScheme cs, _ScanPageItem item) {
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
                onChanged: (v) => setState(() => onChanged(v)),
              ),
            ),
          ],
        );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(
          top: BorderSide(color: cs.outlineVariant.withValues(alpha: .35)),
          bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: .35)),
        ),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          slider(
            lib.t('Left', 'Слева'),
            item.crop.left,
            (item.crop.right - 0.15).clamp(0.01, 0.45),
            (v) => item.crop = item.crop.copyWith(left: v),
          ),
          slider(
            lib.t('Right', 'Справа'),
            1.0 - item.crop.right,
            (0.85 - item.crop.left).clamp(0.01, 0.45),
            (v) => item.crop = item.crop.copyWith(right: 1.0 - v),
          ),
          slider(
            lib.t('Top', 'Сверху'),
            item.crop.top,
            (item.crop.bottom - 0.15).clamp(0.01, 0.45),
            (v) => item.crop = item.crop.copyWith(top: v),
          ),
          slider(
            lib.t('Bottom', 'Снизу'),
            1.0 - item.crop.bottom,
            (0.85 - item.crop.top).clamp(0.01, 0.45),
            (v) => item.crop = item.crop.copyWith(bottom: 1.0 - v),
          ),
          TextButton(
            onPressed: () => setState(() => item.crop = NormalizedCrop.full),
            child: Text(lib.t('Reset crop', 'Сбросить')),
          ),
        ],
      ),
    );
  }

  Widget _buildPageControls(ColorScheme cs, _ScanPageItem item) {
    return SafeArea(
      top: false,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(
            top: BorderSide(color: cs.outlineVariant.withValues(alpha: .45)),
          ),
        ),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SegmentedButton<ScanColorFilter>(
              segments: [
                ButtonSegment(
                  value: ScanColorFilter.original,
                  label: Text(lib.t('Color', 'Цвет')),
                ),
                ButtonSegment(
                  value: ScanColorFilter.grayscale,
                  label: Text(lib.t('Gray', 'Серый')),
                ),
                ButtonSegment(
                  value: ScanColorFilter.blackAndWhite,
                  label: Text(lib.t('B&W', 'Ч/Б')),
                ),
              ],
              selected: {item.filter},
              onSelectionChanged: (s) => setState(() => item.filter = s.first),
            ),
            IconButton(
              tooltip: lib.t('Rotate 90°', 'Повернуть на 90°'),
              onPressed: () => setState(
                () => item.quarterTurns = (item.quarterTurns + 1) % 4,
              ),
              icon: const Icon(Icons.rotate_right_rounded),
            ),
            IconButton(
              tooltip: lib.t('Crop frame', 'Обрезка рамки'),
              onPressed: () => setState(() => _showCrop = !_showCrop),
              icon: Icon(
                Icons.crop_rounded,
                color: _showCrop || !item.crop.isFull ? cs.primary : null,
              ),
            ),
            if (_pages.length > 1) ...[
              IconButton(
                tooltip: lib.t('Move page earlier', 'Переместить раньше'),
                onPressed: _activeIndex > 0 ? () => _moveActive(-1) : null,
                icon: const Icon(Icons.arrow_back_rounded, size: 19),
              ),
              IconButton(
                tooltip: lib.t('Move page later', 'Переместить позже'),
                onPressed: _activeIndex < _pages.length - 1
                    ? () => _moveActive(1)
                    : null,
                icon: const Icon(Icons.arrow_forward_rounded, size: 19),
              ),
            ],
            IconButton(
              tooltip: lib.t('Delete page', 'Удалить страницу'),
              onPressed: _deleteActive,
              icon: Icon(AppIcons.trash, color: cs.error, size: 20),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPageStrip(ColorScheme cs) {
    return Container(
      height: 78,
      color: cs.surfaceContainerLow,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        itemCount: _pages.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, idx) {
          final p = _pages[idx];
          final selected = idx == _activeIndex;
          return GestureDetector(
            onTap: () => setState(() => _activeIndex = idx),
            child: Container(
              width: 54,
              decoration: BoxDecoration(
                color: cs.surface,
                borderRadius: AppRadii.brSm,
                border: Border.all(
                  color: selected ? cs.primary : cs.outlineVariant,
                  width: selected ? 2 : 1,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RotatedBox(
                    quarterTurns: p.quarterTurns,
                    child: Image.memory(
                      p.rawBytes,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    ),
                  ),
                  Positioned(
                    right: 2,
                    bottom: 2,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        '${idx + 1}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
