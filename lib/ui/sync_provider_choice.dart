import 'package:flutter/material.dart';

/// Explicitly resolve a previously active Drive provider on a build that
/// cannot use it. Closing the dialog leaves the persistent offline gate set.
class SyncProviderChoiceDialog extends StatelessWidget {
  const SyncProviderChoiceDialog({
    super.key,
    required this.russian,
    required this.googleDriveAvailable,
    required this.hasGoogleDriveConfig,
    required this.hasWebDavConfig,
  });

  final bool russian, googleDriveAvailable, hasGoogleDriveConfig, hasWebDavConfig;

  String t(String en, String ru) => russian ? ru : en;

  @override
  Widget build(BuildContext context) => SimpleDialog(
    key: const ValueKey('sync-provider-choice-dialog'),
    title: Text(t('Choose synchronization', 'Выберите синхронизацию')),
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
        child: Text(
          googleDriveAvailable
              ? t(
                'Synchronization is paused after a version change. Your saved accounts and local notes are intact. Choose which library to merge with, or stay local.',
                'После смены версии синхронизация приостановлена. Аккаунты и локальные заметки сохранены. Выберите библиотеку для объединения или работайте локально.',
              )
              : t(
                'Mango Voice does not sync with Google Drive. Your saved account and local notes are intact. Choose Nextcloud / WebDAV or stay local. No cloud data is deleted.',
                'Mango Voice не синхронизируется с Google Диском. Аккаунт и локальные заметки сохранены. Выберите Nextcloud / WebDAV или работайте локально. Облачные данные не удаляются.',
              ),
        ),
      ),
      if (googleDriveAvailable && hasGoogleDriveConfig)
        SimpleDialogOption(
          key: const ValueKey('choose-google-drive-provider'),
          onPressed: () => Navigator.pop(context, 'googleDrive'),
          child: Text(t('Use Google Drive', 'Использовать Google Диск')),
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
