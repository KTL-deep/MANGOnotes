import 'package:flutter/material.dart';
import '../library.dart';
import 'icons.dart';
import 'motion.dart';
import 'theme.dart';

/// iOS-style stacked modal sheet for creating a new folder on mobile/Android,
/// with circular close/confirm header buttons and a smooth "Convert to Smart
/// Folder" option matching modern native Notes choreography.
Future<({String name, bool makeSmart})?> showMobileNewFolderSheet({
  required BuildContext context,
  required Library lib,
  bool allowSmart = true,
}) {
  return AppMotion.showStackedSheet<({String name, bool makeSmart})>(
    context: context,
    maxHeightFactor: 0.72,
    builder: (ctx) =>
        _MobileNewFolderSheetBody(lib: lib, allowSmart: allowSmart),
  );
}

class _MobileNewFolderSheetBody extends StatefulWidget {
  final Library lib;
  final bool allowSmart;

  const _MobileNewFolderSheetBody({
    required this.lib,
    required this.allowSmart,
  });

  @override
  State<_MobileNewFolderSheetBody> createState() =>
      _MobileNewFolderSheetBodyState();
}

class _MobileNewFolderSheetBodyState extends State<_MobileNewFolderSheetBody> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _ctrl.text.trim();
    if (name.isEmpty) return;
    AppMotion.hapticSelection();
    Navigator.pop(context, (name: name, makeSmart: false));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final lib = widget.lib;
    final hasName = _ctrl.text.trim().isNotEmpty;
    final dur = AppMotion.duration(context, AppMotion.fast);

    return SingleChildScrollView(
      physics: AppMotion.scrollPhysics(context, alwaysScrollable: false),
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 22),
      child: Column(
        key: const ValueKey('new-folder-dialog'),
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
                  lib.t('New Folder', 'Новая папка'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              AnimatedPressScale(
                haptic: hasName,
                onTap: hasName ? _submit : null,
                child: AnimatedContainer(
                  duration: dur,
                  curve: AppMotion.enterCurve,
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: hasName ? cs.primary : cs.surfaceContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.check_rounded,
                    size: 21,
                    color: hasName
                        ? cs.onPrimary
                        : cs.onSurfaceVariant.withValues(alpha: 0.45),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: PanelSpacing.section),
          Container(
            decoration: BoxDecoration(
              color: cs.surface,
              borderRadius: AppRadii.brLg,
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    autofocus: true,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _submit(),
                    onChanged: (_) => setState(() {}),
                    style: const TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w500,
                    ),
                    decoration: InputDecoration(
                      hintText: lib.t('Folder name', 'Новая папка'),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                AnimatedScale(
                  scale: _ctrl.text.isNotEmpty ? 1.0 : 0.0,
                  duration: dur,
                  curve: AppMotion.enterCurve,
                  child: AnimatedOpacity(
                    opacity: _ctrl.text.isNotEmpty ? 1.0 : 0.0,
                    duration: dur,
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: lib.t('Clear', 'Очистить'),
                      onPressed: () {
                        _ctrl.clear();
                        setState(() {});
                      },
                      icon: Icon(
                        Icons.cancel_rounded,
                        size: 19,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.65),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (widget.allowSmart) ...[
            const SizedBox(height: PanelSpacing.section),
            AnimatedPressScale(
              haptic: true,
              onTap: () => Navigator.pop(context, (
                name: _ctrl.text.trim(),
                makeSmart: true,
              )),
              child: Container(
                key: const ValueKey('new-folder-make-smart'),
                decoration: BoxDecoration(
                  color: cs.surface,
                  borderRadius: AppRadii.brLg,
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.4),
                  ),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 14,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: cs.primary.withValues(alpha: 0.14),
                        borderRadius: AppRadii.brSm,
                      ),
                      child: Icon(
                        AppIcons.smartFolder,
                        size: 20,
                        color: cs.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            lib.t(
                              'Make into Smart Folder',
                              'Преобразовать в смарт-папку',
                            ),
                            style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            lib.t(
                              'Organize using tags and other filters',
                              'Используйте теги и другие фильтры для упорядочения',
                            ),
                            style: TextStyle(
                              fontSize: 12.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 20,
                      color: cs.onSurfaceVariant.withValues(alpha: 0.65),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
