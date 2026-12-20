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
  final bool autoTitle;

  const LinkDialogResult({
    this.removed = false,
    this.isInternal = false,
    this.displayMode = LinkDisplayMode.compact,
    this.displayText = '',
    this.url,
    this.noteId,
    this.newNoteTitle,
    this.sectionBlockId,
    this.autoTitle = true,
  });
}

/// Dialog for creating, editing, or removing external URLs / app URIs and
/// internal note / section links (`Ctrl+K`), explicitly asking the user to
/// choose how the link should be displayed (Inline text, Compact pill, or Card).
Future<LinkDialogResult?> showLinkDialog({
  required BuildContext context,
  required Library lib,
  required String currentNoteId,
  String initialText = '',
  String initialNoteSearch = '',
  String? initialUrl,
  String? initialNoteId,
  String? initialSectionId,
  bool initialAutoTitle = true,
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
    initialAutoTitle: initialAutoTitle,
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
  final bool initialAutoTitle;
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
    this.initialAutoTitle = true,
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
  late bool _autoTitle;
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
    _autoTitle = widget.initialAutoTitle;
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

  List<Note> _candidateNotes() {
    final q = _noteSearch.text.trim().toLowerCase();
    return lib.notes
        .where(
          (n) =>
              !n.purged &&
              n.deleted == null &&
              !n.locked &&
              (q.isEmpty ||
                  n.effectiveTitle.toLowerCase().contains(q) ||
                  n.plain.toLowerCase().contains(q)),
        )
        .toList();
  }

  Note? _selectedNote() => _selectedNoteId == null
      ? null
      : lib.notes.where((n) => n.id == _selectedNoteId).firstOrNull;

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
    if (_internal) return _selectedNote() != null || _newNoteTitle != null;
    return _url.text.trim().isNotEmpty;
  }

  void _submit() {
    if (!_canSubmit) return;
    if (_internal) {
      final target = _selectedNote();
      final newTitle = target == null ? _newNoteTitle : null;
      final autoLabel = target == null
          ? newTitle!
          : LinkUtils.resolveTargetLabel(
                  lib.notes,
                  target.id,
                  sectionBlockId: _selectedSectionId,
                ) ??
                target.effectiveTitle;
      final label = _autoTitle || _text.text.trim().isEmpty
          ? autoLabel
          : _text.text;
      Navigator.pop(
        context,
        LinkDialogResult(
          isInternal: true,
          displayMode: _displayMode,
          displayText: label,
          noteId: target?.id,
          newNoteTitle: newTitle,
          sectionBlockId: target == null ? null : _selectedSectionId,
          autoTitle: _autoTitle,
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
    final candidates = _candidateNotes();
    final selNote = _selectedNote();
    final newTitle = _internal ? _newNoteTitle : null;
    final sections = selNote != null
        ? LinkUtils.sectionsOf(selNote)
        : const <({String blockId, String title, int level})>[];

    return AlertDialog(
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
              const SizedBox(height: 14),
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
                const SizedBox(height: 10),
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
                const SizedBox(height: 8),
                Container(
                  height: 140,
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
                              subtitle: n.id == widget.currentNoteId
                                  ? Text(
                                      lib.t('Current note', 'Текущая заметка'),
                                      style: const TextStyle(fontSize: 11),
                                    )
                                  : null,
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
                  const SizedBox(height: 10),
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
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: _autoTitle,
                  onChanged: (v) => setState(() => _autoTitle = v),
                  title: Text(
                    lib.t(
                      'Use target note title (auto-update on rename)',
                      'Использовать название заметки (автообновление)',
                    ),
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                if (!_autoTitle)
                  TextField(
                    key: const ValueKey('link-custom-text-input'),
                    controller: _text,
                    decoration: InputDecoration(
                      labelText: lib.t(
                        'Custom link text',
                        'Собственный текст ссылки',
                      ),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _submit(),
                  ),
              ],
              const SizedBox(height: 14),
              Text(
                lib.t('Display style', 'Режим отображения'),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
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
