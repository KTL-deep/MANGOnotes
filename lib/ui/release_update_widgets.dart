import 'dart:async';

import 'package:flutter/material.dart';
import '../data/release_update_checker.dart';

typedef UpdateTranslate = String Function(String, String);
typedef OpenOfficialRelease = Future<void> Function(OfficialRelease);

/// One compact, nonmodal notice, with no background installer or download.
class ReleaseUpdateNotice extends StatelessWidget {
  const ReleaseUpdateNotice({
    super.key,
    required this.checker,
    required this.translate,
    required this.openRelease,
  });
  final ReleaseUpdateChecker checker;
  final UpdateTranslate translate;
  final OpenOfficialRelease openRelease;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: checker,
    builder: (context, _) {
      final release = checker.notice;
      if (release == null) return const SizedBox.shrink();
      final cs = Theme.of(context).colorScheme;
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
              translate(
                'Mango ${release.version} is available',
                'Доступно обновление Mango ${release.version}',
              ),
              style: Theme.of(context).textTheme.bodySmall,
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
  });
  final ReleaseUpdateChecker checker;
  final UpdateTranslate translate;
  final OpenOfficialRelease openRelease;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: checker,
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
            child: SwitchListTile(
              key: const ValueKey('release-update-automatic'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                translate(
                  'Automatically check for updates',
                  'Автоматически проверять обновления',
                ),
              ),
              value: checker.automatic,
              onChanged: checker.initialized && !checker.savingPreference
                  ? (value) => unawaited(checker.setAutomatic(value))
                  : null,
            ),
          ),
          OutlinedButton.icon(
            key: const ValueKey('release-update-check'),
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
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (release != null)
            TextButton(
              key: const ValueKey('release-update-manual-open'),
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
