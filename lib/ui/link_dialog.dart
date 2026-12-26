import 'theme.dart';
import 'package:flutter/material.dart';
import '../editor/link_utils.dart';
import '../library.dart';
import '../models.dart';

/// How an inserted link should be rendered in the note.
enum LinkDisplayMode {
  /// Underlined text link inline inside the paragraph.
  inline,

  /// Sleek single-line pill/badge block.
  compact,

  /// Full rich preview card block with title, description and host.
  card,
}

/// Result returned from [showLinkDialog].
class LinkDialogResult {
  final bool removed;
  final bool isInternal;
  final LinkDisplayMode displayMode;
  final String displayText;
  final String? url;
  final String? noteId;
  final String? newNoteTitle;
  final String? sectionBlockId;

  const LinkDialogResult({
    this.removed = false,
    this.isInternal = false,
    this.displayMode = LinkDisplayMode.compact,
    this.displayText = '',
    this.url,
    this.noteId,
    this.newNoteTitle,
    this.sectionBlockId,
  });
}

/// Dialog for creating, editing, or removing external URLs / app URIs and
/// internal note / section links (`Ctrl+K`). New links use the editor default;
/// existing links can switch between inline text, a compact pill, and a card.
Future<LinkDialogResult?> showLinkDialog({
  required BuildContext context,
  required Library lib,
  required String currentNoteId,
  String initialText = '',
  String initialNoteSearch = '',
  String? initialUrl,
  String? initialNoteId,
  String? initialSectionId,
  LinkDisplayMode initialDisplayMode = LinkDisplayMode.compact,
  bool editing = false,
}) => showDialog<LinkDialogResult>(
  context: context,
  builder: (_) => _LinkDialog(
    lib: lib,
    currentNoteId: currentNoteId,
    initialText: initialText,
    initialNoteSearch: initialNoteSearch,
    initialUrl: initialUrl,
    initialNoteId: initialNoteId,
    initialSectionId: initialSectionId,
    initialDisplayMode: initialDisplayMode,
    editing: editing,
  ),
);

class _LinkDialog extends StatefulWidget {
  final Library lib;
  final String currentNoteId;
  final String initialText;
  final String initialNoteSearch;
  final String? initialUrl;
  final String? initialNoteId;
  final String? initialSectionId;
  final LinkDisplayMode initialDisplayMode;
  final bool editing;

  const _LinkDialog({
    required this.lib,
    required this.currentNoteId,
    required this.initialText,
    required this.initialNoteSearch,
    this.initialUrl,
    this.initialNoteId,
    this.initialSectionId,
    this.initialDisplayMode = LinkDisplayMode.compact,
    this.editing = false,
  });

  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  late bool _internal;
  late final TextEditingController _text;
  late final TextEditingController _url;
  late final TextEditingController _noteSearch;
  String? _selectedNoteId;
  String? _selectedSectionId;
  late LinkDisplayMode _displayMode;

  Library get lib => widget.lib;

  @override
  void initState() {
    super.initState();
    _internal = widget.initialNoteId != null;
    _text = TextEditingController(text: widget.initialText);
    _url = TextEditingController(text: widget.initialUrl ?? '');
    _noteSearch = TextEditingController(text: widget.initialNoteSearch.trim());
    _selectedNoteId = widget.initialNoteId;
    _selectedSectionId = widget.initialSectionId;
    _displayMode = widget.initialDisplayMode;
  }

  @override
  void dispose() {
    _text.dispose();
    _url.dispose();
    _noteSearch.dispose();
    super.dispose();
  }

  void _onNoteSearchChanged() => setState(() {
    _selectedNoteId = null;
    _selectedSectionId = null;
  });

  bool _isLinkable(Note note) =>
      !note.purged && note.deleted == null && !note.locked;

  String get _query => _noteSearch.text.trim().toLowerCase();

  List<Note> _candidateNotes() {
    final q = _query;
    final groups = List.generate(4, (_) => <Note>[]);
    for (final note in lib.notes.where(_isLinkable)) {
      final title = note.effectiveTitle.toLowerCase();
      if (q.isEmpty || title == q) {
        groups[0].add(note);
      } else if (title.startsWith(q)) {
        groups[1].add(note);
      } else if (title.contains(q)) {
        groups[2].add(note);
      } else if (note.plain.toLowerCase().contains(q)) {
        groups[3].add(note);
      }
    }
    return groups.expand((group) => group).toList();
  }

  Note? _selectedNote() => _selectedNoteId == null
      ? null
      : lib.notes
            .where((n) => n.id == _selectedNoteId && _isLinkable(n))
            .firstOrNull;

  Note? _soleExactMatch() {
    final q = _query;
    if (q.isEmpty) return null;
    Note? match;
    for (final note in lib.notes.where(_isLinkable)) {
      if (note.effectiveTitle.toLowerCase() != q) continue;
      if (match != null) return null;
      match = note;
    }
    return match;
  }

  Note? _submissionTarget() => _selectedNote() ?? _soleExactMatch();

  String _folderPath(Note note) {
    final parts = <String>[];
    final seen = <String>{};
    String? id = note.folder;
    while (id != null && seen.add(id)) {
      final folder = lib.folders
          .where((folder) => folder.id == id && !folder.removed)
          .firstOrNull;
      if (folder == null) {
        parts.add(switch (id) {
          SystemFolders.notes => lib.t('Notes', 'Заметки'),
          SystemFolders.quickNotes => lib.t('Quick Notes', 'Быстрые заметки'),
          SystemFolders.imported => lib.t('Imported', 'Импортированные'),
          SystemFolders.callRecordings => lib.t(
            'Call Recordings',
            'Записи разговоров',
          ),
          _ => lib.t('Unknown folder', 'Неизвестная папка'),
        });
        break;
      }
      parts.add(folder.name);
      id = folder.parent;
    }
    return parts.reversed.join(' / ');
  }

  String? get _newNoteTitle {
    final title = _noteSearch.text.trim();
    if (title.isEmpty || _selectedNote() != null) return null;
    final source = lib.notes
        .where((n) => n.id == widget.currentNoteId)
        .firstOrNull;
    if (source?.locked == true) return null;
    return lib.findLinkableNoteByTitle(title) == null ? title : null;
  }

  bool get _canSubmit {
    if (_internal) return _submissionTarget() != null || _newNoteTitle != null;
    return _url.text.trim().isNotEmpty;
  }

  void _submit() {
    if (!_canSubmit) return;
    if (_internal) {
      final target = _submissionTarget();
      final newTitle = target == null ? _newNoteTitle : null;
      final label = target == null
          ? newTitle!
          : LinkUtils.resolveTargetLabel(
                  lib.notes,
                  target.id,
                  sectionBlockId: _selectedSectionId,
                ) ??
                target.effectiveTitle;
      Navigator.pop(
        context,
        LinkDialogResult(
          isInternal: true,
          displayMode: _displayMode,
          displayText: label,
          noteId: target?.id,
          newNoteTitle: newTitle,
          sectionBlockId: target == null ? null : _selectedSectionId,
        ),
      );
    } else {
      final normalized = LinkUtils.normalizeExternalUrl(_url.text);
      final label = _text.text.trim().isEmpty ? normalized : _text.text.trim();
      Navigator.pop(
        context,
        LinkDialogResult(
          isInternal: false,
          displayMode: _displayMode,
          displayText: label,
          url: normalized,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final candidates = _internal ? _candidateNotes() : const <Note>[];
    final selNote = _selectedNote();
    final newTitle = _internal ? _newNoteTitle : null;
    final sections = selNote != null
        ? LinkUtils.sectionsOf(selNote)
        : const <({String blockId, String title, int level})>[];

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      key: const ValueKey('link-dialog'),
      title: Text(
        widget.editing
            ? lib.t('Edit Link', 'Редактировать ссылку')
            : lib.t('Add Link', 'Добавить ссылку'),
      ),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SegmentedButton<bool>(
                segments: [
                  ButtonSegment(
                    value: false,
                    icon: const Icon(Icons.link, size: 17),
                    label: Text(lib.t('Web / App URL', 'Веб / URI')),
                  ),
                  ButtonSegment(
                    value: true,
                    icon: const Icon(Icons.description_outlined, size: 17),
                    label: Text(lib.t('Note / Section', 'Заметка / Раздел')),
                  ),
                ],
                selected: {_internal},
                onSelectionChanged: (s) => setState(() => _internal = s.first),
              ),
              const SizedBox(height: PanelSpacing.section),
              if (!_internal) ...[
                TextField(
                  key: const ValueKey('link-url-input'),
                  controller: _url,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: lib.t(
                      'URL or app URI (https://, mailto:, vscode://…)',
                      'Адрес URL или URI приложения (https://, mailto:, vscode://…)',
                    ),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: PanelSpacing.field),
                TextField(
                  key: const ValueKey('link-text-input'),
                  controller: _text,
                  decoration: InputDecoration(
                    labelText: lib.t(
                      'Link text (optional)',
                      'Текст ссылки (необязательно)',
                    ),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onSubmitted: (_) => _submit(),
                ),
              ] else ...[
                TextField(
                  key: const ValueKey('link-note-search'),
                  controller: _noteSearch,
                  autofocus: true,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search, size: 18),
                    hintText: lib.t('Find a note…', 'Найти заметку…'),
                    suffixIcon: _noteSearch.text.isEmpty
                        ? null
                        : IconButton(
                            key: const ValueKey('link-note-search-clear'),
                            tooltip: lib.t('Clear search', 'Очистить поиск'),
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              _noteSearch.clear();
                              _onNoteSearchChanged();
                            },
                          ),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) => _onNoteSearchChanged(),
                  onSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: PanelSpacing.item),
                Container(
                  height: 174,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: .65),
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: candidates.isEmpty
                      ? Center(
                          child: Text(
                            lib.t(
                              'No matching notes',
                              'Подходящих заметок нет',
                            ),
                            style: TextStyle(color: cs.onSurfaceVariant),
                          ),
                        )
                      : ListView.builder(
                          itemCount: candidates.length,
                          itemBuilder: (_, i) {
                            final n = candidates[i];
                            final isSel = n.id == _selectedNoteId;
                            final title = n.effectiveTitle.isEmpty
                                ? lib.t('New Note', 'Новая заметка')
                                : n.effectiveTitle;
                            return ListTile(
                              key: ValueKey('link-target-${n.id}'),
                              dense: true,
                              selected: isSel,
                              selectedTileColor: cs.primary.withValues(
                                alpha: .14,
                              ),
                              leading: Icon(
                                Icons.description_outlined,
                                size: 18,
                                color: isSel ? cs.primary : cs.onSurfaceVariant,
                              ),
                              title: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                n.id == widget.currentNoteId
                                    ? '${lib.t('Current note', 'Текущая заметка')} · ${_folderPath(n)}'
                                    : _folderPath(n),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11),
                              ),
                              onTap: () => setState(() {
                                _selectedNoteId = n.id;
                                _selectedSectionId = null;
                              }),
                            );
                          },
                        ),
                ),
                if (newTitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      lib.t(
                        'New note: “$newTitle”',
                        'Новая заметка: «$newTitle»',
                      ),
                      key: const ValueKey('link-new-note-title'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (sections.isNotEmpty) ...[
                  const SizedBox(height: PanelSpacing.field),
                  DropdownButtonFormField<String?>(
                    key: const ValueKey('link-section-dropdown'),
                    initialValue:
                        sections.any((s) => s.blockId == _selectedSectionId)
                        ? _selectedSectionId
                        : null,
                    decoration: InputDecoration(
                      labelText: lib.t('Target section', 'Целевой раздел'),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: [
                      DropdownMenuItem<String?>(
                        value: null,
                        child: Text(lib.t('Whole note', 'Вся заметка')),
                      ),
                      for (final s in sections)
                        DropdownMenuItem<String?>(
                          value: s.blockId,
                          child: Text(
                            '${s.level == 2 ? '  ↳ ' : ''}${s.title}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() => _selectedSectionId = v),
                  ),
                ],
              ],
              if (widget.editing) ...[
                const SizedBox(height: PanelSpacing.section),
                Text(
                  lib.t('Display style', 'Режим отображения'),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: PanelSpacing.tight),
                SegmentedButton<LinkDisplayMode>(
                  key: const ValueKey('link-display-mode'),
                  segments: [
                    ButtonSegment(
                      value: LinkDisplayMode.inline,
                      icon: const Icon(Icons.text_fields, size: 16),
                      label: Text(lib.t('Text link', 'Текст')),
                    ),
                    ButtonSegment(
                      value: LinkDisplayMode.compact,
                      icon: const Icon(Icons.label_outline, size: 16),
                      label: Text(lib.t('Compact', 'Компактно')),
                    ),
                    ButtonSegment(
                      value: LinkDisplayMode.card,
                      icon: const Icon(Icons.web_outlined, size: 16),
                      label: Text(lib.t('Card', 'Карточка')),
                    ),
                  ],
                  selected: {_displayMode},
                  onSelectionChanged: (s) =>
                      setState(() => _displayMode = s.first),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (widget.editing)
          TextButton(
            key: const ValueKey('link-remove-btn'),
            onPressed: () =>
                Navigator.pop(context, const LinkDialogResult(removed: true)),
            child: Text(
              lib.t('Remove link', 'Удалить ссылку'),
              style: TextStyle(color: cs.error),
            ),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(lib.t('Cancel', 'Отмена')),
        ),
        FilledButton(
          key: const ValueKey('link-save-btn'),
          onPressed: _canSubmit ? _submit : null,
          child: Text(
            newTitle == null
                ? lib.t('Save', 'Сохранить')
                : lib.t('Create and link', 'Создать и связать'),
          ),
        ),
      ],
    );
  }
}
