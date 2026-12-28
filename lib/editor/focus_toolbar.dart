import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/motion.dart';

class FocusTool {
  final String id;
  final String label;
  final IconData icon;
  final VoidCallback? invoke;
  final bool? selected;
  final String? glyph;
  final Color? tint;
  final List<FocusTool> choices;

  const FocusTool(
    this.id,
    this.label,
    this.icon,
    this.invoke, {
    this.selected,
    this.glyph,
    this.tint,
    this.choices = const [],
  });
}

class FocusToolbar extends StatefulWidget {
  final bool phone;
  final bool compact;
  final FocusTool paragraphStyle;
  final GlobalKey<PopupMenuButtonState<FocusTool>> paragraphMenuKey;
  final List<FocusTool> tools;
  final VoidCallback? onBeforeTool;

  const FocusToolbar({
    super.key,
    required this.phone,
    this.compact = false,
    required this.paragraphStyle,
    required this.paragraphMenuKey,
    required this.tools,
    this.onBeforeTool,
  });

  @override
  State<FocusToolbar> createState() => FocusToolbarState();
}

class FocusToolbarState extends State<FocusToolbar> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _paragraphAnchor=GlobalKey();
  bool _phoneMenuOpen=false;

  void showParagraphMenu() {
    if(widget.phone) {
      final anchor=_paragraphAnchor.currentContext;
      if(anchor!=null) _openPhoneMenu(widget.paragraphStyle,anchor);
    } else {
      widget.paragraphMenuKey.currentState?.showButtonMenu();
    }
  }

  Future<void> _openPhoneMenu(FocusTool tool,BuildContext anchorContext) async {
    if(_phoneMenuOpen || !mounted)return;
    final box=anchorContext.findRenderObject();
    final overlay=Navigator.of(context,rootNavigator:true).overlay?.context.findRenderObject();
    if(box is! RenderBox || overlay is! RenderBox || !box.hasSize)return;
    final anchor=overlay.globalToLocal(box.localToGlobal(Offset.zero)) & box.size;
    final screen=overlay.size;
    final safe=MediaQuery.paddingOf(context);
    final width=math.min(widget.compact ? 250.0 : 310.0,screen.width-safe.horizontal-12);
    final left=(anchor.left+(anchor.width-width)/2).clamp(safe.left+6,
        screen.width-safe.right-width-6).toDouble();
    final available=math.max(widget.compact ? 34.0 : 44.0,anchor.top-safe.top-8);
    final motion=AppMotion.duration(context,const Duration(milliseconds:180));
    final cs=Theme.of(context).colorScheme;
    widget.onBeforeTool?.call();
    AppMotion.hapticSelection();
    _phoneMenuOpen=true;
    FocusTool? choice;
    try {
      choice=await showGeneralDialog<FocusTool>(
        context:context,
        barrierLabel:MaterialLocalizations.of(context).modalBarrierDismissLabel,
        barrierDismissible:true,
        barrierColor:Colors.transparent,
        requestFocus:false,
        transitionDuration:motion,
        transitionBuilder:(_,a,b,child)=>child,
        pageBuilder:(ctx,animation,_) {
          final curved=CurvedAnimation(parent:animation,curve:AppMotion.enterCurve,
              reverseCurve:AppMotion.exitCurve);
          Widget menu=Material(
            key:const ValueKey('bottom-up-format-menu'),
            elevation:8,color:cs.surfaceContainer,
            borderRadius:BorderRadius.circular(14),
            clipBehavior:Clip.antiAlias,
            child:ConstrainedBox(
              constraints:BoxConstraints(maxHeight:available),
              child:ListView(
                primary:false,shrinkWrap:true,padding:EdgeInsets.symmetric(vertical:widget.compact ? 3 : 6),
                children:[
                  for(final item in tool.choices)
                    TextFieldTapRegion(child:InkWell(
                      key:ValueKey(item.id),
                      onTap:item.invoke==null?null:()=>Navigator.pop(ctx,item),
                      child:ConstrainedBox(
                        constraints:BoxConstraints(minHeight:widget.compact ? 34 : 48),
                        child:Padding(padding:EdgeInsets.symmetric(horizontal:widget.compact ? 10 : 14,vertical:widget.compact ? 3 : 5),
                          child:Row(children:[
                            Icon(item.icon,size:widget.compact ? 15 : 18,color:item.tint??cs.onSurfaceVariant),
                            SizedBox(width:widget.compact ? 6 : 10),
                            Expanded(child:Text(item.label)),
                            if(item.selected==true)...[
                              const SizedBox(width:8),Icon(Icons.check_rounded,size:18,color:cs.primary),
                            ],
                          ])),
                      ),
                    )),
                ],
              ),
            ),
          );
          if(motion!=Duration.zero) menu=FadeTransition(opacity:curved,
            child:SlideTransition(
              key:const ValueKey('format-menu-slide-up'),
              position:Tween<Offset>(begin:const Offset(0,.15),end:Offset.zero).animate(curved),
              child:menu,
            ));
          return Stack(children:[
            Positioned(left:left,bottom:screen.height-anchor.top+4,width:width,child:menu),
          ]);
        },
      );
    } finally { _phoneMenuOpen=false; }
    if(mounted && choice!=null) {
      widget.onBeforeTool?.call();
      choice.invoke?.call();
    }
  }


  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// A regular vertical mouse wheel also moves this horizontal strip.
  void _scrollWithWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scroll.hasClients) return;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return;
    }
    final movement = event.scrollDelta.dx != 0
        ? event.scrollDelta.dx
        : event.scrollDelta.dy;
    final position = _scroll.position;
    final delta = position.axisDirection == AxisDirection.left
        ? -movement
        : movement;
    if (delta == 0 ||
        (delta < 0 && position.pixels <= position.minScrollExtent) ||
        (delta > 0 && position.pixels >= position.maxScrollExtent)) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (signal) {
      if (!_scroll.hasClients) return;
      position.pointerScroll(delta);
      signal.respond(allowPlatformDefault: false);
    });
  }

  Widget _button(
    FocusTool tool,
    double slot,
    double iconSize,
    Color selectedFill,
  ) {
    final cs = Theme.of(context).colorScheme;
    final selected = tool.selected == true;
    Widget glyph = tool.glyph == null
        ? Icon(tool.icon, size: iconSize)
        : Text(
            tool.glyph!,
            textScaler: TextScaler.noScaling,
            style: TextStyle(fontSize: widget.compact ? iconSize : 18, fontWeight: FontWeight.w600),
          );
    if (widget.compact && tool.glyph != null) {
      glyph = SizedBox.square(
        dimension: slot - 4,
        child: FittedBox(fit: BoxFit.scaleDown, child: glyph),
      );
    }
    if (tool.choices.isEmpty) {
      return SizedBox.square(
        dimension: slot,
        child: IconButton(
          key: ValueKey(tool.id),
          tooltip: tool.label,
          onPressed: tool.invoke==null?null:() {
            widget.onBeforeTool?.call();
            tool.invoke?.call();
          },
          isSelected: tool.selected,
          icon: glyph,
          style: IconButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: cs.onSurface,
            backgroundColor: selected ? selectedFill : null,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
      );
    }

    final itemHeight = widget.compact ? 34.0 : 44.0;
    final insets = MediaQuery.viewInsetsOf(context);
    final safe = MediaQuery.paddingOf(context);
    final maxMenuHeight = math.max(
      itemHeight,
      MediaQuery.sizeOf(context).height - insets.bottom - safe.vertical - 100,
    );
    final menuHeight = math.min(
      maxMenuHeight,
      tool.choices.length * itemHeight + 16,
    );
    final isStyle = identical(tool, widget.paragraphStyle);
    if(widget.phone) {
      return KeyedSubtree(
        key:ValueKey(tool.id),
        child:Builder(builder:(anchorContext)=>Tooltip(
          message:tool.label,
          child:InkWell(
            key:isStyle?_paragraphAnchor:null,
            borderRadius:BorderRadius.circular(10),
            onTap:()=>_openPhoneMenu(tool,anchorContext),
            child:Semantics(button:true,selected:selected,child:Container(
              width:slot,height:slot,alignment:Alignment.center,
              decoration:BoxDecoration(color:selected?selectedFill:null,
                borderRadius:BorderRadius.circular(10)),
              child:glyph,
            )),
          ),
        )),
      );
    }
    return KeyedSubtree(
      key: ValueKey(tool.id),
      child: PopupMenuButton<FocusTool>(
        key: isStyle ? widget.paragraphMenuKey : null,
        tooltip: tool.label,
        // Stay in the editor: a menu click must not hide the IME or replace its selection.
        requestFocus: false,
        position: widget.phone
            ? PopupMenuPosition.over
            : PopupMenuPosition.under,
        offset: widget.phone ? Offset(0, -menuHeight - 4) : Offset.zero,
        constraints: BoxConstraints(
          minWidth: widget.compact ? 210 : 235,
          maxWidth: widget.compact ? 250 : 310,
          maxHeight: maxMenuHeight,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        onOpened: () {
          widget.onBeforeTool?.call();
          AppMotion.hapticSelection();
        },
        onSelected: (choice) {
          if (mounted) choice.invoke?.call();
        },
        itemBuilder: (_) => [
          for (final choice in tool.choices)
            PopupMenuItem<FocusTool>(
              key: ValueKey(choice.id),
              value: choice,
              height: itemHeight,
              enabled: choice.invoke != null,
              child: TextFieldTapRegion(
                child: Row(
                  children: [
                    Icon(
                      choice.icon,
                      size: widget.compact ? 15 : 18,
                      color: choice.tint ?? cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Text(choice.label)),
                    if (choice.selected == true) ...[
                      const SizedBox(width: 8),
                      Icon(Icons.check_rounded, size: 18, color: cs.primary),
                    ],
                  ],
                ),
              ),
            ),
        ],
        child: Semantics(
          button: true,
          selected: selected,
          child: Container(
            width: slot,
            height: slot,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? selectedFill : null,
              borderRadius: BorderRadius.circular(10),
            ),
            child: glyph,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.compact) return _buildBar(context);
    // Use real available width, not screen width: the Windows floating
    // window can be resized, snapped, or moved to a higher-DPI display.
    return LayoutBuilder(builder: (context, constraints) =>
        _buildBar(context, compactWidth: constraints.maxWidth));
  }

  Widget _buildBar(BuildContext context, {double? compactWidth}) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final phone = widget.phone;
    final compact = compactWidth != null;
    final inset = compact ? 4.0 : phone
        ? (MediaQuery.sizeOf(context).width < 340 ? 1.0 : 7.0)
        : 14.0;
    final horizontalPadding = compact ? 2.0 : 4.0;
    // Include both one-pixel borders in the actual inner width. At normal
    // 454dp client width 20 tools fit; narrower windows scroll all remaining
    // tools rather than shrinking pointer targets below 22dp or wrapping.
    final slot = compact
        ? ((compactWidth - 2 * inset - 2 * horizontalPadding - 2) /
              (widget.tools.length + 1)).clamp(22.0, 28.0)
        : phone ? 44.0 : 38.0;
    final iconSize = compact ? (slot * .66).clamp(15.0, 17.0)
        : phone ? 20.0 : 19.0;
    final height = compact ? slot + 10 : phone ? 52.0 : 46.0;
    final selectedFill = cs.primary.withValues(alpha: dark ? .21 : .17);
    final keyboard = phone && MediaQuery.viewInsetsOf(context).bottom > 40;
    final scrollBehavior = ScrollConfiguration.of(context);
    return TextFieldTapRegion(
      child: FocusScope(
        canRequestFocus: false,
        descendantsAreFocusable: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(inset, compact ? 2 : 4, inset, compact ? 3 : keyboard ? 4 : 8),
          child: Align(
            alignment: Alignment.center,
            heightFactor: 1,
            child: Container(
              key: const ValueKey('editor-toolbar'),
              height: height,
              padding: EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: 2),
              decoration: BoxDecoration(
                color: dark ? cs.surfaceContainer : cs.surface,
                borderRadius: BorderRadius.circular(compact ? 10 : 16),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: .75),
                ),
              ),
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: _scrollWithWheel,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _button(
                      widget.paragraphStyle,
                      slot,
                      iconSize,
                      selectedFill,
                    ),
                    Flexible(
                      child: RawScrollbar(
                        controller: _scroll,
                        thumbVisibility: true,
                        interactive: !phone,
                        scrollbarOrientation: ScrollbarOrientation.bottom,
                        radius: const Radius.circular(2),
                        thickness: 2,
                        thumbColor: cs.onSurfaceVariant.withValues(alpha: .52),
                        child: ScrollConfiguration(
                          behavior: scrollBehavior.copyWith(
                            scrollbars: false,
                            dragDevices: {
                              ...scrollBehavior.dragDevices,
                              PointerDeviceKind.mouse,
                            },
                          ),
                          child: SingleChildScrollView(
                            key: const ValueKey('editor-tools-scroll'),
                            controller: _scroll,
                            primary: false,
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.only(bottom: 3),
                            physics: AppMotion.scrollPhysics(
                              context,
                              alwaysScrollable: false,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final tool in widget.tools)
                                  _button(tool, slot, iconSize, selectedFill),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
