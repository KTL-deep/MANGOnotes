import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/icons.dart';
import 'package:folio/ui/swipeable_note_tile.dart';
import 'package:folio/ui/theme.dart';

const _actions = ['share', 'move', 'delete'];
const _labels = ['Share', 'Move', 'Delete'];
const _icons = [AppIcons.share, AppIcons.move, AppIcons.trash];

Widget _app(
  ThemeData theme,
  ValueNotifier<String?> open, {
  Color? tray,
  bool showShare = true,
  ValueChanged<String>? onAction,
}) => MaterialApp(
  theme: theme,
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: 360,
        height: 64,
        child: SwipeableNoteTile(
          noteId: 'tones',
          enabled: true,
          isPinned: false,
          showShare: showShare,
          activeOpenId: open,
          pinLabel: 'Pin',
          shareLabel: 'Share',
          moveLabel: 'Move',
          deleteLabel: 'Delete',
          backgroundColor: tray,
          onPin: () => onAction?.call('pin'),
          onShare: () => onAction?.call('share'),
          onMove: () => onAction?.call('move'),
          onDelete: () => onAction?.call('delete'),
          child: ColoredBox(
            color: theme.colorScheme.surface,
            child: const Center(child: Text('Note')),
          ),
        ),
      ),
    ),
  ),
);

Finder _button(String action) => find.byKey(ValueKey('swipe-$action-tones'));

Color _fill(WidgetTester tester, String action) {
  final material = find.ancestor(
    of: _button(action),
    matching: find.byWidgetPredicate(
      (w) => w is Material && w.shape is CircleBorder,
    ),
  );
  expect(material, findsOneWidget);
  return tester.widget<Material>(material).color!;
}

Color _foreground(WidgetTester tester, String action, IconData icon) {
  final finder = find.descendant(
    of: _button(action),
    matching: find.byIcon(icon),
  );
  expect(finder, findsOneWidget);
  expect(tester.widget<Icon>(finder).size, 21);
  return tester.widget<Icon>(finder).color!;
}

void _verifyCircle(WidgetTester tester, String action, String label) {
  expect(tester.getSize(_button(action)), const Size(44, 44));
  expect(
    tester.widget<InkWell>(_button(action)).customBorder,
    isA<CircleBorder>(),
  );
  expect(
    find.ancestor(of: _button(action), matching: find.byTooltip(label)),
    findsOneWidget,
  );
  final semantics = find.ancestor(
    of: _button(action),
    matching: find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          w.properties.label == label &&
          w.properties.button == true,
    ),
  );
  expect(semantics, findsOneWidget);
}

void _verifyLeft(
  WidgetTester tester,
  ThemeData theme,
  Color bg, {
  bool showShare = true,
}) {
  final cs = theme.colorScheme;
  final dark = cs.brightness == Brightness.dark;
  final soft = Color.alphaBlend(
    cs.primary.withValues(alpha: dark ? .22 : .14),
    bg,
  );
  final medium = Color.alphaBlend(
    cs.primary.withValues(alpha: dark ? .46 : .34),
    bg,
  );
  final red = dark ? const Color(0xffdf9f96) : const Color(0xffa34b42);
  final expected = [soft, medium, red];
  expect(soft, isNot(medium));
  expect(red, isNot(medium));
  for (var i = 0; i < _actions.length; i++) {
    final action = _actions[i];
    if (action == 'share' && !showShare) {
      expect(_button(action), findsNothing);
      continue;
    }
    final fill = _fill(tester, action);
    final glyph = _foreground(tester, action, _icons[i]);
    expect(fill, expected[i]);
    expect(FolioTheme.contrastRatio(glyph, fill), greaterThanOrEqualTo(3));
    final expectedGlyph =
        action != 'delete' && FolioTheme.contrastRatio(cs.primary, fill) >= 3
        ? cs.primary
        : FolioTheme.contrastingOnColor(fill);
    expect(glyph, expectedGlyph);
    _verifyCircle(tester, action, _labels[i]);
  }
  expect(FolioTheme.contrastRatio(red, bg), greaterThanOrEqualTo(3));
}

void main() {
  for (final dark in [false, true]) {
    for (final accent in [
      ...FolioTheme.accents.map((a) => a.id),
      '#B5228E',
      '#000000',
      '#FFFFFF',
    ]) {
      testWidgets('approved swipe tone colors $accent dark=$dark', (
        tester,
      ) async {
        final open = ValueNotifier<String?>(null);
        addTearDown(open.dispose);
        final theme = FolioTheme.build(dark: dark, accentId: accent);
        final cs = theme.colorScheme;
        await tester.pumpWidget(_app(theme, open));
        await tester.drag(
          find.byType(SwipeableNoteTile),
          const Offset(-100, 0),
        );
        await tester.pumpAndSettle();
        _verifyLeft(tester, theme, cs.surfaceContainerLow);
        open.value = null;
        await tester.pumpAndSettle();
        await tester.drag(find.byType(SwipeableNoteTile), const Offset(65, 0));
        await tester.pumpAndSettle();
        expect(_fill(tester, 'pin'), cs.primary);
        final pinGlyph = _foreground(tester, 'pin', AppIcons.pinned);
        expect(pinGlyph, cs.onPrimary);
        expect(
          FolioTheme.contrastRatio(cs.primary, pinGlyph),
          greaterThanOrEqualTo(4.5),
        );
        _verifyCircle(tester, 'pin', 'Pin');
      });
    }
  }

  testWidgets(
    'an open tray updates live, uses its row color and keeps actions',
    (tester) async {
      final open = ValueNotifier<String?>(null);
      addTearDown(open.dispose);
      final actions = <String>[];
      final light = FolioTheme.build(dark: false, accentId: 'sage');
      final dark = FolioTheme.build(dark: true, accentId: '#B5228E');
      final tile = find.byType(SwipeableNoteTile);
      await tester.pumpWidget(_app(light, open, onAction: actions.add));
      await tester.drag(tile, const Offset(-100, 0));
      await tester.pumpAndSettle();
      final oldFill = _fill(tester, 'move');
      await tester.pumpWidget(
        _app(
          dark,
          open,
          tray: dark.colorScheme.surfaceContainer,
          onAction: actions.add,
        ),
      );
      await tester.pumpAndSettle();
      expect(open.value, 'tones');
      _verifyLeft(tester, dark, dark.colorScheme.surfaceContainer);
      expect(_fill(tester, 'move'), isNot(oldFill));
      await tester.tap(_button('share'));
      await tester.pumpAndSettle();
      expect(actions, ['share']);
      expect(open.value, isNull);
      await tester.drag(tile, const Offset(-100, 0));
      await tester.pumpAndSettle();
      await tester.tap(_button('delete'));
      await tester.pumpAndSettle();
      expect(actions, ['share', 'delete']);
      await tester.pumpWidget(
        _app(dark, open, showShare: false, onAction: actions.add),
      );
      await tester.drag(tile, const Offset(-90, 0));
      await tester.pumpAndSettle();
      _verifyLeft(
        tester,
        dark,
        dark.colorScheme.surfaceContainerLow,
        showShare: false,
      );
      await tester.tap(_button('move'));
      await tester.pumpAndSettle();
      await tester.drag(tile, const Offset(65, 0));
      await tester.pumpAndSettle();
      await tester.tap(_button('pin'));
      await tester.pumpAndSettle();
      expect(actions, ['share', 'delete', 'move', 'pin']);
    },
  );
}
