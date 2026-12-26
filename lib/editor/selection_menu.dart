import 'package:flutter/material.dart';

/// Android's OEM PROCESS_TEXT actions (search, translate, sharing, custom
/// paste alternatives) must not compete with Mango's editing controls.
List<ContextMenuButtonItem> documentSelectionItems(
  BuildContext context, List<ContextMenuButtonItem> items,
) {
  if(Theme.of(context).platform!=TargetPlatform.android)return items;
  const allowed={
    ContextMenuButtonType.cut, ContextMenuButtonType.copy,
    ContextMenuButtonType.paste, ContextMenuButtonType.selectAll,
    ContextMenuButtonType.delete,
  };
  return items.where((item)=>allowed.contains(item.type)).toList();
}

Widget documentSelectionToolbar(BuildContext context,EditableTextState state) =>
    AdaptiveTextSelectionToolbar.buttonItems(
      anchors:state.contextMenuAnchors,
      buttonItems:documentSelectionItems(context,state.contextMenuButtonItems),
    );
