import '../data/search_query.dart';
import 'package:flutter/material.dart';

import '../editor/link_utils.dart';
import '../library.dart';
import '../data/smart_folder_rules.dart';
import '../models.dart';
import 'icons.dart';
import 'mango_outline.dart';
import 'tag_color_picker.dart';
import 'tag_pill.dart';
import 'theme.dart';

/// The same outline as the launcher, using the active in-app theme stroke.
class FocusBrand extends StatelessWidget {
  final bool phone;
  const FocusBrand({super.key, this.phone = false});

  @override
  Widget build(BuildContext context) {
    final size = phone ? 30.0 : 25.0;
    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      child: Semantics(
        label: 'MANGOnotes',
        image: true,
        child: CustomPaint(
          key: const ValueKey('mango-outline-logo'),
          size: Size.square(size),
          painter: MangoOutlinePainter(MangoOutlinePainter.resolveStroke(
            Theme.of(context), phone
                ? Theme.of(context).colorScheme.surface
                : Theme.of(context).colorScheme.surfaceContainerLow,
          )),
        ),
      ),
    );
  }
}

class FocusMobileNav extends StatelessWidget {
  final Library lib;
  final VoidCallback onNotes, onSearch, settings, folders;
  const FocusMobileNav({
    super.key,
    required this.lib,
    required this.onNotes,
    required this.onSearch,
    required this.settings,
    required this.folders,
  });
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return NavigationBar(
      height: 68,
      elevation: 0,
      selectedIndex: 0,
      backgroundColor: cs.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      indicatorColor: cs.primary.withValues(alpha: .23),
      onDestinationSelected: (index) =>
          [folders, onNotes, onSearch, settings][index](),
      destinations: [
        NavigationDestination(
          icon: const Icon(Icons.folder_outlined),
          label: lib.t('Folders', 'Папки'),
        ),
        NavigationDestination(
          icon: const Icon(Icons.article_outlined),
          label: lib.t('Notes', 'Заметки'),
        ),
        NavigationDestination(
          icon: const Icon(AppIcons.search),
          label: lib.t('Search', 'Поиск'),
        ),
        NavigationDestination(
          icon: const Icon(Icons.settings_outlined),
          label: lib.t('Settings', 'Настройки'),
        ),
      ],
    );
  }
}

/// A live outline reads the selected note only. Protected, trashed and purged
/// notes never supply metadata to this panel or to the mobile bottom sheet.
class FocusInspector extends StatefulWidget {
  final Library lib;
  final Note note;
  final VoidCallback? close;
  final ValueChanged<String> jump, addTag, removeTag;
  final ValueChanged<BacklinkLocation> openBacklink;
  final String? activeBlockId;
  final SearchQuery? globalSearch;
  const FocusInspector({
    super.key,
    required this.lib,
    required this.note,
    this.close,
    required this.jump,
    required this.addTag,
    required this.removeTag,
    required this.openBacklink,
    this.activeBlockId,
    this.globalSearch,
  });

  @override
  State<FocusInspector> createState() => _FocusInspectorState();
}

class _FocusInspectorState extends State<FocusInspector> {
  bool _adding = false;
  final _expandedBacklinks = <String>{};
  final _tag = TextEditingController();

  @override
  void didUpdateWidget(covariant FocusInspector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.note != oldWidget.note) {
      _adding = false;
      _tag.clear();
      _expandedBacklinks.clear();
    }
  }

  @override
  void dispose() {
    _tag.dispose();
    super.dispose();
  }

  void _save(String value) {
    if (value.trim().isNotEmpty) widget.addTag(value);
    _tag.clear();
    if (mounted) setState(() => _adding = false);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final lib = widget.lib;
    final n = widget.note;
    final hidden = n.locked || n.purged || n.deleted != null;
    final sections = hidden
        ? const <({String blockId, String title, int level})>[]
        : LinkUtils.sectionsOf(n);
    final active = widget.activeBlockId;
    final tags = hidden
        ? <String>{}
        : n.tags
              .split(RegExp(r'[\s,;]+'))
              .map(TagUtils.normalize)
              .where((t) => t.isNotEmpty)
              .toSet();
    final inlineTags = hidden ? <String>{} : n.tagSet.difference(tags);
    final backlinks = hidden
        ? const <({Note source, List<BacklinkOccurrence> occurrences})>[]
        : lib.backlinkGroupsTo(n);
    final matches = _adding && !hidden
        ? TagUtils.suggestions(
            lib.tags(),
            _tag.text,
            exclude: n.tagSet,
            limit: 6,
          )
        : const <String>[];
    Widget heading(IconData icon, String name) => Row(
      children: [
        Icon(icon, size: 19),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            name,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
    Widget pill(String tag, {required bool removable}) {
      return TagPill(
        key: ValueKey('inspector-tag-$tag'),
        tag: tag,
        searchQuery: hidden ? null : widget.globalSearch,
        removeKey: ValueKey('inspector-remove-$tag'),
        removeTooltip: lib.t('Remove tag', 'Убрать тег'),
        onRemove: removable ? () => widget.removeTag(tag) : null,
        onSecondaryTapDown: (_) => showTagColorPicker(context, lib, tag),
        onLongPressStart: (_) => showTagColorPicker(context, lib, tag),
      );
    }

    return Material(
      color: cs.surfaceContainerLow,
      child: ListView(
        primary: false,
        padding: EdgeInsets.fromLTRB(
          14,
          widget.close == null ? 24 : 6,
          14,
          PanelSpacing.bottom,
        ),
        children: [
          if (widget.close != null)
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                key: const ValueKey('close-inspector'),
                tooltip: lib.t('Close', 'Закрыть'),
                onPressed: widget.close,
                icon: const Icon(Icons.close, size: 19),
              ),
            ),
          if (!hidden) ...[
            if (widget.close != null)
              const SizedBox(height: PanelSpacing.section),
            heading(Icons.toc_rounded, lib.t('Outline', 'Структура')),
            const SizedBox(height: PanelSpacing.field),
            if (sections.isEmpty)
              Text(
                lib.t(
                  'Headings will appear here.',
                  'Здесь появятся заголовки.',
                ),
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
              )
            else
              for (final section in sections)
                Padding(
                  padding: EdgeInsets.only(
                    bottom: 3,
                    left: section.level > 1 ? 12 : 0,
                  ),
                  child: Material(
                    borderRadius: AppRadii.brXs,
                    color: active == section.blockId
                        ? cs.primary.withValues(alpha: .16)
                        : Colors.transparent,
                    child: InkWell(
                      key: ValueKey('inspector-heading-${section.blockId}'),
                      borderRadius: AppRadii.brXs,
                      onTap: () => widget.jump(section.blockId),
                      child: Container(
                        constraints: BoxConstraints(
                          minHeight: PanelSpacing.target(context),
                        ),
                        alignment: AlignmentDirectional.centerStart,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: PanelSpacing.item,
                        ),
                        child: Row(
                          children: [
                            Container(
                              key: active == section.blockId
                                  ? const ValueKey('inspector-active-section')
                                  : null,
                              width: 3,
                              height: 18,
                              decoration: BoxDecoration(
                                borderRadius: AppRadii.brPill,
                                color: active == section.blockId
                                    ? cs.primary
                                    : Colors.transparent,
                              ),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                section.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            const SizedBox(height: PanelSpacing.bottom),
            heading(Icons.sell_outlined, lib.t('Tags', 'Теги')),
            const SizedBox(height: PanelSpacing.field),
            Wrap(
              spacing: 6,
              runSpacing: 7,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final tag in tags) pill(tag, removable: true),
                for (final tag in inlineTags) pill(tag, removable: false),
                IconButton(
                  key: const ValueKey('inspector-add-tag'),
                  tooltip: lib.t('Add tag', 'Добавить тег'),
                  onPressed: () => setState(() => _adding = !_adding),
                  icon: Icon(_adding ? Icons.close : Icons.add, size: 20),
                ),
              ],
            ),
            if (_adding) ...[
              const SizedBox(height: PanelSpacing.item),
              TextField(
                key: const ValueKey('inspector-tag-input'),
                controller: _tag,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                onSubmitted: _save,
                decoration: InputDecoration(
                  hintText: lib.t('New tag', 'Новый тег'),
                  contentPadding: const EdgeInsets.only(
                    left: 12,
                    top: 10,
                    bottom: 10,
                  ),
                  suffixIcon: IconButton(
                    onPressed: () => _save(_tag.text),
                    icon: const Icon(Icons.check, size: 18),
                  ),
                ),
              ),
              if (matches.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final match in matches)
                        TagPill(tag: match, onTap: () => _save(match)),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: PanelSpacing.bottom),
            heading(Icons.link, lib.t('Backlinks', 'Обратные ссылки')),
            const SizedBox(height: PanelSpacing.item),
            if (backlinks.isEmpty)
              Text(
                lib.t(
                  'No notes link here yet.',
                  'На эту заметку пока нет ссылок.',
                ),
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
              )
            else
              for (final group in backlinks) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 10, bottom: 3),
                  child: Text(
                    '${group.source.effectiveTitle.isEmpty ? lib.t('Untitled note', 'Заметка без названия') : group.source.effectiveTitle}${group.occurrences.length > 1 ? ' · ${group.occurrences.length}' : ''}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ),
                for (final (index, occurrence) in group.occurrences.indexed)
                  if (index < 3 || _expandedBacklinks.contains(group.source.id))
                    InkWell(
                      key: ValueKey(
                        index == 0
                            ? 'inspector-backlink-${group.source.id}'
                            : 'inspector-backlink-${group.source.id}-$index',
                      ),
                      borderRadius: AppRadii.brXs,
                      onTap: () => widget.openBacklink(occurrence.location),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: PanelSpacing.target(context),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: PanelSpacing.item,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                occurrence.isCard
                                    ? Icons.link
                                    : Icons.subdirectory_arrow_right,
                                size: 15,
                                color: cs.onSurfaceVariant,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: LayoutBuilder(
                                  builder: (context, constraints) {
                                    final maxPrefix =
                                        (constraints.maxWidth /
                                                (MediaQuery.textScalerOf(
                                                      context,
                                                    ).scale(12) *
                                                    .65))
                                            .floor()
                                            .clamp(4, 25);
                                    final prefix = occurrence.before.runes
                                        .toList();
                                    final before = prefix.length > maxPrefix
                                        ? '…${String.fromCharCodes(prefix.skip(prefix.length - maxPrefix))}'
                                        : occurrence.before;
                                    return Text.rich(
                                      TextSpan(
                                        children: [
                                          TextSpan(text: before),
                                          TextSpan(
                                            text:
                                                occurrence.isCard &&
                                                    occurrence.match.isEmpty
                                                ? lib.t(
                                                    'Link to note',
                                                    'Ссылка на заметку',
                                                  )
                                                : occurrence.match,
                                            style: TextStyle(
                                              color: cs.primary,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          TextSpan(text: occurrence.after),
                                        ],
                                      ),
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: cs.onSurfaceVariant,
                                        height: 1.3,
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                if (group.occurrences.length > 3)
                  TextButton(
                    key: ValueKey('inspector-backlink-more-${group.source.id}'),
                    onPressed: () => setState(() {
                      if (!_expandedBacklinks.remove(group.source.id)) {
                        _expandedBacklinks.add(group.source.id);
                      }
                    }),
                    style: TextButton.styleFrom(
                      alignment: Alignment.centerLeft,
                    ),
                    child: Text(
                      _expandedBacklinks.contains(group.source.id)
                          ? lib.t('Show fewer', 'Свернуть')
                          : lib.t(
                              'Show ${group.occurrences.length - 3} more',
                              'Ещё ${group.occurrences.length - 3}',
                            ),
                    ),
                  ),
              ],
          ],
        ],
      ),
    );
  }
}
