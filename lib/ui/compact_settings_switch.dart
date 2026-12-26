import 'package:flutter/material.dart';
import 'theme.dart';

/// Smaller visual switch, with a full-width tappable row and native semantics.
/// The native switch remains interactive (including keyboard focus and drag).
class CompactSettingsSwitch extends StatelessWidget {
  const CompactSettingsSwitch({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
  });

  final Widget title;
  final bool value;
  final ValueChanged<bool>? onChanged;
  static const double visualScale = .76;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: ListTile(
      enabled: onChanged != null,
      dense: true,
      minTileHeight: PanelSpacing.target(context),
      visualDensity: PanelSpacing.touch(context)
          ? VisualDensity.standard
          : VisualDensity.compact,
      contentPadding: EdgeInsets.zero,
      title: title,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      trailing: Transform.scale(
        scale: visualScale,
        alignment: AlignmentDirectional.centerEnd.resolve(
          Directionality.of(context),
        ),
        // Keep the visual scale separate from the native switch touch area.
        transformHitTests: false,
        child: Switch(
          value: value,
          onChanged: onChanged,
          materialTapTargetSize: PanelSpacing.touch(context)
              ? MaterialTapTargetSize.padded
              : MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    ),
  );
}
