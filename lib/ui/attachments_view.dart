import 'dart:async';
import 'package:flutter/material.dart';
import '../data/image_cache.dart';
import '../drawing.dart';
import '../library.dart';
import '../models.dart';
import '../platform.dart';
import 'icons.dart';
import 'motion.dart';
import 'theme.dart';

/// Dedicated catalog view for the "Attachments" sidebar tab.
/// Displays actual attachments (images, documents/PDFs, sketches, link cards)
/// with category filtering, search, quick open/save actions, and a clickable
/// badge indicating which note each attachment belongs to.
class AttachmentsCatalogView extends StatefulWidget {
  final Library lib;
  final VoidCallback? onBackToFolders;
  final void Function(Note note) onOpenSourceNote;
  final void Function(Object error) onError;

  const AttachmentsCatalogView({
    super.key,
    required this.lib,
    this.onBackToFolders,
    required this.onOpenSourceNote,
    required this.onError,
  });

  @override
  State<AttachmentsCatalogView> createState() => _AttachmentsCatalogViewState();
}

class _AttachmentsCatalogViewState extends State<AttachmentsCatalogView> {
  String _category = 'all';
  String _query = '';
  final TextEditingController _search = TextEditingController();

  Library get lib => widget.lib;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  // Check again after asynchronous work so stale cards cannot open files
  // from a note that has since been deleted, locked or replaced.
  bool _isAvailable(AttachmentCatalogItem item) =>
      !item.note.locked &&
      !item.note.purged &&
      item.note.deleted == null &&
      lib.notes.contains(item.note) &&
      item.note.blocks.any((b) => identical(b, item.block));

  Future<String?> _ensureData(AttachmentCatalogItem item) async {
    if (!_isAvailable(item)) return null;
    final path = item.block['relPath'] as String?;
    final existing = item.block['data'] as String?;
    final data = existing != null
        ? existing
        : path == null
        ? null
        : await lib.attachments.readBase64(path);
    return _isAvailable(item) ? data : null;
  }

  ImageProvider? _image(AttachmentCatalogItem item, {int? width}) {
    if (!_isAvailable(item)) return null;
    final path = item.block['relPath'] as String?;
    final data = item.block['data'] as String?;
    ImageProvider? provider;
    try {
      if (path != null) {
        // Decode only the visible file asynchronously; don't hydrate the note.
        provider = FileImage(lib.attachments.fileFor(path));
      } else if (data != null && data.isNotEmpty) {
        provider = ImageByteCache.providerFor(data, idHint: item.id);
      }
    } on FormatException {
      return null;
    }
    return provider == null
        ? null
        : ResizeImage.resizeIfNeeded(width, null, provider);
  }

  void _openSource(AttachmentCatalogItem item) {
    if (_isAvailable(item)) widget.onOpenSourceNote(item.note);
  }

  bool _isFile(AttachmentCatalogItem item) =>
      item.kind != 'link' && item.kind != 'drawing';

  Future<void> _openAttachment(AttachmentCatalogItem item) async {
    if (!_isAvailable(item)) return;
    try {
      if (item.kind == 'link') {
        final url = (item.block['url'] as String?) ?? '';
        if (url.isNotEmpty) await Native.openUrl(url);
      } else if (item.kind == 'drawing') {
        _openSource(item);
      } else {
        final data = await _ensureData(item);
        if (!mounted || !_isAvailable(item)) return;
        if (data == null) {
          throw StateError(
            lib.t(
              'Attachment content is unavailable.',
              'Содержимое вложения недоступно.',
            ),
          );
        }
        await Native.open(item.title, data);
      }
    } catch (e) {
      if (mounted && _isAvailable(item)) widget.onError(e);
    }
  }

  Future<void> _previewAttachment(AttachmentCatalogItem item) async {
    if (!_isAvailable(item)) return;
    await showDialog<void>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: lib,
        builder: (_, _) {
          if (!_isAvailable(item)) {
            return AlertDialog(
              content: Text(
                lib.t('Attachment is unavailable.', 'Вложение недоступно.'),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(lib.t('Close', 'Закрыть')),
                ),
              ],
            );
          }
          final image = item.kind == 'image' ? _image(item) : null;
          return AlertDialog(
            title: Text(item.title),
            content: SizedBox(
              width: 580,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (image != null)
                      SizedBox(
                        height: 300,
                        // Clip the fixed viewport, not the transformed picture:
                        // zoom and pan must respect the same rounded image edge
                        // as the note editor without scaling the corner radius.
                        child: ClipRRect(
                          borderRadius: AppRadii.brMd,
                          clipBehavior: Clip.antiAlias,
                          child: InteractiveViewer(
                            maxScale: 5,
                            child: Image(
                              image: image,
                              errorBuilder: (_, _, _) =>
                                  const Icon(Icons.broken_image_outlined),
                            ),
                          ),
                        ),
                      ),
                    if (item.kind == 'drawing')
                      SizedBox(
                        height: 230,
                        width: double.infinity,
                        child: ColoredBox(
                          color: Colors.white,
                          child: CustomPaint(
                            painter: InkPainter(
                              item.block['strokes'] as List? ?? const [],
                              grid: false,
                            ),
                          ),
                        ),
                      ),
                    if (item.subtitle.isNotEmpty) Text(item.subtitle),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(context);
                  _openSource(item);
                },
                child: Text(lib.t('Go to note', 'Перейти к заметке')),
              ),
              if (_isFile(item))
                TextButton(
                  onPressed: () => _downloadAttachment(item),
                  child: Text(lib.t('Save', 'Скачать')),
                ),
              if (item.kind != 'drawing')
                TextButton(
                  onPressed: () => _openAttachment(item),
                  child: Text(lib.t('Open', 'Открыть')),
                ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(lib.t('Close', 'Закрыть')),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _downloadAttachment(AttachmentCatalogItem item) async {
    try {
      final data = await _ensureData(item);
      if (!mounted || !_isAvailable(item) || data == null) return;
      final saved = await Native.saveToDownloads(item.title, data);
      if (saved != null && mounted) {
        final messenger = ScaffoldMessenger.of(context);
        messenger.hideCurrentSnackBar();
        final ctrl = messenger.showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 2),
            content: Text(lib.t('Saved to Downloads', 'Сохранено в Загрузки')),
          ),
        );
        Timer(const Duration(seconds: 2), () {
          if (mounted) ctrl.close();
        });
      }
    } catch (e) {
      widget.onError(e);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: lib,
    builder: (context, _) => _buildCatalog(context),
  );

  Widget _buildCatalog(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final phone = width < 700;
    final items = lib.attachmentCatalog(category: _category, query: _query);

    final categories = [
      ('all', lib.t('All', 'Все')),
      ('image', lib.t('Images', 'Изображения')),
      ('docs', lib.t('Documents', 'Документы')),
      ('pdf', lib.t('PDF', 'PDF')),
      ('audio', lib.t('Audio', 'Аудио')),
      ('video', lib.t('Video', 'Видео')),
      ('drawing', lib.t('Drawings', 'Рисунки')),
      ('link', lib.t('Links', 'Ссылки')),
    ];

    return Container(
      key: const ValueKey('attachments-catalog-view'),
      color: cs.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 16, 0),
            child: Row(
              children: [
                if (widget.onBackToFolders != null)
                  TextButton.icon(
                    onPressed: widget.onBackToFolders,
                    icon: const Icon(AppIcons.back, size: 24),
                    label: Text(
                      lib.t('Folders', 'Папки'),
                      style: const TextStyle(fontSize: 16),
                    ),
                  ),
                const Spacer(),
                Text(
                  '${items.length}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
            child: Text(
              lib.t('Attachments', 'Вложения'),
              style: TextStyle(
                fontSize: phone ? 32 : 26,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.7,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: TextField(
              controller: _search,
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                hintText: lib.t('Search attachments', 'Поиск вложений'),
                prefixIcon: const Icon(AppIcons.search, size: 20),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                        icon: const Icon(AppIcons.clear, size: 18),
                      ),
                filled: true,
                fillColor: cs.surfaceContainer,
                border: OutlineInputBorder(
                  borderRadius: AppRadii.brLg,
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: AppRadii.brLg,
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
              ),
            ),
          ),
          const SizedBox(height: PanelSpacing.field),
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: AppMotion.scrollPhysics(
                context,
                alwaysScrollable: false,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 18),
              itemCount: categories.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, idx) {
                final cat = categories[idx];
                final selected = _category == cat.$1;
                return ChoiceChip(
                  key: ValueKey('att-cat-${cat.$1}'),
                  label: Text(
                    cat.$2,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  selected: selected,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => _category = cat.$1),
                );
              },
            ),
          ),
          const SizedBox(height: PanelSpacing.section),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          AppIcons.attachments,
                          size: 40,
                          color: cs.onSurfaceVariant.withValues(alpha: .45),
                        ),
                        const SizedBox(height: PanelSpacing.field),
                        Text(
                          lib.t('No attachments', 'Нет вложений'),
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final cols = (constraints.maxWidth / 250).floor().clamp(
                        1,
                        4,
                      );
                      return GridView.builder(
                        physics: AppMotion.scrollPhysics(context),
                        padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          crossAxisSpacing: 14,
                          mainAxisSpacing: 14,
                          childAspectRatio: cols == 1 ? 2.3 : 1.08,
                        ),
                        itemCount: items.length,
                        itemBuilder: (_, index) => _buildCard(items[index], cs),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildCard(AttachmentCatalogItem item, ColorScheme cs) {
    final noteLabel = item.note.effectiveTitle.isEmpty
        ? lib.t('New Note', 'Новая заметка')
        : item.note.effectiveTitle;

    Widget preview;
    if (item.kind == 'image') {
      final provider = _image(item, width: 520);
      preview = provider == null
          ? const Icon(Icons.image_not_supported_outlined)
          : Image(
              image: provider,
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.broken_image_outlined),
            );
    } else if (item.kind == 'drawing') {
      final rawStrokes = (item.block['strokes'] as List? ?? const []);
      preview = Container(
        color: Colors.white,
        padding: const EdgeInsets.all(8),
        child: CustomPaint(
          painter: InkPainter(rawStrokes, grid: false),
          child: const SizedBox.expand(),
        ),
      );
    } else {
      final icon = switch (item.kind) {
        'pdf' => Icons.picture_as_pdf_rounded,
        'link' => AppIcons.link,
        'audio' => Icons.audio_file_outlined,
        'video' => Icons.video_file_outlined,
        _ => Icons.insert_drive_file_rounded,
      };
      preview = Center(
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: cs.primary.withValues(alpha: .12),
            borderRadius: AppRadii.brMd,
          ),
          child: Icon(icon, size: 26, color: cs.primary),
        ),
      );
    }

    return Container(
      key: ValueKey('att-card-${item.id}'),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: AppRadii.brLg,
        border: Border.all(color: cs.outlineVariant.withValues(alpha: .5)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: InkWell(
              onTap: () => _previewAttachment(item),
              child: Container(
                color: cs.surfaceContainer.withValues(alpha: .55),
                child: preview,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (_isFile(item))
                      IconButton(
                        tooltip: lib.t(
                          'Save to Downloads',
                          'Скачать в Загрузки',
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _downloadAttachment(item),
                        icon: const Icon(Icons.download_rounded, size: 17),
                      ),
                  ],
                ),
                if (item.subtitle.isNotEmpty)
                  Text(
                    item.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(height: PanelSpacing.tight),
                InkWell(
                  key: ValueKey('att-source-${item.id}'),
                  borderRadius: AppRadii.brPill,
                  onTap: () => _openSource(item),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: .12),
                      borderRadius: AppRadii.brPill,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.description_outlined,
                          size: 12.5,
                          color: cs.primary,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            '${lib.t('From', 'Из')}: $noteLabel',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: cs.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
