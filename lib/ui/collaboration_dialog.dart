import 'package:flutter/material.dart';

import '../library.dart';
import 'theme.dart';

/// Prompts for either an invitation or the server credentials used to publish.
Future<(String, String)?> promptForCollaboration(
  BuildContext context,
  Library library, {
  required bool joining,
  String initial = '',
}) {
  var primary = initial.trim();
  var key = '';
  return showDialog<(String, String)>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
        contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
        actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        backgroundColor: Theme.of(context).colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: AppRadii.brXl),
        title: Text(
          joining
              ? library.t('Open shared note', 'Открыть общую заметку')
              : library.t('Collaborate', 'Совместное редактирование'),
        ),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  joining
                      ? library.t(
                          'Paste the invitation from the note owner.',
                          'Вставьте ссылку, которую прислал владелец заметки.',
                        )
                      : library.t(
                          'Anyone with the invitation can edit this note until you stop sharing. Text, lists and checklists are supported.',
                          'Любой, у кого есть ссылка, сможет редактировать заметку, пока вы не отключите доступ. Поддерживаются текст, списки и чек-листы.',
                        ),
                ),
                const SizedBox(height: PanelSpacing.section),
                TextFormField(
                  initialValue: initial,
                  onChanged: (value) => update(() => primary = value.trim()),
                  autofocus: initial.isEmpty,
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: joining
                        ? library.t('Invitation link', 'Ссылка-приглашение')
                        : library.t(
                            'Collaboration server URL',
                            'Адрес сервера совместной работы',
                          ),
                  ),
                ),
                if (!joining) ...[
                  const SizedBox(height: PanelSpacing.field),
                  TextFormField(
                    onChanged: (value) => update(() => key = value.trim()),
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: library.t(
                        'Server creation key',
                        'Ключ создания заметок',
                      ),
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
            child: Text(library.t('Cancel', 'Отмена')),
          ),
          FilledButton(
            onPressed: primary.isEmpty || (!joining && key.isEmpty)
                ? null
                : () => Navigator.pop(context, (primary, key)),
            child: Text(
              joining
                  ? library.t('Open', 'Открыть')
                  : library.t('Create invitation', 'Создать приглашение'),
            ),
          ),
        ],
      ),
    ),
  );
}
