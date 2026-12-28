import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/editor/focus_toolbar.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/quick_note_window.dart';
import 'package:folio/ui/theme.dart';

import 'editor_cross_block_selection_test.dart' show fieldFor, paragraph;

class _QuickLibrary extends Library {
  _QuickLibrary() {
    language = 'en';
    autoCorrect = false;
    quickNoteAlwaysOnTop = false;
    notes.add(quick);
  }
  final quick = Note(
    id: 'quick-toolbar-fixture',
    title: 'Quick note',
    blocks: [paragraph('body', 'A synthetic paragraph')],
  );
  @override
  Note openOrCreateQuickNote({bool forceNew = false}) => quick;
  @override
  void changed(Note note) => notifyListeners();
  @override
  Future<void> flush() async {}
}

Finder key(String name) => find.byKey(ValueKey(name));
ScrollPosition position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: key('editor-tools-scroll'),
        matching: find.byType(Scrollable),
      ),
    )
    .position;

void main() {
  for (final (width, height, dpr, scale) in [
    (454.0, 501.0, 1.0, 1.0),
    (344.0, 341.0, 1.0, 1.0),
    (303.0, 335.0, 1.5, 1.25),
    (454.0, 501.0, 2.0, 1.5),
  ]) {
    testWidgets(
      'Real floating Quick Note formatter at $width x $height, DPI $dpr text $scale',
      (tester) async {
        tester.view.devicePixelRatio = dpr;
        tester.view.physicalSize = Size(width * dpr, height * dpr);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final lib = _QuickLibrary();
        if (width < 340) lib.language = 'ru';
        addTearDown(lib.dispose);
        await tester.pumpWidget(QuickNoteApp(lib: lib));
        await tester.pumpAndSettle();
        final header = tester.getRect(key('quick-note-header'));
        for (final id in [
          'qn-new-btn',
          'qn-capture-btn',
          'qn-paste-file-btn',
          'qn-topmost-btn',
          'qn-open-main-btn',
          'qn-hide-btn',
        ]) {
          final bounds = tester.getRect(key(id));
          expect(bounds.left, greaterThanOrEqualTo(header.left));
          expect(bounds.right, lessThanOrEqualTo(header.right));
        }
        expect(tester.takeException(), isNull);
        final formatter = tester.widget<FocusToolbar>(
          find.byType(FocusToolbar),
        );
        final bar = tester.getRect(key('editor-toolbar'));
        expect(formatter.compact, true);
        expect(bar.height, inInclusiveRange(31, 38));
        expect(bar.left, greaterThanOrEqualTo(0));
        expect(bar.right, lessThanOrEqualTo(width + .01));
        expect(
          tester.getSize(key('focus-bold')).width,
          inInclusiveRange(22, 28),
        );
        final boldIcon = tester.widget<Icon>(
          find
              .descendant(of: key('focus-bold'), matching: find.byType(Icon))
              .first,
        );
        expect(boldIcon.size, inInclusiveRange(15, 17));
        final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
        final field = fieldFor(editor, lib.quick.blocks.first);
        final c = editor.controller(lib.quick.blocks.first);
        await tester.tap(field);
        c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length);
        await tester.pumpAndSettle();
        await tester.tap(key('focus-bold'));
        await tester.pumpAndSettle();
        expect(lib.quick.blocks.first['marks'], [
          {'a': 0, 'b': c.text.length, 's': 'bold'},
        ]);
        // Paragraph style is always pinned, even when the remaining row scrolls.
        final pinned = tester.getRect(key('focus-format'));
        expect(pinned.left, greaterThanOrEqualTo(bar.left));
        if (width >= 454) {
          expect(position(tester).maxScrollExtent, lessThanOrEqualTo(.01));
        } else {
          expect(position(tester).maxScrollExtent, greaterThan(0));
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(
            location: tester.getCenter(key('editor-tools-scroll')),
          );
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: tester.getCenter(key('editor-tools-scroll')),
              scrollDelta: const Offset(0, 1000),
              kind: PointerDeviceKind.mouse,
            ),
          );
          await tester.pumpAndSettle();
          await mouse.removePointer();
          expect(
            position(tester).pixels,
            closeTo(position(tester).maxScrollExtent, .01),
          );
        }
        expect(tester.getRect(key('focus-format')), pinned);
        expect(key('focus-edit-commands').hitTestable(), findsOneWidget);
        for (final tool in formatter.tools.reversed) {
          final target = key(tool.id);
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          expect(
            target.hitTestable(),
            findsOneWidget,
            reason: '${tool.id} not reachable',
          );
        }
        await tester.tap(key('focus-format'));
        await tester.pumpAndSettle();
        final menu = key('bottom-up-format-menu');
        expect(menu, findsOneWidget);
        expect(tester.getRect(menu).right, lessThanOrEqualTo(width));
        expect(tester.getRect(menu).bottom, lessThanOrEqualTo(bar.top));
        final h = key('focus-style-heading');
        await tester.ensureVisible(h);
        await tester.tap(h);
        await tester.pumpAndSettle();
        expect(
          (lib.quick.blocks.first['marks'] as List).any(
            (m) => m['s'] == 'heading',
          ),
          true,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  }

  testWidgets(
    'Main and Android note editor keep existing toolbar sizes',
    (tester) async {
      final lib = _QuickLibrary();
      addTearDown(lib.dispose);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: FolioTheme.build(dark: false, accentId: lib.accent),
          home: Scaffold(
            body: NoteEditor(note: lib.quick, lib: lib, changed: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<FocusToolbar>(find.byType(FocusToolbar)).compact,
        false,
      );
      expect(tester.getSize(key('editor-toolbar')).height, 52);
      expect(tester.getSize(key('focus-bold')).width, 44);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
