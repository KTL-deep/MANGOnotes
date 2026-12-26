import 'theme.dart';
import 'package:flutter/material.dart';

import '../data/notes_backup.dart';
import '../library.dart';

Future<Set<String>?> previewBackupImport(
  BuildContext context,
  Library library,
  NotesBackup backup,
) => showDialog<Set<String>>(
  context: context,
  builder: (_) => _BackupImportDialog(library, backup.preview(library.notes)),
);

class _BackupImportDialog extends StatefulWidget {
  const _BackupImportDialog(this.library, this.entries);

  final Library library;
  final List<BackupNotePreview> entries;

  @override
  State<_BackupImportDialog> createState() => _BackupImportDialogState();
}

class _BackupImportDialogState extends State<_BackupImportDialog> {
  final _copies = <String>{};

  @override
  Widget build(BuildContext context) {
    final t = widget.library.t;
    final entries = widget.entries;
    final counts = <BackupRelation, int>{};
    for (final entry in entries) {
      counts.update(entry.relation, (n) => n + 1, ifAbsent: () => 1);
    }
    final fresh = counts[BackupRelation.newNote] ?? 0;
    String label(BackupRelation relation) => switch (relation) {
      BackupRelation.newNote => t('New', 'Новая'),
      BackupRelation.older => t('Older than local', 'Старее текущей'),
      BackupRelation.sameTime => t('Same revision time', 'То же время версии'),
      BackupRelation.newer => t('Newer than local', 'Новее текущей'),
    };
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      title: Text(t('Preview backup', 'Содержимое резервной копии')),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t(
                  'New: $fresh · Older: ${counts[BackupRelation.older] ?? 0}'
                      ' · Same time: ${counts[BackupRelation.sameTime] ?? 0}'
                      ' · Newer: ${counts[BackupRelation.newer] ?? 0}',
                  'Новых: $fresh · Старее: ${counts[BackupRelation.older] ?? 0}'
                      ' · То же время: ${counts[BackupRelation.sameTime] ?? 0}'
                      ' · Новее: ${counts[BackupRelation.newer] ?? 0}',
                ),
                key: const ValueKey('backup-summary'),
              ),
              const SizedBox(height: PanelSpacing.item),
              Text(
                t(
                  'New notes are added. To restore a different revision of an existing '
                      'note, select it below. Current notes are never replaced.',
                  'Новые заметки добавятся. Чтобы восстановить редакцию существующей '
                      'заметки отдельной копией, отметь её ниже. Текущие заметки не заменяются.',
                ),
              ),
              if (entries.any((entry) => entry.title == null)) ...[
                const SizedBox(height: PanelSpacing.tight),
                Text(
                  t(
                    'Protected notes cannot be copied and open only in the original '
                        'Windows account or Android installation.',
                    'Защищённые заметки нельзя восстановить копией. Они открываются '
                        'только в исходной учётной записи Windows или установке Android.',
                  ),
                ),
              ],
              if (entries.isNotEmpty) ...[
                const SizedBox(height: PanelSpacing.item),
                SizedBox(
                  height: (MediaQuery.sizeOf(context).height * .38)
                      .clamp(110, 340)
                      .toDouble(),
                  child: ListView.builder(
                    primary: false,
                    itemCount: entries.length,
                    itemBuilder: (_, index) {
                      final entry = entries[index];
                      final name = entry.title == null
                          ? t('Protected note', 'Защищённая заметка')
                          : entry.title!.isEmpty
                          ? t('Untitled note', 'Заметка без названия')
                          : entry.title!;
                      final title = Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      );
                      final subtitle = Text(label(entry.relation));
                      return entry.canCopy
                          ? CheckboxListTile(
                              key: ValueKey('backup-copy-${entry.id}'),
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: title,
                              subtitle: subtitle,
                              value: _copies.contains(entry.id),
                              onChanged: (selected) => setState(() {
                                if (selected == true) {
                                  _copies.add(entry.id);
                                } else {
                                  _copies.remove(entry.id);
                                }
                              }),
                            )
                          : ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: title,
                              subtitle: subtitle,
                            );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('Cancel', 'Отмена')),
        ),
        FilledButton(
          key: const ValueKey('apply-backup'),
          onPressed: () => Navigator.pop(context, Set<String>.of(_copies)),
          child: Text(
            _copies.isEmpty
                ? t('Import missing items', 'Добавить недостающее')
                : t(
                    'Import and restore copies',
                    'Импортировать и восстановить копии',
                  ),
          ),
        ),
      ],
    );
  }
}
