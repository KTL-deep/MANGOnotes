import 'dart:async';

import 'package:flutter/material.dart';
import '../data/release_update_checker.dart';
import '../data/automatic_update_controller.dart';
import 'compact_settings_switch.dart';
import 'theme.dart';

typedef UpdateTranslate = String Function(String, String);
typedef OpenOfficialRelease = Future<void> Function(OfficialRelease);

ButtonStyle _compactUpdateAction(BuildContext context) => TextButton.styleFrom(
  minimumSize: Size(0, PanelSpacing.target(context)),
  visualDensity: VisualDensity.standard,
  tapTargetSize: PanelSpacing.touch(context)
      ? MaterialTapTargetSize.padded
      : MaterialTapTargetSize.shrinkWrap,
  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
);

/// One compact, nonmodal notice, with no background installer or download.
class ReleaseUpdateNotice extends StatelessWidget {
  const ReleaseUpdateNotice({
    super.key,
    required this.checker,
    required this.translate,
    required this.openRelease,
    this.automatic,
  });
  final ReleaseUpdateChecker checker;
  final AutomaticUpdateController? automatic;
  final UpdateTranslate translate;
  final OpenOfficialRelease openRelease;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([checker, if (automatic != null) automatic!]),
    builder: (context, _) {
      final release = checker.notice;
      if (release == null) return const SizedBox.shrink();
      final cs = Theme.of(context).colorScheme;
      final updater = automatic;
      final matching =
          updater != null &&
          updater.enabled &&
          updater.release?.version.compareTo(release.version) == 0;
      final label = matching
          ? switch (updater.phase) {
              AutomaticUpdatePhase.downloading => translate(
                'Downloading Mango ${release.version}…',
                'Загрузка Mango ${release.version}…',
              ),
              AutomaticUpdatePhase.verifying => translate(
                'Verifying Mango ${release.version}…',
                'Проверка Mango ${release.version}…',
              ),
              AutomaticUpdatePhase.ready => translate(
                'Mango ${release.version} verified',
                'Mango ${release.version} проверен',
              ),
              _ => null,
            }
          : null;
      return Container(
        key: const ValueKey('release-update-notice'),
        width: double.infinity,
        color: cs.surfaceContainerLow,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          children: [
            Text(
              label ??
                  translate(
                    'Mango ${release.version} is available',
                    'Доступно обновление Mango ${release.version}',
                  ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (matching && updater.androidReady)
              TextButton(
                key: const ValueKey('release-auto-install-notice'),
                onPressed: () => unawaited(updater.requestAndroidInstall()),
                child: Text(translate('Install', 'Установить')),
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: TextButton(
                    key: const ValueKey('release-update-open'),
                    onPressed: () => unawaited(openRelease(release)),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: const TextStyle(fontSize: 12),
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                    child: Text(translate('View release', 'Открыть релиз')),
                  ),
                ),
                IconButton(
                  key: const ValueKey('release-update-dismiss'),
                  tooltip: translate(
                    'Dismiss this version',
                    'Скрыть это обновление',
                  ),
                  onPressed: () => unawaited(checker.dismiss()),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close, size: 18),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

class ReleaseUpdateSettings extends StatelessWidget {
  const ReleaseUpdateSettings({
    super.key,
    required this.checker,
    required this.translate,
    required this.openRelease,
    this.automatic,
  });
  final ReleaseUpdateChecker checker;
  final AutomaticUpdateController? automatic;
  final UpdateTranslate translate;
  final OpenOfficialRelease openRelease;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([checker, if (automatic != null) automatic!]),
    builder: (context, _) {
      final result = checker.manualResult;
      final release = result?.release;
      final text = switch (result?.status) {
        ReleaseCheckStatus.updateAvailable => translate(
          'Mango ${release!.version} is available',
          'Доступно обновление Mango ${release.version}',
        ),
        ReleaseCheckStatus.upToDate => translate(
          'You have the latest version',
          'У вас актуальная версия',
        ),
        ReleaseCheckStatus.unavailable => translate(
          'Could not check for updates',
          'Не удалось проверить обновления',
        ),
        null => null,
      };
      return Column(
        key: const ValueKey('release-update-settings'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            type: MaterialType.transparency,
            child: CompactSettingsSwitch(
              key: const ValueKey('release-update-automatic'),
              title: Text(
                translate(
                  'Check for updates automatically',
                  'Автопроверка обновлений',
                ),
              ),
              value: checker.automatic,
              onChanged: checker.initialized && !checker.savingPreference
                  ? (value) => unawaited(checker.setAutomatic(value))
                  : null,
            ),
          ),
          if (automatic != null)
            AutomaticUpdateSection(
              controller: automatic!,
              showFallback:
                  release == null || automatic!.release?.url != release.url,
              translate: translate,
              openRelease: openRelease,
            ),
          OutlinedButton.icon(
            key: const ValueKey('release-update-check'),
            style: _compactUpdateAction(context),
            onPressed: checker.initialized && !checker.checking
                ? () => unawaited(checker.check(manual: true))
                : null,
            icon: checker.checking
                ? const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh, size: 17),
            label: Text(
              checker.checking
                  ? translate('Checking…', 'Проверка…')
                  : translate('Check for updates', 'Проверить обновления'),
            ),
          ),
          if (text != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                text,
                key: const ValueKey('release-update-manual-result'),
                textAlign: TextAlign.start,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (release != null)
            TextButton(
              key: const ValueKey('release-update-manual-open'),
              style: _compactUpdateAction(context),
              onPressed: () => unawaited(openRelease(release)),
              child: Text(
                translate('View official release', 'Открыть официальный релиз'),
              ),
            ),
        ],
      );
    },
  );
}

/// Separate opt-in. Failed transfers are only reported here, not as repeated
/// modal prompts. Manual release checking/navigation always remains available.
class AutomaticUpdateSection extends StatelessWidget {
  const AutomaticUpdateSection({
    super.key,
    required this.controller,
    required this.translate,
    required this.openRelease,
    this.showFallback = true,
  });
  final AutomaticUpdateController controller;
  final bool showFallback;
  final UpdateTranslate translate;
  final OpenOfficialRelease openRelease;

  String? _status() {
    final c = controller;
    if (!c.initialized)
      return translate(
        'Checking installation support…',
        'Проверяем способ установки…',
      );
    if (!c.supported)
      return translate(
        'Automatic installation is unavailable for this setup. Use the official release.',
        'Автоустановка недоступна для этой сборки. Используйте официальный релиз.',
      );
    if (c.savingPreference && c.revocationUncertain)
      return translate(
        'Disabling automatic updates…',
        'Отключение автообновления…',
      );
    final preferenceError = switch (c.preferenceError) {
      'disableNotConfirmed' => translate(
        'Could not save the setting or confirm cancellation. Retry disabling. Installation is blocked for this exit.',
        'Не удалось сохранить настройку или подтвердить отмену. Повторите отключение. Установка при текущем закрытии заблокирована.',
      ),
      'disableNotSaved' => translate(
        'Update cancelled, but the setting was not saved. Retry disabling.',
        'Обновление отменено, но настройка не сохранена. Повторите отключение.',
      ),
      'cancelNotConfirmed' => translate(
        'Could not confirm cancellation. Installation is blocked for this exit. Retry disabling.',
        'Не удалось подтвердить отмену. Установка при текущем закрытии заблокирована. Повторите отключение.',
      ),
      'enableNotSaved' => translate(
        'Could not save the setting. Automatic updates remain off.',
        'Не удалось сохранить настройку. Автообновление выключено.',
      ),
      _ => null,
    };
    if (preferenceError != null) return preferenceError;
    if (!c.enabled && c.phase != AutomaticUpdatePhase.failed) return null;
    final version = c.release?.version;
    return switch (c.phase) {
      AutomaticUpdatePhase.idle => null,
      AutomaticUpdatePhase.downloading =>
        c.progress == null
            ? translate('Downloading update…', 'Загрузка обновления…')
            : translate(
                'Downloading: ${(c.progress! * 100).floor()}%',
                'Загрузка: ${(c.progress! * 100).floor()}%',
              ),
      AutomaticUpdatePhase.verifying => translate(
        'Verifying update…',
        'Проверка обновления…',
      ),
      AutomaticUpdatePhase.ready =>
        c.kind == AutomaticUpdateKind.androidArm64
            ? switch (c.installResult) {
                AutomaticInstallResult.launched => translate(
                  'Complete or cancel installation in the Android system dialog.',
                  'Подтвердите или отмените установку в системном окне Android.',
                ),
                AutomaticInstallResult.permissionRequired => translate(
                  'Allow installation from this app in Android settings, then tap Install again.',
                  'Разрешите установку из Mango в настройках Android, затем снова нажмите «Установить».',
                ),
                AutomaticInstallResult.unavailable ||
                AutomaticInstallResult.rejected => translate(
                  'Could not open the installer. Retry or use the official release.',
                  'Не удалось открыть установщик. Повторите или откройте официальный релиз.',
                ),
                null => translate(
                  'Mango $version verified. Install with Android confirmation.',
                  'Mango $version проверен. Установка с подтверждением Android.',
                ),
              }
            : translate(
                'Mango $version verified and ready. Installs after a normal safe exit.',
                'Mango $version проверен и готов. Установится при обычном безопасном закрытии.',
              ),
      AutomaticUpdatePhase.failed => translate(
        'Could not prepare the update. Retry or use the official release.',
        'Не удалось подготовить обновление. Повторите или откройте официальный релиз.',
      ),
    };
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller;
      final text = _status();
      return Column(
        key: const ValueKey('release-auto-update-section'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            type: MaterialType.transparency,
            child: CompactSettingsSwitch(
              key: const ValueKey('release-auto-install-toggle'),
              title: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    c.supported && c.kind != AutomaticUpdateKind.androidArm64
                        ? translate(
                            'Download and install automatically',
                            'Автозагрузка и установка',
                          )
                        : translate(
                            'Download updates automatically',
                            'Автозагрузка обновлений',
                          ),
                  ),
                  if (c.supported && c.phase != AutomaticUpdatePhase.ready)
                    Text(
                      c.kind == AutomaticUpdateKind.androidArm64
                          ? translate(
                              'Installation requires your confirmation.',
                              'Установка требует подтверждения.',
                            )
                          : translate(
                              'Install on normal app exit.',
                              'Установка при обычном закрытии.',
                            ),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
              value: c.enabled,
              onChanged:
                  c.initialized &&
                      c.supported &&
                      !c.savingPreference &&
                      !c.requestingInstall &&
                      !c.revocationUncertain
                  ? (value) => unawaited(c.setEnabled(value))
                  : null,
            ),
          ),
          if (text != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                text,
                key: const ValueKey('release-auto-status'),
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.start,
              ),
            ),
          if (c.busy)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: LinearProgressIndicator(
                key: const ValueKey('release-auto-progress'),
                value: c.progress,
              ),
            ),

          Wrap(
            spacing: 4,
            runSpacing: 0,
            children: [
              if (c.revocationUncertain && !c.savingPreference)
                TextButton(
                  key: const ValueKey('release-auto-retry-disable'),
                  style: _compactUpdateAction(context),
                  onPressed: () => unawaited(c.retryDisable()),
                  child: Text(
                    translate('Retry disabling', 'Повторить отключение'),
                  ),
                ),
              if (c.enabled &&
                  (c.busy || c.phase == AutomaticUpdatePhase.ready))
                TextButton(
                  key: const ValueKey('release-auto-cancel'),
                  style: _compactUpdateAction(context),
                  onPressed: c.requestingInstall
                      ? null
                      : () => unawaited(c.cancel()),
                  child: Text(
                    translate('Cancel prepared update', 'Отменить обновление'),
                  ),
                ),
              if (c.canRetry)
                TextButton(
                  key: const ValueKey('release-auto-retry'),
                  style: _compactUpdateAction(context),
                  onPressed: () => unawaited(c.retry()),
                  child: Text(
                    translate('Retry download', 'Повторить загрузку'),
                  ),
                ),
              if (c.enabled &&
                  c.kind == AutomaticUpdateKind.androidArm64 &&
                  c.phase == AutomaticUpdatePhase.ready)
                OutlinedButton(
                  key: const ValueKey('release-auto-install'),
                  style: _compactUpdateAction(context),
                  onPressed: c.androidReady
                      ? () => unawaited(c.requestAndroidInstall())
                      : null,
                  child: Text(translate('Install', 'Установить')),
                ),
              if (c.androidReady &&
                  c.installResult == AutomaticInstallResult.permissionRequired)
                TextButton(
                  key: const ValueKey('release-auto-install-settings'),
                  style: _compactUpdateAction(context),
                  onPressed: () => unawaited(c.openAndroidInstallSettings()),
                  child: Text(
                    translate(
                      'Open Android settings',
                      'Открыть настройки Android',
                    ),
                  ),
                ),
              if (showFallback &&
                  c.release != null &&
                  c.phase == AutomaticUpdatePhase.failed)
                TextButton(
                  key: const ValueKey('release-auto-fallback'),
                  style: _compactUpdateAction(context),
                  onPressed: () => unawaited(openRelease(c.release!)),
                  child: Text(
                    translate(
                      'View official release',
                      'Открыть официальный релиз',
                    ),
                  ),
                ),
            ],
          ),
        ],
      );
    },
  );
}
