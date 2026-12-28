import 'package:flutter/material.dart';

/// Explicitly resolve a previously active Drive provider on a build that
/// cannot use it. Closing the dialog leaves the persistent offline gate set.
class SyncProviderChoiceDialog extends StatelessWidget {
  const SyncProviderChoiceDialog({
    super.key,
    required this.russian,
    required this.hasWebDavConfig,
  });

  final bool russian, hasWebDavConfig;

  String t(String en, String ru) => russian ? ru : en;

  @override
  Widget build(BuildContext context) => SimpleDialog(
    key: const ValueKey('sync-provider-choice-dialog'),
    title: Text(t('Choose synchronization', 'Выберите синхронизацию')),
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
        child: Text(
          t(
                'Google Drive sync is paused in this version. Your saved account and local notes are intact. Choose Nextcloud / WebDAV or stay local. No cloud data is deleted.',
                'В этой версии синхронизация через Google Диск приостановлена. Аккаунт и локальные заметки сохранены. Выберите Nextcloud / WebDAV или работайте локально. Облачные данные не удаляются.',
              ),
        ),
      ),
      SimpleDialogOption(
        key: const ValueKey('choose-webdav-provider'),
        onPressed: () => Navigator.pop(
          context, hasWebDavConfig ? 'webdav' : 'configureWebDav',
        ),
        child: Text(
          hasWebDavConfig
              ? t('Use saved Nextcloud / WebDAV', 'Использовать сохранённый Nextcloud / WebDAV')
              : t('Configure Nextcloud / WebDAV', 'Настроить Nextcloud / WebDAV'),
        ),
      ),
      SimpleDialogOption(
        key: const ValueKey('choose-local-provider'),
        onPressed: () => Navigator.pop(context, 'none'),
        child: Text(t('Local only, no synchronization', 'Только локально, без синхронизации')),
      ),
    ],
  );
}
