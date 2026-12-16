import 'package:flutter/material.dart';

import '../editor/link_utils.dart';
import '../library.dart';
import '../data/smart_folder_rules.dart';
import '../models.dart';
import 'icons.dart';
import 'theme.dart';

/// The native launcher artwork is reused verbatim, not redrawn by the UI.
class FocusBrand extends StatelessWidget {
  final bool phone;
  const FocusBrand({super.key, this.phone = false});

  @override
  Widget build(BuildContext context) {
    final size = phone ? 30.0 : 25.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Image.asset(
          'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png',
          width: size,
          height: size,
          filterQuality: FilterQuality.medium,
          excludeFromSemantics: true,
        ),
        const SizedBox(width: 9),
        Flexible(
          child: Text(
            'MANGOnotes',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: phone ? 20 : 16,
              letterSpacing: -.4,
            ),
          ),
        ),
      ],
    );
  }
}

class FocusRail extends StatelessWidget {
  final Library lib;
  final VoidCallback compose, folders, pinned, tags, settings, collapse;
  final bool showPinned, collapsed;
  const FocusRail({
    super.key,
    required this.lib,
    required this.compose,
    required this.folders,
    required this.pinned,
    required this.tags,
    required this.settings,
    required this.collapse,
    required this.showPinned,
    required this.collapsed,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget button(
      String id,
      String label,
      Widget icon,
      VoidCallback action, {
      bool selected = false,
      bool primary = false,
    }) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: IconButton(
        key: ValueKey('focus-rail-$id'),
        tooltip: label,
        onPressed: action,
        style: IconButton.styleFrom(
          fixedSize: const Size.square(42),
          foregroundColor: primary ? cs.onPrimary : cs.onSurface,
          backgroundColor: primary
              ? cs.primary
              : selected
              ? cs.surfaceContainerHighest
              : null,
          shape: RoundedRectangleBorder(borderRadius: AppRadii.brSm),
        ),
        icon: icon,
        iconSize: 21,
      ),
    );
    return Container(
      width: 60,
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        border: Border(
          right: BorderSide(color: cs.outlineVariant.withValues(alpha: .6)),
        ),
      ),
      child: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                children: [
                  button(
                    'compose',
                    lib.t('New note', 'Новая заметка'),
                    const FolioIcon(FolioGlyph.compose, size: 23),
                    compose,
                    primary: true,
                  ),
                  const SizedBox(height: 12),
                  button(
                    'folders',
                    lib.t('Folders', 'Папки'),
                    const Icon(Icons.folder_outlined),
                    folders,
                    selected: !showPinned && lib.showFolders && !collapsed,
                  ),
                  button(
                    'pinned',
                    lib.t('Pinned', 'Закреплённые'),
                    const Icon(Icons.bookmark_border_rounded),
                    pinned,
                    selected: showPinned,
                  ),
                  button(
                    'tags',
                    lib.t('Tags', 'Теги'),
                    const Icon(Icons.sell_outlined),
                    tags,
                  ),
                  button(
                    'settings',
                    lib.t('Settings', 'Настройки'),
                    const Icon(Icons.settings_outlined),
                    settings,
                  ),
                ],
              ),
            ),
          ),
          button(
            'collapse',
            collapsed
                ? lib.t('Show library', 'Показать библиотеку')
                : lib.t('Hide library', 'Скрыть библиотеку'),
            Icon(
              collapsed
                  ? Icons.keyboard_double_arrow_right_rounded
                  : Icons.keyboard_double_arrow_left_rounded,
            ),
            collapse,
          ),
          const SizedBox(height: 5),
        ],
      ),
    );
  }
}

/// Folder & note lists have independent scroll positions. This split adjusts
/// only the current workspace, leaving stored desktop widths unchanged.
class FocusShelf extends StatefulWidget {
  final Widget folders, notes;
  final Widget? footer;
  final bool showFolders, browsingFolders;
  const FocusShelf({
    super.key,
    required this.folders,
    required this.notes,
    required this.showFolders,
    required this.browsingFolders,
    this.footer,
  });
  @override
  State<FocusShelf> createState() => _FocusShelfState();
}

class _FocusShelfState extends State<FocusShelf> {
  double _ratio = .42;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) {
        final height = box.maxHeight;
        final footerLimit = widget.footer == null
            ? 0.0
            : (height * .32).clamp(0.0, 176.0);
        final bodyHeight = height - footerLimit;
        final split = widget.showFolders && bodyHeight >= 320;
        final folderHeight = split
            ? (bodyHeight * _ratio).clamp(115.0, bodyHeight - 185)
            : 0.0;
        return Column(
          children: [
            if (split) ...[
              SizedBox(height: folderHeight, child: widget.folders),
              MouseRegion(
                cursor: SystemMouseCursors.resizeRow,
                child: GestureDetector(
                  key: const ValueKey('focus-shelf-divider'),
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: () => setState(() => _ratio = .42),
                  onVerticalDragUpdate: (d) => setState(() {
                    _ratio = ((folderHeight + d.delta.dy) / bodyHeight).clamp(
                      .15,
                      .78,
                    );
                  }),
                  child: Divider(
                    height: 9,
                    thickness: 1,
                    indent: 14,
                    endIndent: 14,
                    color: cs.outlineVariant.withValues(alpha: .7),
                  ),
                ),
              ),
            ],
            Expanded(
              child: !split && widget.showFolders && widget.browsingFolders
                  ? widget.folders
                  : widget.notes,
            ),
            if (widget.footer case final footer?)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: footerLimit),
                child: footer,
              ),
          ],
        );
      },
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
  final VoidCallback close;
  final ValueChanged<String> jump, addTag, removeTag;
  const FocusInspector({
    super.key,
    required this.lib,
    required this.note,
    required this.close,
    required this.jump,
    required this.addTag,
    required this.removeTag,
  });

  @override
  State<FocusInspector> createState() => _FocusInspectorState();
}

class _FocusInspectorState extends State<FocusInspector> {
  String? _active;
  bool _adding = false;
  final _tag = TextEditingController();

  @override
  void didUpdateWidget(covariant FocusInspector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.note != oldWidget.note) {
      _active = null;
      _adding = false;
      _tag.clear();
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
    final active = sections.any((s) => s.blockId == _active)
        ? _active
        : sections.firstOrNull?.blockId;
    final tags = hidden
        ? <String>{}
        : n.tags
              .split(RegExp(r'[\s,;]+'))
              .map(TagUtils.normalize)
              .where((t) => t.isNotEmpty)
              .toSet();
    final inlineTags = hidden ? <String>{} : n.tagSet.difference(tags);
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
      return Container(
        key: ValueKey('inspector-tag-$tag'),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          borderRadius: AppRadii.brPill,
        ),
        constraints: const BoxConstraints(minHeight: 28),
        padding: EdgeInsets.fromLTRB(10, 4, removable ? 4 : 10, 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                removable ? tag.replaceFirst('#', '') : tag,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: cs.onSurface),
              ),
            ),
            if (removable)
              IconButton(
                key: ValueKey('inspector-remove-$tag'),
                style: IconButton.styleFrom(
                  minimumSize: const Size.square(24),
                  padding: EdgeInsets.zero,
                ),
                icon: const Icon(Icons.close, size: 14),
                tooltip: lib.t('Remove tag', 'Убрать тег'),
                onPressed: () => widget.removeTag(tag),
              ),
          ],
        ),
      );
    }

    return Material(
      color: cs.surfaceContainerLow,
      child: ListView(
        primary: false,
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
        children: [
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
            const SizedBox(height: 22),
            heading(Icons.toc_rounded, lib.t('Outline', 'Структура')),
            const SizedBox(height: 12),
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
                      onTap: () {
                        setState(() => _active = section.blockId);
                        widget.jump(section.blockId);
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 9,
                        ),
                        child: Row(
                          children: [
                            Container(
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
            Divider(
              height: 44,
              color: cs.outlineVariant.withValues(alpha: .65),
            ),
            heading(Icons.sell_outlined, lib.t('Tags', 'Теги')),
            const SizedBox(height: 12),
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
              const SizedBox(height: 8),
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
              for (final match in matches)
                TextButton(
                  onPressed: () => _save(match),
                  child: Text(match, overflow: TextOverflow.ellipsis),
                ),
            ],
          ],
        ],
      ),
    );
  }
}
