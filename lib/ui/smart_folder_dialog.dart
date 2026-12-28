import 'package:flutter/material.dart';
import '../data/smart_folder_rules.dart';
import '../library.dart';
import '../models.dart';
import 'icons.dart';
import 'motion.dart';
import 'theme.dart';

/// Result returned when saving a Smart Folder from [showSmartFolderDialog].
class SmartFolderResult {
  final String name;
  final SmartFolderRule rule;

  const SmartFolderResult({required this.name, required this.rule});
}

/// Interactive rule builder dialog for creating, editing, or converting
/// folders into Smart Folders with AND/OR logic, negation, date ranges,
/// relative periods, tags, folders, attachment types, checklists, and flags.
Future<SmartFolderResult?> showSmartFolderDialog({
  required BuildContext context,
  required Library lib,
  String initialName = '',
  SmartFolderRule? initialRule,
  bool editing = false,
  bool converting = false,
  String? convertingFolderId,
}) {
  if (AppMotion.useMobileMotion(context)) {
    return AppMotion.showStackedSheet<SmartFolderResult>(
      context: context,
      maxHeightFactor: 0.90,
      builder: (_) => _SmartFolderDialog(
        lib: lib,
        initialName: initialName,
        initialRule: initialRule,
        editing: editing,
        converting: converting,
        convertingFolderId: convertingFolderId,
        asSheet: true,
      ),
    );
  }
  return AppMotion.showDialogAnimated<SmartFolderResult>(
    context: context,
    builder: (_) => _SmartFolderDialog(
      lib: lib,
      initialName: initialName,
      initialRule: initialRule,
      editing: editing,
      converting: converting,
      convertingFolderId: convertingFolderId,
      asSheet: false,
    ),
  );
}

class _SmartFolderDialog extends StatefulWidget {
  final Library lib;
  final String initialName;
  final SmartFolderRule? initialRule;
  final bool editing;
  final bool converting;
  final String? convertingFolderId;
  final bool asSheet;

  const _SmartFolderDialog({
    required this.lib,
    required this.initialName,
    required this.initialRule,
    required this.editing,
    required this.converting,
    this.convertingFolderId,
    this.asSheet = false,
  });

  @override
  State<_SmartFolderDialog> createState() => _SmartFolderDialogState();
}

class _SmartFolderDialogState extends State<_SmartFolderDialog> {
  static const String _createTagSentinel = '__create_tag__';

  late final TextEditingController _name;
  late SmartMatchMode _match;
  late List<SmartCondition> _conditions;
  final Set<int> _creatingTagRows = {};
  int _tagSyncRev = 0;

  Library get lib => widget.lib;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.initialName);
    final seed = widget.initialRule;
    _match = seed?.match ?? SmartMatchMode.all;
    _conditions = seed != null && seed.conditions.isNotEmpty
        ? List<SmartCondition>.from(seed.conditions)
        : [
            SmartCondition(
              type: SmartConditionType.tag,
              value: lib.tags().isNotEmpty ? lib.tags().first : '*',
            ),
          ];
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  SmartFolderRule get _currentRule =>
      SmartFolderRule(match: _match, conditions: _conditions);

  int _previewMatchCount() {
    final rule = _currentRule;
    final descendants = lib.folderDescendantMap();
    final convFamily = widget.converting && widget.convertingFolderId != null
        ? (descendants[widget.convertingFolderId!] ??
              {widget.convertingFolderId!})
        : const <String>{};
    return lib.notes.where((n) {
      if (n.purged || n.deleted != null) return false;
      if (convFamily.contains(n.folder) && !n.locked) return true;
      return lib.matchesSmartRule(n, rule, folderDescendants: descendants);
    }).length;
  }

  String _typeLabel(SmartConditionType t) => switch (t) {
    SmartConditionType.tag => lib.t('Tags', 'Теги'),
    SmartConditionType.keyword => lib.t('Keywords (text)', 'Ключевые слова'),
    SmartConditionType.titleContains => lib.t(
      'Title contains',
      'Заголовок содержит',
    ),
    SmartConditionType.created => lib.t('Date created', 'Дата создания'),
    SmartConditionType.updated => lib.t('Date edited', 'Дата изменения'),
    SmartConditionType.folder => lib.t('Source folder', 'Исходная папка'),
    SmartConditionType.hasAttachments => lib.t(
      'Attachments',
      'Наличие вложений',
    ),
    SmartConditionType.attachmentType => lib.t(
      'Attachment type',
      'Тип вложений',
    ),
    SmartConditionType.hasLinks => lib.t('Links', 'Ссылки'),
    SmartConditionType.hasTable => lib.t('Tables', 'Таблицы'),
    SmartConditionType.hasDrawing => lib.t('Drawings', 'Рисунки'),
    SmartConditionType.hasChecklist => lib.t(
      'Checklists',
      'Наличие чек-листов',
    ),
    SmartConditionType.checklistCompleted => lib.t(
      'Completed tasks',
      'Выполненные задачи',
    ),
    SmartConditionType.checklistIncomplete => lib.t(
      'Incomplete tasks',
      'Невыполненные задачи',
    ),
    SmartConditionType.quickNote => lib.t('Quick Notes', 'Быстрые заметки'),
    SmartConditionType.pinned => lib.t('Pinned', 'Закреплённые заметки'),
    SmartConditionType.locked => lib.t('Protected', 'Защищённые заметки'),
  };

  SmartCondition _defaultForType(SmartConditionType t) => switch (t) {
    SmartConditionType.tag => SmartCondition(
      type: t,
      value: lib.tags().isNotEmpty ? lib.tags().first : '*',
    ),
    SmartConditionType.keyword ||
    SmartConditionType.titleContains => SmartCondition(type: t, value: ''),
    SmartConditionType.created || SmartConditionType.updated => SmartCondition(
      type: t,
      date: const SmartDateFilter(mode: 'last7days'),
    ),
    SmartConditionType.folder => SmartCondition(
      type: t,
      value: SystemFolders.notes,
    ),
    SmartConditionType.attachmentType => SmartCondition(
      type: t,
      value: 'image',
    ),
    _ => SmartCondition(type: t),
  };

  String _datePresetLabel(String mode) => switch (mode) {
    'today' => lib.t('Today', 'Сегодня'),
    'yesterday' => lib.t('Yesterday', 'Вчера'),
    'last7days' => lib.t('Last 7 days', 'Последние 7 дней'),
    'last30days' => lib.t('Last 30 days', 'Последние 30 дней'),
    'thisMonth' => lib.t('This month', 'Этот месяц'),
    'thisYear' => lib.t('This year', 'Этот год'),
    'lastNDays' => lib.t('Last N days', 'Последние N дней'),
    'range' => lib.t('Custom range', 'Диапазон дат'),
    _ => mode,
  };

  String _attachmentLabel(String cat) => switch (cat) {
    'image' => lib.t('Images & photos', 'Изображения и фото'),
    'video' => lib.t('Video', 'Видео'),
    'audio' => lib.t('Audio', 'Аудио'),
    'pdf' => lib.t('PDF', 'PDF'),
    'document' => lib.t('Documents', 'Документы'),
    'scan' => lib.t('Scans', 'Сканы'),
    'drawing' => lib.t('Drawings', 'Рисунки'),
    'link' => lib.t('Links', 'Ссылки'),
    _ => lib.t('Other files', 'Другие файлы'),
  };

  String _fmtDate(int? ms) {
    if (ms == null) return lib.t('Any', 'Любая');
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  List<({String id, String name})> _folderChoices() {
    final result = <({String id, String name})>[
      (
        id: SystemFolders.all,
        name: lib.t('All Notes (any folder)', 'Все заметки (любая папка)'),
      ),
      (id: SystemFolders.notes, name: lib.t('Unfiled Notes', 'Без папки')),
      (
        id: SystemFolders.quickNotes,
        name: lib.t('Quick Notes', 'Быстрые заметки'),
      ),
      (
        id: SystemFolders.imported,
        name: lib.t('Imported Notes', 'Импортированные заметки'),
      ),
    ];
    for (final f in lib.folders) {
      if (!f.removed && f.rule == null && f.id != SystemFolders.notes) {
        result.add((id: f.id, name: f.name));
      }
    }
    return result;
  }

  Widget _valueEditor(int index, SmartCondition c) {
    switch (c.type) {
      case SmartConditionType.tag:
        final cs = Theme.of(context).colorScheme;
        final existingTags = lib.tags();
        final current = (c.value ?? '*').trim();
        final isNewTagMode =
            _creatingTagRows.contains(index) ||
            (current != '*' &&
                current.isNotEmpty &&
                !existingTags.contains(current)) ||
            current.isEmpty;
        final dropdownValue = isNewTagMode
            ? _createTagSentinel
            : (current == '*' || existingTags.contains(current)
                  ? current
                  : '*');
        return Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownButton<String>(
              value: dropdownValue,
              isDense: true,
              items: [
                DropdownMenuItem(
                  value: '*',
                  child: Text(lib.t('Any tag', 'Любой тег')),
                ),
                for (final t in existingTags)
                  DropdownMenuItem(
                    value: t,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 210),
                      child: Text(t, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                DropdownMenuItem(
                  value: _createTagSentinel,
                  child: Text(
                    lib.t('+ Create tag…', '+ Создать тег…'),
                    style: TextStyle(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              onChanged: (v) {
                if (v == null) return;
                setState(() {
                  if (v == _createTagSentinel) {
                    _creatingTagRows.add(index);
                    final nextVal =
                        (current == '*' || existingTags.contains(current))
                        ? ''
                        : current;
                    _conditions[index] = c.copyWith(value: nextVal);
                    _tagSyncRev++;
                  } else {
                    _creatingTagRows.remove(index);
                    _conditions[index] = c.copyWith(value: v);
                    _tagSyncRev++;
                  }
                });
              },
            ),
            if (isNewTagMode)
              SizedBox(
                width: 138,
                child: TextFormField(
                  key: ValueKey('sf-tag-input-$index-$_tagSyncRev'),
                  initialValue: current == '*' ? '' : current,
                  autofocus: current.isEmpty,
                  style: const TextStyle(fontSize: 13),
                  decoration: InputDecoration(
                    hintText: lib.t('#new_tag', '#новый_тег'),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    final norm = v.trim().isEmpty ? '' : TagUtils.normalize(v);
                    setState(
                      () => _conditions[index] = c.copyWith(value: norm),
                    );
                  },
                ),
              ),
          ],
        );
      case SmartConditionType.keyword:
      case SmartConditionType.titleContains:
        return SizedBox(
          width: 210,
          child: TextFormField(
            key: ValueKey('sf-kw-input-$index-${c.type.name}-$_tagSyncRev'),
            initialValue: c.value ?? '',
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              hintText: c.type == SmartConditionType.titleContains
                  ? lib.t('words in title…', 'слова в заголовке…')
                  : lib.t('word1, word2…', 'слово1, слово2…'),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 8,
                vertical: 6,
              ),
              border: const OutlineInputBorder(),
            ),
            onChanged: (v) {
              setState(() => _conditions[index] = c.copyWith(value: v));
            },
          ),
        );
      case SmartConditionType.created:
      case SmartConditionType.updated:
        final df = c.date ?? const SmartDateFilter(mode: 'last7days');
        return Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownButton<String>(
              value: df.mode,
              isDense: true,
              items: [
                for (final m in const [
                  'today',
                  'yesterday',
                  'last7days',
                  'last30days',
                  'thisMonth',
                  'thisYear',
                  'lastNDays',
                  'range',
                ])
                  DropdownMenuItem(value: m, child: Text(_datePresetLabel(m))),
              ],
              onChanged: (v) {
                if (v != null) {
                  setState(() {
                    _conditions[index] = c.copyWith(
                      date: SmartDateFilter(
                        mode: v,
                        days: v == 'lastNDays' ? (df.days ?? 14) : null,
                        fromMs: v == 'range'
                            ? (df.fromMs ??
                                  DateTime.now()
                                      .subtract(const Duration(days: 7))
                                      .millisecondsSinceEpoch)
                            : null,
                        toMs: v == 'range'
                            ? (df.toMs ?? DateTime.now().millisecondsSinceEpoch)
                            : null,
                      ),
                    );
                  });
                }
              },
            ),
            if (df.mode == 'lastNDays')
              SizedBox(
                width: 64,
                child: TextFormField(
                  initialValue: '${df.days ?? 14}',
                  keyboardType: TextInputType.number,
                  style: const TextStyle(fontSize: 13),
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    final parsed = int.tryParse(v);
                    if (parsed != null && parsed > 0) {
                      setState(() {
                        _conditions[index] = c.copyWith(
                          date: SmartDateFilter(
                            mode: 'lastNDays',
                            days: parsed,
                          ),
                        );
                      });
                    }
                  },
                ),
              ),
            if (df.mode == 'range') ...[
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: df.fromMs != null
                        ? DateTime.fromMillisecondsSinceEpoch(df.fromMs!)
                        : DateTime.now().subtract(const Duration(days: 7)),
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null && mounted) {
                    setState(() {
                      _conditions[index] = c.copyWith(
                        date: SmartDateFilter(
                          mode: 'range',
                          fromMs: DateTime(
                            picked.year,
                            picked.month,
                            picked.day,
                          ).millisecondsSinceEpoch,
                          toMs: df.toMs,
                        ),
                      );
                    });
                  }
                },
                child: Text('${lib.t('From', 'От')}: ${_fmtDate(df.fromMs)}'),
              ),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: df.toMs != null
                        ? DateTime.fromMillisecondsSinceEpoch(df.toMs!)
                        : DateTime.now(),
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null && mounted) {
                    setState(() {
                      _conditions[index] = c.copyWith(
                        date: SmartDateFilter(
                          mode: 'range',
                          fromMs: df.fromMs,
                          toMs: DateTime(
                            picked.year,
                            picked.month,
                            picked.day,
                            23,
                            59,
                            59,
                            999,
                          ).millisecondsSinceEpoch,
                        ),
                      );
                    });
                  }
                },
                child: Text('${lib.t('To', 'До')}: ${_fmtDate(df.toMs)}'),
              ),
            ],
          ],
        );
      case SmartConditionType.folder:
        final folders = _folderChoices();
        final current = c.value ?? SystemFolders.notes;
        final safeVal = folders.any((f) => f.id == current)
            ? current
            : folders.first.id;
        return DropdownButton<String>(
          value: safeVal,
          isDense: true,
          items: [
            for (final f in folders)
              DropdownMenuItem(
                value: f.id,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(f.name, overflow: TextOverflow.ellipsis),
                ),
              ),
          ],
          onChanged: (v) {
            if (v != null) {
              setState(() => _conditions[index] = c.copyWith(value: v));
            }
          },
        );
      case SmartConditionType.attachmentType:
        final current = c.value ?? 'image';
        return DropdownButton<String>(
          value: current,
          isDense: true,
          items: [
            for (final cat in const [
              'image',
              'video',
              'audio',
              'pdf',
              'document',
              'scan',
              'drawing',
              'link',
              'other',
            ])
              DropdownMenuItem(value: cat, child: Text(_attachmentLabel(cat))),
          ],
          onChanged: (v) {
            if (v != null) {
              setState(() => _conditions[index] = c.copyWith(value: v));
            }
          },
        );
      default:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final matchCount = _previewMatchCount();
    final titleText = widget.converting
        ? lib.t('Convert to Smart Folder', 'Преобразовать в умную папку')
        : widget.editing
        ? lib.t('Edit Smart Folder', 'Настроить умную папку')
        : lib.t('New Smart Folder', 'Новая умная папка');

    final bodyColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('smart-folder-name'),
          controller: _name,
          autofocus: !widget.editing && widget.initialName.trim().isEmpty,
          decoration: InputDecoration(
            labelText: lib.t('Folder name', 'Название папки'),
            border: const OutlineInputBorder(),
            isDense: true,
          ),
          onChanged: (_) => setState(() {}),
        ),
        if (widget.converting)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              lib.t(
                'Notes in this folder will be tagged and moved safely to Notes. Deleting a smart folder later never deletes its notes.',
                'Заметки этой папки получат тег и безопасно переместятся в «Заметки». Последующее удаление умной папки не удалит исходные заметки.',
              ),
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
          ),
        const SizedBox(height: PanelSpacing.section),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              lib.t('Include notes matching', 'Включать заметки, если'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            SegmentedButton<SmartMatchMode>(
              segments: [
                ButtonSegment(
                  value: SmartMatchMode.all,
                  label: Text(lib.t('All (AND)', 'Все (И)')),
                ),
                ButtonSegment(
                  value: SmartMatchMode.any,
                  label: Text(lib.t('Any (OR)', 'Любое (ИЛИ)')),
                ),
              ],
              selected: {_match},
              onSelectionChanged: (s) => setState(() => _match = s.first),
            ),
          ],
        ),
        const SizedBox(height: PanelSpacing.field),
        for (int i = 0; i < _conditions.length; i++)
          AnimatedSize(
            duration: AppMotion.duration(context, AppMotion.fast),
            curve: AppMotion.enterCurve,
            child: Container(
              key: ValueKey('sf-cond-$i'),
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: widget.asSheet ? cs.surface : cs.surfaceContainerLow,
                borderRadius: AppRadii.brMd,
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: .5),
                ),
              ),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  DropdownButton<SmartConditionType>(
                    value: _conditions[i].type,
                    isExpanded: MediaQuery.sizeOf(context).width < 400,
                    isDense: true,
                    items: [
                      for (final t in SmartConditionType.values)
                        DropdownMenuItem(value: t, child: Text(_typeLabel(t), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (t) {
                      if (t != null) {
                        setState(() {
                          _creatingTagRows.remove(i);
                          _conditions[i] = _defaultForType(t);
                          _tagSyncRev++;
                        });
                      }
                    },
                  ),
                  DropdownButton<bool>(
                    value: _conditions[i].negate,
                    isExpanded: MediaQuery.sizeOf(context).width < 400,
                    isDense: true,
                    items: [
                      DropdownMenuItem(
                        value: false,
                        child: Text(lib.t('Is / Has', 'Есть / Совпадает')),
                      ),
                      DropdownMenuItem(
                        value: true,
                        child: Text(
                          lib.t('Is not / Missing', 'Нет / Исключить'),
                        ),
                      ),
                    ],
                    onChanged: (neg) {
                      if (neg != null) {
                        setState(() {
                          _conditions[i] = _conditions[i].copyWith(negate: neg);
                        });
                      }
                    },
                  ),
                  _valueEditor(i, _conditions[i]),
                  if (_conditions.length > 1)
                    IconButton(
                      tooltip: lib.t('Remove condition', 'Удалить условие'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() {
                        _conditions.removeAt(i);
                        final shifted = <int>{};
                        for (final r in _creatingTagRows) {
                          if (r < i) shifted.add(r);
                          if (r > i) shifted.add(r - 1);
                        }
                        _creatingTagRows
                          ..clear()
                          ..addAll(shifted);
                        _tagSyncRev++;
                      }),
                      icon: const Icon(Icons.close, size: 17),
                    ),
                ],
              ),
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('sf-add-condition'),
            onPressed: () => setState(
              () => _conditions.add(
                const SmartCondition(
                  type: SmartConditionType.keyword,
                  value: '',
                ),
              ),
            ),
            icon: const Icon(Icons.add, size: 18),
            label: Text(lib.t('Add filter', 'Добавить критерий')),
          ),
        ),
        const SizedBox(height: PanelSpacing.tight),
        Text(
          lib.t(
            'Currently matches ${lib.noteCount(matchCount)}',
            'Сейчас подходит: ${lib.noteCount(matchCount)}',
          ),
          style: TextStyle(
            fontSize: 12.5,
            color: cs.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );

    final canSave = _name.text.trim().isNotEmpty && _conditions.isNotEmpty;

    if (widget.asSheet) {
      final dur = AppMotion.duration(context, AppMotion.fast);
      return Padding(
        key: const ValueKey('smart-folder-dialog'),
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                AnimatedPressScale(
                  haptic: true,
                  onTap: () => Navigator.pop(context),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: cs.surface,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Icon(AppIcons.close, size: 20, color: cs.onSurface),
                  ),
                ),
                Expanded(
                  child: Text(
                    titleText,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
                AnimatedPressScale(
                  key: const ValueKey('sf-save'),
                  haptic: canSave,
                  onTap: canSave
                      ? () => Navigator.pop(
                          context,
                          SmartFolderResult(
                            name: _name.text.trim(),
                            rule: _currentRule,
                          ),
                        )
                      : null,
                  child: AnimatedContainer(
                    duration: dur,
                    curve: AppMotion.enterCurve,
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: canSave ? cs.primary : cs.surfaceContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.check_rounded,
                      size: 21,
                      color: canSave
                          ? cs.onPrimary
                          : cs.onSurfaceVariant.withValues(alpha: 0.45),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: PanelSpacing.section),
            Flexible(
              child: SingleChildScrollView(
                physics: AppMotion.scrollPhysics(context),
                child: bodyColumn,
              ),
            ),
          ],
        ),
      );
    }

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      key: const ValueKey('smart-folder-dialog'),
      title: Text(titleText),
      content: SizedBox(
        width: 600,
        child: SingleChildScrollView(child: bodyColumn),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(lib.t('Cancel', 'Отмена')),
        ),
        FilledButton(
          key: const ValueKey('sf-save'),
          onPressed: !canSave
              ? null
              : () => Navigator.pop(
                  context,
                  SmartFolderResult(
                    name: _name.text.trim(),
                    rule: _currentRule,
                  ),
                ),
          child: Text(lib.t('Save', 'Сохранить')),
        ),
      ],
    );
  }
}
