import 'dart:convert';

import 'package:flutter/material.dart';

import '../sync/google_drive_auth.dart';
import '../platform.dart';
import '../data/google_drive_diagnostics.dart';
import 'compact_settings_switch.dart';
import 'theme.dart';

typedef DriveConnectAction =
    Future<void> Function({
      required bool chooseAccount,
      required Future<bool> Function(DriveAccount account) confirmAccount,
    });
typedef DrivePreferencesAction =
    Future<void> Function({bool? syncOnStartup, bool? syncOnEdit});

/// Pure setup UI. The library owns provider activation, account/root binding
/// and synchronization. Opening the panel only checks feature availability.
class GoogleDriveSettings extends StatefulWidget {
  const GoogleDriveSettings({
    super.key,
    required this.russian,
    required this.auth,
    required this.account,
    required this.active,
    required this.otherProviderActive,
    required this.syncing,
    required this.syncOnStartup,
    required this.syncOnEdit,
    required this.onConnect,
    required this.onDisconnect,
    required this.onActivate,
    required this.onSync,
    required this.onPreferences,
    this.syncError = '',
    this.openUrl = Native.openUrl,
  });
  final bool russian,
      active,
      otherProviderActive,
      syncing,
      syncOnStartup,
      syncOnEdit;
  final GoogleDriveAuth auth;
  final DriveAccount? account;
  final DriveConnectAction onConnect;
  final Future<void> Function() onDisconnect, onActivate, onSync;
  final DrivePreferencesAction onPreferences;
  final String syncError;
  final Future<bool> Function(String) openUrl;

  @override
  State<GoogleDriveSettings> createState() => _GoogleDriveSettingsState();
}

class _GoogleDriveSettingsState extends State<GoogleDriveSettings> {
  late Future<DriveAuthAvailability> _availability;
  bool _busy = false;
  bool _needsDesktopSecret = false;
  String? _error;
  String t(String en, String ru) => widget.russian ? ru : en;
  static const _qa = bool.fromEnvironment('MANGO_GOOGLE_DRIVE_QA');
  String get _rootName => _qa ? 'MANGOnotes Test' : 'MANGOnotes';
  bool get enabled => !_busy && !widget.syncing;

  @override
  void initState() {
    super.initState();
    _availability = widget.auth.availability();
  }

  @override
  void didUpdateWidget(covariant GoogleDriveSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.auth, oldWidget.auth)) {
      _availability = widget.auth.availability();
    }
    if (oldWidget.syncError.isNotEmpty && widget.syncError.isEmpty) {
      _error = null;
    }
  }

  String _failure(Object e) {
    if (e is DriveAuthException) {
      final message = switch (e.code) {
        DriveAuthCode.reauthRequired || DriveAuthCode.accountMismatch => t(
          'Reconnect the saved Google account.',
          'Подключите сохранённый аккаунт Google заново.',
        ),
        DriveAuthCode.insufficientScope => t(
          'Google Drive file permission was not granted.',
          'Не предоставлен доступ к файлам Google Drive.',
        ),
        DriveAuthCode.unavailable => t(
          'Google Drive authorization is unavailable.',
          'Авторизация Google Drive недоступна.',
        ),
        DriveAuthCode.secureStorage => t(
          'Could not securely save the connection.',
          'Не удалось безопасно сохранить подключение.',
        ),
        DriveAuthCode.desktopClientSecret =>
          e.phase == DriveAuthPhase.localClientConfig
              ? t(
                  'Choose a valid Desktop OAuth JSON for this MANGOnotes client, or enter its client secret locally.',
                  'Выберите правильный Desktop OAuth JSON для этого клиента MANGOnotes или введите Client secret на устройстве.',
                )
              : t(
                  'Google requires the registered Windows Desktop client secret. Configure it locally, then connect again.',
                  'Google требует Client secret зарегистрированного Windows Desktop клиента. Настройте его на этом устройстве, затем подключитесь снова.',
                ),
        DriveAuthCode.desktopBuildConfig => t(
          'Google rejected this Windows app configuration. Update MANGOnotes or contact support.',
          'Google отклонил конфигурацию приложения Windows. Обновите MANGOnotes или обратитесь в поддержку.',
        ),
        DriveAuthCode.busy => t(
          'Authorization is already in progress.',
          'Авторизация уже выполняется.',
        ),
        DriveAuthCode.cancelled => t(
          'Connection was cancelled.',
          'Подключение отменено.',
        ),
        DriveAuthCode.network || DriveAuthCode.invalidResponse => t(
          'Could not connect to Google Drive. Try again.',
          'Не удалось подключиться к Google Drive. Повторите попытку.',
        ),
      };
      final detail = e.safeDiagnostic;
      return detail.isEmpty ? message : '$message [$detail]';
    }
    // Never print native/HTTP failure details containing token-bearing data.
    return googleDriveDiagnostic(e, russian: widget.russian);
  }

  Future<void> _run(Future<void> Function() fn) async {
    if (!enabled) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await fn();
    } catch (e) {
      if (mounted &&
          !(e is DriveAuthException && e.code == DriveAuthCode.cancelled)) {
        setState(() {
          _error = _failure(e);
          if (e is DriveAuthException &&
              e.code == DriveAuthCode.desktopClientSecret) {
            _needsDesktopSecret = true;
          }
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _configureDesktopSecret() => _run(() async {
    if (!widget.auth.supportsDesktopClientSecret) return;
    final action = await showDialog<({String action, String? secret})>(
      context: context,
      builder: (ctx) => _DesktopSecretDialog(russian: widget.russian),
    );
    if (!mounted || action == null) return;
    switch (action.action) {
      case 'clear':
        await widget.auth.clearDesktopClientSecret();
        break;
      case 'import':
        // File chooser is local only. Do not retain, copy or upload the JSON.
        final file = await Native.pick();
        if (file == null || !mounted) return;
        String contents;
        try {
          final name = file['name'];
          final encoded = file['data'];
          if (name is! String ||
              !name.toLowerCase().endsWith('.json') ||
              encoded is! String ||
              encoded.length > 43696) {
            throw const FormatException();
          }
          contents = utf8.decode(base64Decode(encoded));
        } catch (_) {
          throw const DriveAuthException(
            DriveAuthCode.desktopClientSecret,
            phase: DriveAuthPhase.localClientConfig,
          );
        }
        await widget.auth.importDesktopClientConfiguration(contents);
        break;
      case 'save':
        await widget.auth.saveDesktopClientSecret(action.secret ?? '');
        break;
      default:
        return;
    }
    if (mounted) setState(() => _needsDesktopSecret = false);
  });

  Future<bool> _confirm(String title, String message, String action) async {
    if (!mounted) return false;
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(message)),
        actions: [
          TextButton(
            key: const ValueKey('drive-confirm-cancel'),
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('Cancel', 'Отмена')),
          ),
          FilledButton(
            key: const ValueKey('drive-confirm-apply'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return mounted && result == true;
  }

  Future<bool> _confirmAccount(DriveAccount account) => _confirm(
    t('Connect Google Drive?', 'Подключить Google Drive?'),
    t(
      'Account: ${account.email}\n\nLocal unprotected notes and attachments will merge into the $_rootName folder. ${widget.otherProviderActive ? 'The other sync provider will stop syncing. ' : ''}Nothing is deleted from either cloud. Protected notes stay on this device.',
      'Аккаунт: ${account.email}\n\nЛокальные незащищённые заметки и вложения будут объединены с папкой $_rootName. ${widget.otherProviderActive ? 'Синхронизация через другой сервис остановится. ' : ''}Данные в облаке не удаляются. Защищённые заметки останутся на устройстве.',
    ),
    t('Connect', 'Подключить'),
  );

  Future<void> _connect({required bool chooseAccount}) => _run(
    () => widget.onConnect(
      chooseAccount: chooseAccount,
      confirmAccount: _confirmAccount,
    ),
  );

  Future<void> _activate() => _run(() async {
    final account = widget.account;
    if (account == null || !await _confirmAccount(account)) return;
    await widget.onActivate();
  });

  Future<void> _disconnect() => _run(() async {
    if (!await _confirm(
      t('Disconnect Google Drive?', 'Отключить Google Drive?'),
      t(
        'This device stops syncing. Your notes and files in Drive and on other devices are not deleted.',
        'На этом устройстве синхронизация остановится. Заметки и файлы в Drive и на других устройствах не удаляются.',
      ),
      t('Disconnect', 'Отключить'),
    ))
      return;
    await widget.onDisconnect();
  });

  String _unavailable(DriveAuthAvailabilityReason reason) => switch (reason) {
    DriveAuthAvailabilityReason.notConfigured => t(
      'Google Drive is not configured in this build.',
      'В этой сборке Google Drive ещё не настроен.',
    ),
    DriveAuthAvailabilityReason.playServicesUnavailable => t(
      'Google Play services are unavailable on this device.',
      'На этом устройстве недоступны сервисы Google Play.',
    ),
    DriveAuthAvailabilityReason.unsupportedPlatform => t(
      'Google Drive is unavailable on this platform.',
      'Google Drive недоступен на этой платформе.',
    ),
    DriveAuthAvailabilityReason.ready => '',
  };

  Future<void> _openPrivacyPolicy() async {
    const url = 'https://ktl-deep.github.io/MANGOnotes/privacy.html';
    try {
      if (await widget.openUrl(url)) return;
    } catch (_) {
      // No raw platform exception is displayed.
    }
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(t(
        'Could not open the privacy policy. $url',
        'Не удалось открыть политику конфиденциальности. $url',
      ))),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<DriveAuthAvailability>(
    future: _availability,
    builder: (context, snapshot) {
      final status = snapshot.data;
      final available = status?.available == true;
      final account = widget.account;
      final buttonEnabled = enabled && available;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Google Drive',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: PanelSpacing.item),
          Text(
            t(
              'Sync in the $_rootName folder. Only files managed by this app are accessible.',
              'Обмен через папку $_rootName. Доступ только к файлам, которыми управляет приложение.',
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('drive-privacy-policy'),
              onPressed: _openPrivacyPolicy,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 48),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: Text(t('Privacy policy', 'Политика конфиденциальности')),
            ),
          ),
          if (_qa)
            Text(
              t(
                'Test profile only; production data is not used.',
                'Тестовый профиль: рабочие данные не используются.',
              ),
              key: const ValueKey('drive-qa-label'),
            ),
          if (account != null) ...[
            const SizedBox(height: PanelSpacing.item),
            Text(
              account.email,
              key: const ValueKey('drive-account'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              widget.active
                  ? t('Active sync provider', 'Активная синхронизация')
                  : t('Inactive connection', 'Подключено, обмен выключен'),
              key: const ValueKey('drive-active-status'),
            ),
          ],
          if (snapshot.connectionState == ConnectionState.waiting)
            Text(t('Checking availability…', 'Проверка доступности…'))
          else if (!available) ...[
            Text(
              status == null
                  ? t(
                      'Google Drive is unavailable.',
                      'Google Drive недоступен.',
                    )
                  : _unavailable(status.reason),
              key: const ValueKey('drive-unavailable'),
            ),
            TextButton(
              key: const ValueKey('drive-check-availability'),
              onPressed: enabled
                  ? () => setState(
                      () => _availability = widget.auth.availability(),
                    )
                  : null,
              child: Text(t('Check again', 'Проверить снова')),
            ),
          ],
          if (_error != null ||
              (!widget.syncing && widget.syncError.isNotEmpty))
            Text(
              _error ?? widget.syncError,
              key: const ValueKey('drive-error'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (_needsDesktopSecret && widget.auth.supportsDesktopClientSecret)
            TextButton(
              key: const ValueKey('drive-desktop-secret-configure'),
              onPressed: enabled ? _configureDesktopSecret : null,
              child: Text(
                t('Configure Desktop OAuth', 'Настроить OAuth для Windows'),
              ),
            ),
          const SizedBox(height: PanelSpacing.item),
          if (account == null)
            FilledButton(
              key: const ValueKey('drive-connect'),
              onPressed: buttonEnabled
                  ? () => _connect(chooseAccount: true)
                  : null,
              child: Text(t('Connect Google Drive', 'Подключить Google Drive')),
            )
          else ...[
            if (!widget.active)
              FilledButton(
                key: const ValueKey('drive-activate'),
                onPressed: buttonEnabled ? _activate : null,
                child: Text(t('Use Google Drive', 'Использовать Google Drive')),
              ),
            if (widget.active)
              FilledButton(
                key: const ValueKey('drive-sync'),
                onPressed: buttonEnabled ? () => _run(widget.onSync) : null,
                child: Text(
                  widget.syncing
                      ? t('Syncing…', 'Синхронизация…')
                      : t('Sync now', 'Синхронизировать'),
                ),
              ),
            CompactSettingsSwitch(
              key: const ValueKey('drive-startup'),
              title: Text(t('Sync on startup', 'При запуске')),
              value: widget.syncOnStartup,
              onChanged: enabled
                  ? (v) => _run(() => widget.onPreferences(syncOnStartup: v))
                  : null,
            ),
            CompactSettingsSwitch(
              key: const ValueKey('drive-on-edit'),
              title: Text(t('Sync after editing', 'После редактирования')),
              value: widget.syncOnEdit,
              onChanged: enabled
                  ? (v) => _run(() => widget.onPreferences(syncOnEdit: v))
                  : null,
            ),
            TextButton(
              key: const ValueKey('drive-reauth'),
              onPressed: buttonEnabled
                  ? () => _connect(chooseAccount: false)
                  : null,
              child: Text(t('Reconnect account', 'Переподключить аккаунт')),
            ),
            TextButton(
              key: const ValueKey('drive-change-account'),
              onPressed: buttonEnabled
                  ? () => _connect(chooseAccount: true)
                  : null,
              child: Text(t('Change account', 'Сменить аккаунт')),
            ),
            TextButton(
              key: const ValueKey('drive-disconnect'),
              onPressed: enabled ? _disconnect : null,
              child: Text(t('Disconnect', 'Отключить')),
            ),
          ],
          if (_busy) const LinearProgressIndicator(key: ValueKey('drive-busy')),
        ],
      );
    },
  );
}

// Own the controller for the entire dialog route lifecycle (including exit
// animation); never populate it from the stored secret.
class _DesktopSecretDialog extends StatefulWidget {
  const _DesktopSecretDialog({required this.russian});
  final bool russian;

  @override
  State<_DesktopSecretDialog> createState() => _DesktopSecretDialogState();
}

class _DesktopSecretDialogState extends State<_DesktopSecretDialog> {
  final _controller = TextEditingController();
  String t(String en, String ru) => widget.russian ? ru : en;
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      t('Desktop OAuth configuration', 'Настройка OAuth для Windows'),
    ),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            t(
              'Import the JSON downloaded for the registered Desktop app in Google Cloud, or enter its client secret. Do not enter your Google password. The credential stays encrypted on this device.',
              'Выберите JSON-файл зарегистрированного приложения Desktop в Google Cloud или введите его Client secret. Не вводите пароль Google. Данные сохраняются зашифрованными только на этом устройстве.',
            ),
          ),
          const SizedBox(height: PanelSpacing.item),
          OutlinedButton(
            key: const ValueKey('drive-desktop-secret-import'),
            onPressed: () =>
                Navigator.pop(context, (action: 'import', secret: null)),
            child: Text(t('Import Desktop JSON', 'Импорт Desktop JSON')),
          ),
          const SizedBox(height: PanelSpacing.item),
          TextField(
            key: const ValueKey('drive-desktop-secret-input'),
            controller: _controller,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            maxLength: 512,
            decoration: const InputDecoration(labelText: 'Client secret'),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        key: const ValueKey('drive-desktop-secret-clear'),
        onPressed: () =>
            Navigator.pop(context, (action: 'clear', secret: null)),
        child: Text(t('Clear', 'Очистить')),
      ),
      TextButton(
        key: const ValueKey('drive-desktop-secret-cancel'),
        onPressed: () => Navigator.pop(context),
        child: Text(t('Cancel', 'Отмена')),
      ),
      FilledButton(
        key: const ValueKey('drive-desktop-secret-save'),
        onPressed: () =>
            Navigator.pop(context, (action: 'save', secret: _controller.text)),
        child: Text(t('Save', 'Сохранить')),
      ),
    ],
  );
}
