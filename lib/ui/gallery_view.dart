import 'package:flutter/material.dart';
import '../data/image_cache.dart';
import '../drawing.dart';
import '../library.dart';
import '../models.dart';
import 'tag_pill.dart';

/// Adaptive card grid view for browsing notes visually with text/attachment/
/// drawing thumbnails, date grouping, sorting, multi-select, pin badges,
/// context menus, and drag-and-drop into sidebar folders.
class GalleryViewWidget<TDrag extends Object> extends StatelessWidget {
  final Library lib;
  final List<Note> notes;
  final String? selectedId;
  final Set<String> selectedIds;
  final bool selectMode;
  final String Function(Note) dateGroupOf;
  final String Function(String) folderNameOf;
  final TDrag Function(Note) dragDataOf;
  final void Function(Note) onTapNote;
  final void Function(Note)? onDoubleTapNote;
  final void Function(Note, Offset) onContextMenu;

  const GalleryViewWidget({
    super.key,
    required this.lib,
    required this.notes,
    required this.selectedId,
    required this.selectedIds,
    required this.selectMode,
    required this.dateGroupOf,
    required this.folderNameOf,
    required this.dragDataOf,
    required this.onTapNote,
    this.onDoubleTapNote,
    required this.onContextMenu,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (notes.isEmpty) {
      return Center(
        child: Text(
          lib.t('No Notes', 'Нет заметок'),
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w600,
            color: cs.onSurfaceVariant,
          ),
        ),
      );
    }

    // Group notes preserving order from Library.visible()
    final sections = <({String label, List<Note> items})>[];
    for (final n in notes) {
      final g = dateGroupOf(n);
      if (sections.isEmpty || sections.last.label != g) {
        sections.add((label: g, items: [n]));
      } else {
        sections.last.items.add(n);
      }
    }

    return CustomScrollView(
      key: const ValueKey('gallery-grid'),
      slivers: [
        for (final sec in sections) ...[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
            sliver: SliverToBoxAdapter(
              child: Text(
                sec.label,
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.3,
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 235,
                mainAxisExtent: 226,
                crossAxisSpacing: 14,
                mainAxisSpacing: 14,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => _buildCard(context, sec.items[i]),
                childCount: sec.items.length,
              ),
            ),
          ),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }

  Widget _buildCard(BuildContext context, Note n) {
    final cs = Theme.of(context).colorScheme;
    final isMultiSelected = selectedIds.contains(n.id);
    final isSelected = isMultiSelected || selectedId == n.id;
    final title = n.locked
        ? lib.t('Protected note', 'Защищённая заметка')
        : n.effectiveTitle.isEmpty
        ? lib.t('New Note', 'Новая заметка')
        : n.effectiveTitle;
    final dt = DateTime.fromMillisecondsSinceEpoch(n.updated);
    final dateStr =
        '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}';
    final tagList = n.locked ? const <String>[] : n.tagSet.take(2).toList();

    final card = GestureDetector(
      onSecondaryTapDown: (d) => onContextMenu(n, d.globalPosition),
      onLongPressStart: (d) => onContextMenu(n, d.globalPosition),
      onDoubleTap: onDoubleTapNote == null ? null : () => onDoubleTapNote!(n),
      child: Material(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          key: ValueKey('gallery-card-${n.id}'),
          borderRadius: BorderRadius.circular(14),
          onTap: () => onTapNote(n),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isSelected
                    ? cs.primary
                    : cs.outlineVariant.withValues(alpha: .6),
                width: isSelected ? 2 : 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: .04),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Thumbnail / visual preview area
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRRect(
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(13),
                        ),
                        child: Container(
                          color: cs.surfaceContainerLow,
                          child: _thumbnail(context, n),
                        ),
                      ),
                      if (selectMode || selectedIds.isNotEmpty)
                        Positioned(
                          top: 8,
                          right: 8,
                          child: Container(
                            decoration: BoxDecoration(
                              color: cs.surface.withValues(alpha: .9),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              isMultiSelected
                                  ? Icons.check_circle
                                  : Icons.radio_button_unchecked,
                              size: 20,
                              color: isMultiSelected
                                  ? cs.primary
                                  : cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (n.pinned)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: cs.surface.withValues(alpha: .88),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Icon(
                              Icons.push_pin,
                              size: 13,
                              color: cs.primary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                // Metadata footer
                Padding(
                  padding: const EdgeInsets.fromLTRB(11, 8, 11, 9),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (n.locked) ...[
                            Icon(
                              Icons.lock_outline,
                              size: 13,
                              color: cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Text(
                            dateStr,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              folderNameOf(n.folder),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (tagList.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Wrap(
                          spacing: 4,
                          runSpacing: 2,
                          children: [
                            for (final t in tagList)
                              TagPill(tag: t, fontSize: 10.5),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return LongPressDraggable<TDrag>(
      data: dragDataOf(n),
      delay: const Duration(milliseconds: 550),
      feedback: Material(
        elevation: 8,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: 210,
          padding: const EdgeInsets.all(12),
          child: Text(
            selectedIds.contains(n.id) && selectedIds.length > 1
                ? lib.noteCount(selectedIds.length)
                : title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
      ),
      child: card,
    );
  }

  Widget _thumbnail(BuildContext context, Note n) {
    final cs = Theme.of(context).colorScheme;
    if (n.locked) {
      return Center(
        child: Icon(
          Icons.lock_outline,
          size: 36,
          color: cs.onSurfaceVariant.withValues(alpha: .55),
        ),
      );
    }

    // 1. Prefer image attachment thumbnail
    final img = n.blocks
        .where(
          (b) =>
              b['type'] == 'file' &&
              b['data'] is String &&
              (b['data'] as String).isNotEmpty &&
              RegExp(
                r'\.(png|jpe?g|gif|webp)$',
                caseSensitive: false,
              ).hasMatch((b['name'] as String?) ?? ''),
        )
        .firstOrNull;
    if (img != null) {
      return Image(
        image: ImageByteCache.providerFor(
          img['data'] as String,
          idHint: (img['sha256'] ?? img['attachmentId'] ?? img['id'])?.toString(),
        ),
        gaplessPlayback: true,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const Center(
          child: Icon(Icons.image_not_supported_outlined, size: 28),
        ),
      );
    }

    // 2. Drawing preview thumbnail
    final drawing = n.blocks
        .where(
          (b) =>
              b['type'] == 'drawing' &&
              b['strokes'] is List &&
              (b['strokes'] as List).isNotEmpty,
        )
        .firstOrNull;
    if (drawing != null) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: CustomPaint(
          painter: InkPainter(drawing['strokes'] as List),
          child: const SizedBox.expand(),
        ),
      );
    }

    // 3. Styled document miniature (text / checklist / table / file)
    final previewRows = <Widget>[];
    for (final b in n.blocks) {
      if (previewRows.length >= 5) break;
      final type = b['type'] as String?;
      if (type == 'check') {
        final done = b['done'] == true;
        final txt = (b['text'] as String? ?? '').trim();
        if (txt.isEmpty) continue;
        previewRows.add(
          Row(
            children: [
              Icon(
                done ? Icons.check_circle : Icons.radio_button_unchecked,
                size: 12,
                color: done ? cs.primary : cs.onSurfaceVariant,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  txt,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    decoration: done ? TextDecoration.lineThrough : null,
                    color: done ? cs.onSurfaceVariant : cs.onSurface,
                  ),
                ),
              ),
            ],
          ),
        );
      } else if (type == 'table') {
        final rows = (b['cells'] as List?)?.length ?? 0;
        final cols = rows > 0 ? ((b['cells'][0] as List?)?.length ?? 0) : 0;
        previewRows.add(
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Row(
              children: [
                Icon(Icons.table_chart_outlined, size: 12, color: cs.primary),
                const SizedBox(width: 4),
                Text(
                  lib.t('Table $rows×$cols', 'Таблица $rows×$cols'),
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
        );
      } else if (type == 'file') {
        previewRows.add(
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Row(
              children: [
                Icon(Icons.attach_file, size: 12, color: cs.primary),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    (b['name'] as String?) ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
        );
      } else if (type == 'text') {
        final txt = (b['text'] as String? ?? '').trim();
        if (txt.isEmpty) continue;
        previewRows.add(
          Text(
            txt,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.35,
              color: cs.onSurface.withValues(alpha: .82),
            ),
          ),
        );
      }
    }

    if (previewRows.isEmpty) {
      return Center(
        child: Text(
          lib.t('Empty note', 'Пустая заметка'),
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(11, 10, 11, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (int i = 0; i < previewRows.length; i++) ...[
            if (i > 0) const SizedBox(height: 3),
            previewRows[i],
          ],
        ],
      ),
    );
  }
}
