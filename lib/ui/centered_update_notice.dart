import 'package:flutter/material.dart';
import '../data/automatic_update_controller.dart';
import '../data/release_update_checker.dart';

/// Session-only notification. All release/install actions are delegated to the
/// existing host paths; no installer, URLs or settings are supplied by notes.
class CenteredUpdateNotice extends StatefulWidget {
  const CenteredUpdateNotice({
    super.key,
    required this.release,
    required this.t,
    required this.onLater,
    required this.onUpdate,
    this.automatic,
  });
  final OfficialRelease release;
  final String Function(String, String) t;
  final AutomaticUpdateController? automatic;
  final VoidCallback onLater;
  final Future<bool> Function() onUpdate;
  @override
  State<CenteredUpdateNotice> createState() => _CenteredUpdateNoticeState();
}

class _CenteredUpdateNoticeState extends State<CenteredUpdateNotice> {
  bool expanded = false, requesting = false;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), cs = Theme.of(context).colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final t = widget.t;
    final automatic = widget.automatic;
    final updateBody = ListenableBuilder(
      listenable: automatic ?? const _NoUpdates(),
      builder: (context, _) {
        final applies =
            automatic != null &&
            automatic.enabled &&
            automatic.release?.version.compareTo(widget.release.version) == 0;
        final busy = applies && automatic.busy;
        final phase =
            applies ||
                (automatic?.manualOnly == true &&
                    automatic?.phase == AutomaticUpdatePhase.failed)
            ? automatic!.phase
            : AutomaticUpdatePhase.idle;
        final lines = widget.release.notes;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: .14),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  Icons.system_update_alt_rounded,
                  color: cs.primary,
                  size: 24,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              t('Update available', 'Доступно обновление'),
              style: theme.textTheme.titleLarge?.copyWith(
                fontSize: 22,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: cs.primary.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    'v${widget.release.version}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: cs.primary,
                    ),
                  ),
                ),
                Text(
                  t('New Mango version', 'Новая версия Mango'),
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ),
            const SizedBox(height: 18),
            Container(
              decoration: BoxDecoration(
                color: dark ? const Color(0xff303135) : cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(14),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: lines.length > 3 || lines.any((l) => l.length > 85)
                        ? () => setState(() => expanded = !expanded)
                        : null,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            t("What's new", 'Что нового'),
                            style: theme.textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (lines.length > 3 || lines.any((l) => l.length > 85))
                          Icon(
                            expanded ? Icons.expand_less : Icons.expand_more,
                            size: 20,
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (lines.isEmpty)
                    Text(
                      t(
                        'A new stable version is available.',
                        'Доступна новая стабильная версия.',
                      ),
                      style: theme.textTheme.bodySmall,
                    )
                  else
                    for (final line in lines.take(expanded ? lines.length : 3))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('• ', style: TextStyle(color: cs.primary)),
                            Expanded(
                              child: Text(
                                line,
                                maxLines: expanded ? null : 2,
                                overflow: expanded
                                    ? TextOverflow.visible
                                    : TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                ],
              ),
            ),
            if (busy) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: automatic.progress),
              const SizedBox(height: 4),
              Text(
                phase == AutomaticUpdatePhase.verifying
                    ? t('Verifying update…', 'Проверка обновления…')
                    : t('Downloading…', 'Скачивание…'),
              ),
            ] else if (phase == AutomaticUpdatePhase.ready &&
                automatic!.kind != AutomaticUpdateKind.androidArm64)
              Text(
                t(
                  'Verified update will be installed when Mango closes normally.',
                  'Проверенное обновление установится при обычном выходе из Mango.',
                ),
                style: theme.textTheme.bodySmall,
              ),
            if (phase == AutomaticUpdatePhase.failed)
              Text(
                t(
                  'Update preparation failed. Open the official release.',
                  'Не удалось подготовить обновление. Откройте официальный релиз.',
                ),
                style: TextStyle(color: cs.error),
              ),
            if (automatic?.androidReady == true &&
                automatic?.installResult ==
                    AutomaticInstallResult.permissionRequired) ...[
              Text(
                t(
                  'Android requires permission to install this app.',
                  'Android требует разрешение на установку приложения.',
                ),
              ),
              TextButton(
                onPressed: () => automatic!.openAndroidInstallSettings(),
                child: Text(
                  t('Open Android settings', 'Открыть настройки Android'),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 6,
              children: [
                TextButton(
                  key: const ValueKey('release-update-dismiss'),
                  onPressed: () {
                    widget.onLater();
                    Navigator.pop(context, false);
                  },
                  child: Text(t('Later', 'Позже')),
                ),
                FilledButton(
                  key: const ValueKey('release-update-open'),
                  onPressed:
                      busy ||
                          requesting ||
                          automatic?.savingPreference == true ||
                          (automatic?.manualOnly == true &&
                              !automatic!.initialized)
                      ? null
                      : () async {
                          setState(() => requesting = true);
                          try {
                            final close = await widget.onUpdate();
                            if (mounted && close) Navigator.pop(context, true);
                          } finally {
                            if (mounted) setState(() => requesting = false);
                          }
                        },
                  child: Text(
                    phase == AutomaticUpdatePhase.ready &&
                            automatic?.kind == AutomaticUpdateKind.androidArm64
                        ? t('Install', 'Установить')
                        : phase == AutomaticUpdatePhase.ready
                        ? t('Done', 'Готово')
                        : t('Update', 'Обновить'),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
    return PopScope<bool>(
      onPopInvokedWithResult: (didPop, result) {
        if (didPop && result != true) widget.onLater();
      },
      child: Dialog(
        key: const ValueKey('release-update-notice'),
        backgroundColor: dark ? const Color(0xff27282b) : cs.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(
            color: dark ? const Color(0xff414245) : cs.outlineVariant,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: updateBody,
          ),
        ),
      ),
    );
  }
}

class _NoUpdates implements Listenable {
  const _NoUpdates();
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}
