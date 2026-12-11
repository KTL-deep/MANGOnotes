import 'dart:async';
import 'package:flutter/material.dart';
import '../data/image_cache.dart';
import '../drawing.dart';
import '../library.dart';
import '../models.dart';
import '../platform.dart';
import 'icons.dart';
import 'motion.dart';
import 'pdf_viewer.dart';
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
  String _category = 'all'; // 'all' | 'image' | 'docs' | 'drawing' | 'link'
  String _query = '';
  bool _compactList = false;
  final TextEditingController _search = TextEditingController();
  final Set<String> _hydratingIds = {};

  Library get lib => widget.lib;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<String?> _ensureData(AttachmentCatalogItem item) async {
    final existing = item.block['data'] as String?;
    if (existing != null && existing.isNotEmpty) return existing;
    await lib.ensureNoteAttachmentsLoaded(item.note);
    return item.block['data'] as String?;
  }

  void _triggerLazyHydrate(AttachmentCatalogItem item) {
    if (item.kind != 'image') return;
    final data = item.block['data'] as String?;
    if (data != null && data.isNotEmpty) return;
    if (item.block['relPath'] is! String) return;
    if (!_hydratingIds.add(item.id)) return;
    lib.ensureNoteAttachmentsLoaded(item.note).whenComplete(() {
      _hydratingIds.remove(item.id);
      if (mounted) setState(() {});
    });
  }

  Future<void> _openAttachment(AttachmentCatalogItem item) async {
    try {
      if (item.kind == 'link') {
        final url = (item.block['url'] as String?) ?? '';
        if (url.isNotEmpty) await Native.openUrl(url);
        return;
      }
      if (item.kind == 'drawing') {
        widget.onOpenSourceNote(item.note);
        return;
      }
      final data = await _ensureData(item);
      if (data == null || data.isEmpty) {
        throw StateError(
          lib.t('Attachment content is unavailable.', 'Содержимое вложения недоступно.'),
        );
      }
      if (item.kind == 'image') {
        if (!mounted) return;
        final provider = ImageByteCache.providerFor(
          data,
          idHint: (item.block['sha256'] ?? item.block['attachmentId'] ?? item.id)
              .toString(),
        );
        await showDialog<void>(
          context: context,
          builder: (_) => Dialog(
            backgroundColor: Colors.transparent,
            insetPadding: const EdgeInsets.all(24),
            child: ClipRRect(
              borderRadius: AppRadii.brLg,
              child: Container(
                color: Theme.of(context).colorScheme.surface,
                child: Stack(
                  children: [
                    InteractiveViewer(
                      maxScale: 5.0,
                      child: Image(image: provider, gaplessPlayback: true),
                    ),
                    Positioned(
                      right: 10,
                      top: 10,
                      child: IconButton.filledTonal(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(AppIcons.close),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        return;
      }
      if (item.kind == 'pdf') {
        if (!mounted) return;
        await showBuiltInPdfViewer(
          context: context,
          lib: lib,
          fileName: item.title,
          base64Pdf: data,
          onSaveModified: (updatedPdf) async {
            item.block['data'] = updatedPdf;
            item.block.remove('relPath');
            item.block.remove('sha256');
            lib.changed(item.note);
            if (mounted) setState(() {});
          },
        );
        return;
      }
      await Native.open(item.title, data);
    } catch (e) {
      widget.onError(e);
    }
  }

  Future<void> _renameAttachment(AttachmentCatalogItem item) async {
    if (item.kind != 'image' && item.kind != 'pdf' && item.kind != 'file') {
      return;
    }
    final ctrl = TextEditingController(text: item.title);
    final nextName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(lib.t('Rename attachment', 'Переименовать вложение')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: lib.t('File name', 'Имя файла'),
          ),
          onSubmitted: (v) {
            if (v.trim().isNotEmpty) Navigator.pop(ctx, v.trim());
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(lib.t('Cancel', 'Отмена')),
          ),
          FilledButton(
            onPressed: () {
              final v = ctrl.text.trim();
              if (v.isNotEmpty) Navigator.pop(ctx, v);
            },
            child: Text(lib.t('Save', 'Сохранить')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (nextName == null || nextName == item.title || !mounted) return;
    item.block['name'] = nextName;
    lib.changed(item.note);
    setState(() {});
  }

  Future<void> _downloadAttachment(AttachmentCatalogItem item) async {
    try {
      final data = await _ensureData(item);
      if (data == null || data.isEmpty) return;
      final saved = await Native.saveToDownloads(item.title, data);
      if (saved != null && mounted) {
        final messenger = ScaffoldMessenger.of(context);
        messenger.hideCurrentSnackBar();
        final ctrl = messenger.showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 2),
            content: Text(
              lib.t('Saved to Downloads', 'Сохранено в Загрузки'),
            ),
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
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final phone = width < 700;
    final items = lib.attachmentCatalog(category: _category, query: _query);

    final categories = [
      ('all', lib.t('All', 'Все')),
      ('image', lib.t('Images', 'Изображения')),
      ('docs', lib.t('Documents', 'Документы')),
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
                IconButton(
                  key: const ValueKey('att-view-toggle'),
                  tooltip: _compactList
                      ? lib.t('Grid view', 'Вид сеткой')
                      : lib.t('Compact list', 'Компактный список'),
                  onPressed: () => setState(() => _compactList = !_compactList),
                  icon: Icon(
                    _compactList
                        ? Icons.grid_view_rounded
                        : Icons.view_list_rounded,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 4),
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
          const SizedBox(height: 12),
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: AppMotion.scrollPhysics(context, alwaysScrollable: false),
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
          const SizedBox(height: 14),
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
                        const SizedBox(height: 10),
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
                : _compactList
                ? ListView.separated(
                    physics: AppMotion.scrollPhysics(context),
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, index) =>
                        _buildCompactRow(items[index], cs),
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final cols = (constraints.maxWidth / 250).floor().clamp(1, 4);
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
    _triggerLazyHydrate(item);
    final noteLabel = item.note.effectiveTitle.isEmpty
        ? lib.t('New Note', 'Новая заметка')
        : item.note.effectiveTitle;

    Widget preview;
    if (item.kind == 'image') {
      final data = item.block['data'] as String?;
      if (data != null && data.isNotEmpty) {
        final provider = ImageByteCache.providerFor(
          data,
          idHint: (item.block['sha256'] ?? item.block['attachmentId'] ?? item.id)
              .toString(),
        );
        preview = Image(
          image: provider,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          width: double.infinity,
          height: double.infinity,
          errorBuilder: (_, _, _) => Icon(
            Icons.broken_image_rounded,
            size: 32,
            color: cs.onSurfaceVariant,
          ),
        );
      } else {
        preview = Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2, color: cs.primary),
          ),
        );
      }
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
              onTap: () => _openAttachment(item),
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
                    if (item.kind == 'image' ||
                        item.kind == 'pdf' ||
                        item.kind == 'file') ...[
                      IconButton(
                        tooltip: lib.t('Rename', 'Переименовать'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _renameAttachment(item),
                        icon: const Icon(AppIcons.rename, size: 16),
                      ),
                      IconButton(
                        tooltip: lib.t('Save to Downloads', 'Скачать в Загрузки'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _downloadAttachment(item),
                        icon: const Icon(Icons.download_rounded, size: 17),
                      ),
                    ],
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
                const SizedBox(height: 6),
                InkWell(
                  key: ValueKey('att-source-${item.id}'),
                  borderRadius: AppRadii.brPill,
                  onTap: () => widget.onOpenSourceNote(item.note),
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

  Widget _buildCompactRow(AttachmentCatalogItem item, ColorScheme cs) {
    _triggerLazyHydrate(item);
    final noteLabel = item.note.effectiveTitle.isEmpty
        ? lib.t('New Note', 'Новая заметка')
        : item.note.effectiveTitle;
    final icon = switch (item.kind) {
      'image' => Icons.image_outlined,
      'pdf' => Icons.picture_as_pdf_rounded,
      'drawing' => AppIcons.draw,
      'link' => AppIcons.link,
      _ => Icons.insert_drive_file_rounded,
    };
    return Material(
      color: cs.surfaceContainerLow,
      borderRadius: AppRadii.brMd,
      child: InkWell(
        borderRadius: AppRadii.brMd,
        onTap: () => _openAttachment(item),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: AppRadii.brMd,
            border: Border.all(color: cs.outlineVariant.withValues(alpha: .45)),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: .12),
                  borderRadius: AppRadii.brSm,
                ),
                child: Icon(icon, size: 19, color: cs.primary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${item.subtitle.isNotEmpty ? '${item.subtitle} · ' : ''}${lib.t('From', 'Из')}: $noteLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: lib.t('Open source note', 'Открыть заметку'),
                visualDensity: VisualDensity.compact,
                onPressed: () => widget.onOpenSourceNote(item.note),
                icon: Icon(Icons.description_outlined, size: 17, color: cs.primary),
              ),
              if (item.kind == 'image' ||
                  item.kind == 'pdf' ||
                  item.kind == 'file') ...[
                IconButton(
                  tooltip: lib.t('Rename', 'Переименовать'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _renameAttachment(item),
                  icon: const Icon(AppIcons.rename, size: 16),
                ),
                IconButton(
                  tooltip: lib.t('Save to Downloads', 'Скачать в Загрузки'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _downloadAttachment(item),
                  icon: const Icon(Icons.download_rounded, size: 17),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
