import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show PointerScrollEvent;

import 'package:folio/platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/editor.dart';
import 'package:folio/editor/note_find_bar.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/theme.dart';
import 'package:folio/ui/mango_outline.dart';

/// No disk, network or platform data: exercise the real app and editor with
/// an isolated in-memory note and explicitly stub preference persistence.
class _Fixture extends Library {
  _Fixture({bool dark = false}) {
    language = 'ru';
    theme = dark ? 'dark' : 'light';
    defaultGroupBy = 'none';
    autoCorrect = false;
    folders.add(Folder(id: 'work', name: 'Работа'));
    notes.add(
      Note(
        id: 'sample',
        folder: 'work',
        title: 'Идеи для проекта',
        tags: '#проект',
        blocks: [
          {
            'id': 'heading',
            'type': 'text',
            'text': 'Заголовок',
            'marks': [
              {'a': 0, 'b': 9, 's': 'heading'},
            ],
          },
          {
            'id': 'body',
            'type': 'text',
            'text': 'Проверка #текст',
            'marks': <dynamic>[],
          },
        ],
      ),
    );
  }
  @override
  void changed(Note note) => notifyListeners();

  @override
  Future<void> preference(String key, String value) async {
    if (key == 'showFolders') showFolders = value == 'true';
    if (key == 'showGlobalTags') showGlobalTags = value != 'false';
    if (key == 'showOutline') showOutline = value == 'true';
    if (key == 'sidebarWidth') sidebarWidth = double.parse(value);
    if (key == 'listWidth') listWidth = double.parse(value);
    if (key == 'outlineWidth') outlineWidth = double.parse(value);
    if (key == 'tagMatchMode') tagMatchMode = value;
    if (key == 'compactNoteList') compactNoteList = value == 'true';
    if (key == 'typographicReplacements')
      typographicReplacements = value == 'true';
    notifyListeners();
  }
}

Finder _k(String name) => find.byKey(ValueKey(name));
Finder appLogo() => find.byWidgetPredicate(
  (widget) => widget is CustomPaint && widget.painter is MangoOutlinePainter,
);

Future<_Fixture> _open(
  WidgetTester tester,
  Size size, {
  bool dark = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final lib = _Fixture(dark: dark);
  addTearDown(lib.dispose);
  await tester.pumpWidget(app.Folio(lib: lib));
  await tester.pumpAndSettle();
  return lib;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  for (final phone in [false, true]) {
    testWidgets('inspector opens a backlink on desktop and phone ($phone)', (
      tester,
    ) async {
      final lib = await _open(
        tester,
        phone ? const Size(390, 844) : const Size(1280, 800),
      );
      final source = Note(
        id: 'backlink-source',
        folder: 'work',
        title: 'Заметка с упоминанием',
        blocks: [
          {
            'id': 'reference',
            'type': 'link',
            'noteId': 'sample',
            'display': 'card',
          },
          {'id': 'source-text', 'type': 'text', 'text': 'Текст источника'},
        ],
      );
      lib.notes.add(source);
      lib.changed(source);
      await tester.pumpAndSettle();
      if (phone) await _tap(tester, find.text('Все заметки').first);
      await _tap(tester, _k('swipe-sample'));
      if (phone) {
        await _tap(tester, _k('note-more-menu'));
        await _tap(tester, find.text('Структура и теги'));
      } else {
        await _tap(tester, _k('inspector-toggle'));
      }
      final backlink = _k('inspector-backlink-backlink-source');
      await tester.ensureVisible(backlink);
      expect(find.text('Обратные ссылки'), findsOneWidget);
      await _tap(tester, backlink);
      expect(
        tester.widget<NoteEditor>(find.byType(NoteEditor)).note,
        same(source),
      );
      if (phone) expect(_k('focus-inspector'), findsNothing);
    });
  }

  for (final phone in [false, true]) {
    testWidgets('contextual backlinks reveal the exact rich-text occurrence and return: phone=$phone', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = phone ? 1.5 : 1.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final lib = await _open(tester, phone ? const Size(320, 844) : const Size(1280, 800));
      final target = lib.notes.first;
      final paragraph = '${List.filled(25, 'Длинный абзац текста.\n').join()}Первое упоминание, затем второе упоминание.';
      final first = paragraph.indexOf('Первое упоминание');
      final second = paragraph.indexOf('второе упоминание');
      final block = <String, dynamic>{'id':'long-link','type':'text','text':paragraph,'marks':[
        {'a':first,'b':first+17,'s':'note:sample'},
        {'a':second,'b':second+17,'s':'note:sample#heading'},
        {'a':second,'b':second+6,'s':'bold'},
      ]};
      final heading = <String,dynamic>{'id':'folded','type':'text','text':'Скрытый раздел','collapsed':true,'marks':[
        {'a':0,'b':14,'s':'heading'},
      ]};
      final source = Note(id:'context-source',title:'Источник',folder:'work',blocks:[
        heading, block,
        {'id':'third-link','type':'check','text':'Третий пункт','marks':[{'a':0,'b':12,'s':'note:sample'}]},
        {'id':'card-link','type':'link','noteId':'sample','display':'card','title':'Карточка ссылки'},
      ]);
      target.blocks.add({'id':'reverse','type':'text','text':'Цикл','marks':[{'a':0,'b':4,'s':'note:context-source'}]});
      lib.notes.addAll([source, Note(id:'secret-backlink',title:'PRIVATE TITLE',locked:true,blocks:[block])]);
      lib.unlocked.add('secret-backlink');
      lib.changed(source);
      await tester.pumpAndSettle();
      if (phone) await _tap(tester, find.text('Все заметки').first);
      await _tap(tester, _k('swipe-sample'));
      Future<void> inspector() async {
        if (phone) {
          await _tap(tester,_k('note-more-menu'));
          await _tap(tester,find.text('Структура и теги'));
        } else if (_k('focus-inspector').evaluate().isEmpty) {
          await _tap(tester,_k('inspector-toggle'));
        }
      }
      await inspector();
      final hit = _k('inspector-backlink-context-source-1');
      await tester.ensureVisible(hit);
      await tester.pumpAndSettle();
      expect(find.text('Источник · 4'),findsOneWidget);
      expect(find.textContaining('PRIVATE TITLE'),findsNothing);
      final snippet = tester.widget<Text>(find.descendant(of:hit,matching:find.byType(Text)));
      expect(snippet.textSpan!.toPlainText(),contains('второе упоминание'));
      expect(_k('inspector-backlink-context-source-3'),findsNothing);
      await _tap(tester,hit);
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      expect(editor.widget.note,source);
      expect(heading['collapsed'],false);
      expect(editor.controller(block).findHighlights,[(start:second,end:second+17)]);
      final field=find.byWidgetPredicate((w)=>w is TextField&&w.controller==editor.controller(block));
      final editable = tester.state<EditableTextState>(find.descendant(of:field,matching:find.byType(EditableText)));
      final render=editable.renderEditable;
      final rect=render.getLocalRectForCaret(TextPosition(offset:second));
      final caret=render.localToGlobal(rect.center);
      expect(caret.dy,inInclusiveRange(60,phone?800:760));
      expect(editable.widget.focusNode.hasFocus,false);
      if (phone) {
        await _tap(tester,find.byTooltip('Назад'));
      } else {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pumpAndSettle();
      }
      expect(tester.widget<NoteEditor>(find.byType(NoteEditor)).note,target);
      await inspector();
      final more=_k('inspector-backlink-more-context-source');
      final inspectorScroll = find.descendant(of: _k('focus-inspector'), matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(more, 180, scrollable: inspectorScroll);
      await tester.pumpAndSettle();
      await _tap(tester,more);
      final card=_k('inspector-backlink-context-source-3');
      await tester.scrollUntilVisible(card, 150, scrollable: inspectorScroll);
      await tester.pumpAndSettle();
      await _tap(tester,card);
      expect(tester.widget<NoteEditor>(find.byType(NoteEditor)).note,source);
      expect(tester.takeException(),isNull);
    });
  }

  for (final phone in [false, true]) {
    testWidgets(
      'Ordinary typing has no word chips but tag and link completion remain '
      '(phone: $phone)',
      (tester) async {
        final lib = await _open(
          tester,
          phone ? const Size(390, 844) : const Size(1280, 800),
        );
        final note = lib.notes.single;
        lib.customDictionary.add('Капитан');
        note.blocks.add({
          'id': 'word-prediction-fixture',
          'type': 'text',
          'text': 'Капитализация',
          'marks': <dynamic>[],
        });
        lib.notes.add(
          Note(
            id: 'word-completion-target',
            folder: 'work',
            title: 'Системный обзор',
          ),
        );
        lib.changed(note);
        await tester.pumpAndSettle();
        if (phone) await _tap(tester, find.text('Все заметки').first);
        await _tap(tester, _k('swipe-sample'));

        final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
        final body = editor.controller(
          note.blocks.singleWhere((b) => b['id'] == 'body'),
        );
        final input = find.byWidgetPredicate(
          (w) => w is TextField && w.controller == body,
        );
        await tester.enterText(input, 'Кап');
        await tester.pumpAndSettle();
        expect(find.widgetWithText(ActionChip, 'Капитализация'), findsNothing);
        expect(find.widgetWithText(ActionChip, 'Капитан'), findsNothing);
        expect(body.text, 'Кап');

        // Compose through the real TextField without interrupting the IME.
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'かな',
            selection: TextSelection.collapsed(offset: 2),
            composing: TextRange(start: 0, end: 2),
          ),
        );
        await tester.pumpAndSettle();
        expect(body.text, 'かな');
        expect(body.value.composing, const TextRange(start: 0, end: 2));

        await tester.enterText(input, '#про');
        await tester.pumpAndSettle();
        final tag = _k('inline-tag-suggest-#проект');
        expect(tag, findsOneWidget);
        await _tap(tester, tag);
        expect(body.text, isEmpty);
        expect(note.tags, '#проект');

        await tester.enterText(input, '>>Сист');
        await tester.pumpAndSettle();
        final link = _k('link-suggest-word-completion-target');
        expect(link, findsOneWidget);
        await _tap(tester, link);
        expect(body.text, 'Системный обзор ');
        expect(
          body.marks.any(
            (m) => (m['s'] as String).startsWith('note:word-completion-target'),
          ),
          isTrue,
        );
      },
      variant: TargetPlatformVariant.only(
        phone ? TargetPlatform.android : TargetPlatform.windows,
      ),
    );
  }

  testWidgets('Header hides history arrows but Alt navigation still works', (
    tester,
  ) async {
    final lib = await _open(tester, const Size(1280, 800));
    lib.notes.add(
      Note(id: 'history-target', folder: 'work', title: 'Вторая запись'),
    );
    lib.changed(lib.notes.last);
    await tester.pumpAndSettle();
    expect(appLogo(), findsOneWidget);
    expect(_k('nav-back'), findsNothing);
    expect(_k('nav-forward'), findsNothing);
    expect(_k('folder-sidebar-toggle'), findsOneWidget);
    await _tap(tester, _k('swipe-sample'));
    await _tap(tester, _k('swipe-history-target'));
    NoteEditorState openEditor() =>
        tester.state<NoteEditorState>(find.byType(NoteEditor));
    Future<void> history(LogicalKeyboardKey direction) async {
      final focus = openEditor().titleFocus;
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(focus.hasPrimaryFocus, isTrue);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      try {
        await tester.sendKeyEvent(direction);
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      }
      await tester.pumpAndSettle();
    }

    expect(openEditor().note.id, 'history-target');
    expect(_k('inspector-toggle'), findsOneWidget);
    await history(LogicalKeyboardKey.arrowLeft);
    expect(openEditor().note.id, 'sample');
    await history(LogicalKeyboardKey.arrowRight);
    expect(openEditor().note.id, 'history-target');
  });

  ScrollController documentScroll(WidgetTester tester) {
    final scroll = find
        .descendant(
          of: find.byType(NoteEditor),
          matching: find.byWidgetPredicate(
            (w) =>
                w is SingleChildScrollView &&
                w.scrollDirection == Axis.vertical &&
                w.controller != null,
          ),
        )
        .first;
    return tester.widget<SingleChildScrollView>(scroll).controller!;
  }

  testWidgets('Concentration preserves the editor, scroll and prior panels', (
    tester,
  ) async {
    final lib = await _open(tester, const Size(1280, 800));
    lib.notes.single.blocks.addAll(
      List.generate(
        40,
        (i) => {
          'id': 'para-$i',
          'type': 'text',
          'text': 'Параграф $i для проверки прокрутки.',
          'marks': <dynamic>[],
        },
      ),
    );
    lib.changed(lib.notes.single);
    await tester.pumpAndSettle();
    final toggle = _k('workspace-focus-mode');
    expect(tester.widget<IconButton>(toggle).onPressed, isNull);
    await _tap(tester, _k('swipe-sample'));
    await _tap(tester, _k('inspector-toggle'));
    final scroll = documentScroll(tester);
    scroll.jumpTo(240);
    await tester.pumpAndSettle();
    final original = tester.state<NoteEditorState>(find.byType(NoteEditor));
    await _tap(tester, _k('folder-sidebar-toggle'));
    expect(_k('focus-inspector'), findsOneWidget);
    expect(_k('focus-library'), findsNothing);
    expect(_k('focus-notes-column'), findsOneWidget);
    await _tap(tester, toggle);
    expect(find.text('Выйти из фокуса'), findsOneWidget);
    expect(_k('folder-sidebar-toggle'), findsNothing);
    expect(_k('focus-inspector'), findsNothing);
    expect(_k('focus-notes-column'), findsNothing);
    expect(_k('focus-export'), findsNothing);
    expect(
      tester.state<NoteEditorState>(find.byType(NoteEditor)),
      same(original),
    );
    expect(scroll.offset, 240);
    // Key events go to the focused control. Do not rely on Windows-only
    // workspace autofocus when this widget suite runs on another host.
    final exitFocus = Focus.of(tester.element(find.text('Выйти из фокуса')));
    exitFocus.requestFocus();
    await tester.pumpAndSettle();
    expect(exitFocus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_k('folder-sidebar-toggle'), findsOneWidget);
    expect(_k('focus-library'), findsNothing);
    expect(_k('focus-notes-column'), findsOneWidget);
    expect(_k('focus-inspector'), findsOneWidget);
    expect(scroll.offset, 240);
    final enterIcon = find.descendant(
      of: toggle,
      matching: find.byIcon(Icons.center_focus_strong_outlined),
    );
    final enterFocus = Focus.of(tester.element(enterIcon));
    enterFocus.requestFocus();
    await tester.pumpAndSettle();
    expect(enterFocus.hasPrimaryFocus, isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f11);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(_k('focus-inspector'), findsNothing);
    await _tap(tester, toggle);
    expect(_k('focus-inspector'), findsOneWidget);
  });

  for (final (label, platform, size) in [
    ('Windows', TargetPlatform.windows, const Size(1280, 800)),
    ('Android hardware keyboard', TargetPlatform.android, const Size(770, 720)),
  ]) {
    testWidgets('Escape exits concentration from real editor focus and after entry on $label', (tester) async {
      final lib = await _open(tester, size);
      if (platform == TargetPlatform.android) {
        await _tap(tester, find.text('Работа').first);
      }
      await _tap(tester, _k('swipe-sample'));
      final toggle = _k('workspace-focus-mode');
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      final body = editor.controller(lib.notes.single.blocks.last);
      final bodyField = find.byWidgetPredicate((w) => w is TextField && w.controller == body);
      final oldNote = editor.note.content();
      final beforeToggle = _k('folder-sidebar-toggle');
      expect(beforeToggle, findsOneWidget);
      await _tap(tester, toggle);
      expect(find.text('Выйти из фокуса'), findsOneWidget);
      // The enter icon disappears when the workspace changes.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(beforeToggle, findsOneWidget);
      await _tap(tester, toggle);
      editor.titleFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(editor.titleFocus.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(beforeToggle, findsOneWidget);
      await _tap(tester, toggle);
      await _tap(tester, bodyField);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(beforeToggle, findsOneWidget);
      expect(editor.note.content(), oldNote);
      expect(tester.state<NoteEditorState>(find.byType(NoteEditor)), same(editor));
      // The window can lose its focused child after a header rebuild or
      // native activation; unhandled Escape still exits the current workspace.
      await _tap(tester, toggle);
      FocusManager.instance.primaryFocus?.unfocus(disposition: UnfocusDisposition.scope);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.ancestors.any((n) => n.debugLabel == 'workspace-shortcuts'), isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(beforeToggle, findsOneWidget);
      // The note-local find panel closes first, then a second Escape exits.
      await _tap(tester, toggle);
      await _tap(tester, bodyField);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.byType(NoteFindBar), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(NoteFindBar), findsNothing);
      expect(find.text('Выйти из фокуса'), findsOneWidget);
      // A route-owned modal has priority; never dismiss the workspace below it.
      final dialog = showDialog<void>(
        context: tester.element(find.byType(NoteEditor)),
        builder: (_) => const AlertDialog(
          key: ValueKey('escape-proof-modal'),
          title: Text('Synthetic modal'),
        ),
      );
      await tester.pumpAndSettle();
      expect(_k('escape-proof-modal'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await dialog;
      expect(_k('escape-proof-modal'), findsNothing);
      expect(find.text('Выйти из фокуса'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(beforeToggle, findsOneWidget);
      // Escape outside concentration must never re-enter it.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(beforeToggle, findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(platform));
  }
  testWidgets('Tablet can hide its one sidebar and return to it', (
    tester,
  ) async {
    await _open(tester, const Size(770, 720));
    await _tap(tester, find.text('Работа').first);
    await _tap(tester, _k('swipe-sample'));
    final toggle = _k('workspace-focus-mode');
    await _tap(tester, _k('folder-sidebar-toggle'));
    expect(find.text('Работа').first.hitTestable(), findsOneWidget);
    await _tap(tester, _k('folder-sidebar-toggle'));
    expect(_k('swipe-sample'), findsOneWidget);
    await _tap(tester, toggle);
    expect(_k('swipe-sample'), findsNothing);
    expect(find.byType(NoteEditor), findsOneWidget);
    await _tap(tester, toggle);
    expect(_k('swipe-sample'), findsOneWidget);
  });

  for (final (label, size) in [
    ('desktop', const Size(1280, 800)),
    ('phone', const Size(390, 844)),
  ]) {
    testWidgets('Compact list retains preview and selection on $label', (
      tester,
    ) async {
      final lib = await _open(tester, size);
      if (label == 'phone') {
        expect(_k('workspace-focus-mode'), findsNothing);
        await _tap(tester, find.text('Работа').first);
      }
      final row = _k('swipe-sample');
      final height = tester.getSize(row).height;
      await _tap(tester, _k('list-more-menu'));
      expect(_k('list-density-standard'),findsNothing);
      expect(_k('list-density-compact'),findsNothing);
      final groupingRoute = _k('note-grouping-dialog');
      expect(_k('list-grouping'), findsNothing);
      expect(groupingRoute, findsOneWidget);
      Navigator.of(tester.element(groupingRoute)).pop();
      await tester.pumpAndSettle();
      expect(lib.compactNoteList,isFalse);
      await lib.preference('compactNoteList','true');
      await tester.pumpAndSettle();
      expect(tester.getSize(row).height,height);
      expect(height,greaterThanOrEqualTo(48));
      expect(find.descendant(of:row,matching:find.byType(Text)),findsAtLeastNWidgets(3));
      await _tap(tester,row);
      expect(find.byType(NoteEditor),findsOneWidget);
      if(label=='phone') await _tap(tester,find.byTooltip('Заметки'));
      await lib.preference('compactNoteList','false');
      await tester.pumpAndSettle();
      expect(tester.getSize(row).height,height);

    });
  }

  testWidgets(
    'Outline marker tracks editor scroll and supports heading jumps',
    (tester) async {
      final lib = await _open(tester, const Size(1280, 720));
      lib.notes.single.blocks.addAll([
        ...List.generate(
          32,
          (i) => {
            'id': 'between-$i',
            'type': 'text',
            'text': 'Первый раздел, абзац $i',
            'marks': <dynamic>[],
          },
        ),
        {
          'id': 'second-heading',
          'type': 'text',
          'text': 'Второй',
          'marks': [
            {'a': 0, 'b': 6, 's': 'heading'},
          ],
        },
        ...List.generate(
          20,
          (i) => {
            'id': 'after-$i',
            'type': 'text',
            'text': 'Второй раздел, абзац $i',
            'marks': <dynamic>[],
          },
        ),
      ]);
      lib.changed(lib.notes.single);
      await tester.pumpAndSettle();
      await _tap(tester, _k('swipe-sample'));
      await _tap(tester, _k('inspector-toggle'));
      final first = _k('inspector-heading-heading');
      final second = _k('inspector-heading-second-heading');
      final marker = _k('inspector-active-section');
      final scroll = documentScroll(tester);
      final state = tester.state<NoteEditorState>(find.byType(NoteEditor));
      // Move the first heading into the reading line before asserting it.
      // At the top, tall titles may leave the line above the first heading.
      scroll.jumpTo(240);
      await tester.pumpAndSettle();
      expect(find.descendant(of: first, matching: marker), findsOneWidget);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.descendant(of: second, matching: marker), findsOneWidget);
      expect(
        tester.state<NoteEditorState>(find.byType(NoteEditor)),
        same(state),
      );
      await _tap(tester, first);
      expect(find.descendant(of: first, matching: marker), findsOneWidget);
      lib.notes.single.locked = true;
      lib.changed(lib.notes.single);
      await tester.pumpAndSettle();
      expect(marker, findsNothing);
      expect(find.text('Второй'), findsNothing);
    },
  );

  testWidgets(
    'Desktop folders and notes have independent full-height scrolling and width',
    (tester) async {
      final lib = await _open(tester, const Size(1280, 800));
      lib.folders.addAll(
        List.generate(30, (i) => Folder(id: 'extra-$i', name: 'Папка $i')),
      );
      lib.notes.addAll(
        List.generate(
          36,
          (i) => Note(
            id: 'item-$i',
            title: 'Отдельная заметка $i',
            folder: 'work',
          ),
        ),
      );
      lib.changed(lib.notes.first);
      await tester.pumpAndSettle();
      final folders = _k('focus-library');
      final notes = _k('focus-notes-column');
      final search = _k('focus-search');
      expect(find.descendant(of: notes, matching: search), findsOneWidget);
      expect(
        find.descendant(of: notes, matching: _k('notes-compose')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: notes, matching: _k('list-more-menu')),
        findsOneWidget,
      );
      expect(tester.getTopLeft(folders).dy, tester.getTopLeft(notes).dy);
      expect(tester.getBottomLeft(folders).dy, tester.getBottomLeft(notes).dy);
      expect(
        tester.getTopLeft(notes).dx,
        greaterThan(tester.getTopRight(folders).dx),
      );
      ScrollPosition vertical(Finder pane) {
        final inner = find
            .descendant(
              of: pane,
              matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              ),
            )
            .first;
        return tester.state<ScrollableState>(inner).position;
      }

      final folderScroll = vertical(folders);
      final notesScroll = vertical(notes);
      folderScroll.jumpTo(500);
      await tester.pumpAndSettle();
      expect(notesScroll.pixels, 0);
      notesScroll.jumpTo(300);
      await tester.pumpAndSettle();
      expect(folderScroll.pixels, 500);
      final folderWidth = tester.getSize(folders).width;
      final notesWidth = tester.getSize(notes).width;
      await tester.drag(_k('sidebar-divider'), const Offset(45, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(folders).width, greaterThan(folderWidth + 18));
      expect(tester.getSize(notes).width, notesWidth);
      final folderWidthAfter = tester.getSize(folders).width;
      await tester.drag(_k('list-divider'), const Offset(45, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(notes).width, greaterThan(notesWidth + 18));
      expect(tester.getSize(folders).width, folderWidthAfter);
      final left = _k('folder-sidebar-toggle');
      await _tap(tester, left);
      expect(folders, findsNothing);
      expect(notes, findsOneWidget);
      expect(notesScroll.pixels, 300);
      await _tap(tester, left);
      expect(folderScroll.pixels, 500);
      await tester.enterText(search, 'Идеи для проекта');
      await tester.pumpAndSettle();
      await _tap(tester, _k('swipe-sample'));
      expect(find.byType(NoteEditor), findsOneWidget);
    },
  );

  testWidgets(
    'Android tablets keep three columns in landscape and portrait',
    (tester) async {
      await _open(tester, const Size(1280, 800), dark: true);
      for (final size in [const Size(1280, 800), const Size(800, 1280)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        final folders = _k('focus-library');
        final notes = _k('focus-notes-column');
        expect(folders, findsOneWidget);
        expect(notes, findsOneWidget);
        expect(_k('focus-bottom-nav'), findsNothing);
        await _tap(tester, _k('swipe-sample'));
        final editor = find.byType(NoteEditor);
        expect(tester.getSize(editor).width, greaterThanOrEqualTo(345));
        expect(_k('editor-tools-scroll'), findsOneWidget);
        expect(_k('focus-inspector'), findsNothing);
        final left = _k('folder-sidebar-toggle');
        await _tap(tester, left);
        expect(notes, findsOneWidget);
        expect(folders, findsNothing);
        await _tap(tester, left);
        expect(folders, findsOneWidget);
      }
      await _tap(tester, _k('inspector-toggle'));
      expect(_k('focus-inspector'), findsOneWidget);
      expect(_k('close-inspector'), findsOneWidget);
      await _tap(tester, _k('close-inspector'));
      tester.view.physicalSize = const Size(700, 1180);
      await tester.pumpAndSettle();
      expect(_k('focus-notes-column'), findsNothing);
      expect(find.byType(NoteEditor), findsOneWidget);
      expect(_k('swipe-sample'), findsOneWidget);
      await _tap(tester, _k('folder-sidebar-toggle'));
      expect(find.text('Работа').first.hitTestable(), findsOneWidget);
      await _tap(tester, _k('folder-sidebar-toggle'));
      expect(_k('swipe-sample'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  for (final wide in [false, true]) {
    testWidgets(
      'Logo stays without a visual wordmark, including settings (wide: $wide)',
      (tester) async {
        await _open(
          tester,
          wide ? const Size(1280, 800) : const Size(390, 844),
        );
        expect(appLogo(), findsOneWidget);
        expect(find.text('MANGOnotes'), findsNothing);
        await _tap(
          tester,
          _k(wide ? 'workspace-more-menu' : 'folders-more-menu'),
        );
        await _tap(tester, find.text('Настройки').first);
        final settings = _k('settings-dialog');
        expect(settings, findsOneWidget);
        expect(
          find.descendant(of: settings, matching: appLogo()),
          findsOneWidget,
        );
        expect(find.text('MANGOnotes'), findsNothing);
        Navigator.of(tester.element(settings)).pop();
        await tester.pumpAndSettle();
      },
    );
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('Workspace overflow avoids Windows duplicates and preserves Android tablet options ($platform)', (tester) async {
      final calls = <Map<String, dynamic>>[];
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockDecodedMessageHandler(Native.channel, (data) async {
        calls.add(jsonDecode(data!) as Map<String, dynamic>);
        return '{"value":true}';
      });
      addTearDown(() => messenger.setMockDecodedMessageHandler(Native.channel, null));
      await _open(tester, const Size(1280, 800));
      final menu = _k('workspace-more-menu');
      await _tap(tester, menu);
      final options = find.byWidgetPredicate((w) => w is PopupMenuItem<String>);
      final values = tester.widgetList<PopupMenuItem<String>>(options).map((w) => w.value).toList();
      if (platform == TargetPlatform.windows) {
        expect(values, [if (Platform.isWindows) 'quick_note', 'join_collaboration', 'settings']);
        expect(_k('workspace-new-note'), findsNothing);
        expect(_k('workspace-folders-visibility'), findsNothing);
      } else {
        expect(values, containsAllInOrder(['new_note', 'folder_section', 'fullscreen', 'join_collaboration', 'settings']));
        expect(_k('workspace-new-note'), findsOneWidget);
        expect(_k('workspace-folders-visibility'), findsOneWidget);
      }
      // A Windows build has Quick Note before the single useful separator.
      expect(find.byType(PopupMenuDivider), Platform.isWindows || platform != TargetPlatform.windows ? findsOneWidget : findsNothing);
      Navigator.of(tester.element(options.last)).pop();
      await tester.pumpAndSettle();
      if (platform == TargetPlatform.windows) {
        expect(_k('notes-compose'), findsOneWidget);
        final library = _k('focus-library');
        final sidebar = _k('folder-sidebar-toggle');
        await _tap(tester, sidebar);
        expect(library, findsNothing);
        await _tap(tester, sidebar);
        expect(library, findsOneWidget);
        if (Platform.isWindows) {
          await _tap(tester, _k('swipe-sample'));
          final focus = tester.state<NoteEditorState>(find.byType(NoteEditor)).titleFocus;
          focus.requestFocus();
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.f11);
          await tester.pumpAndSettle();
          expect(calls.where((c) => c['method'] == 'toggleFullscreen'), hasLength(1));
        }
      }
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(platform));
  }
  testWidgets('Desktop chevrons mirror at the lower inner edges', (
    tester,
  ) async {
    final lib = await _open(tester, const Size(1280, 800));
    lib.folders.add(Folder(id: 'personal', name: 'Личное'));
    lib.changed(lib.notes.single);
    await tester.pumpAndSettle();
    final folderLimit = tester.getTopLeft(_k('focus-tags-footer')).dy;
    for (final name in ['Личное', 'Работа']) {
      final label = find.text(name).first;
      expect(label.hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(label).dy, lessThan(folderLimit));
    }
    final left = _k('folder-sidebar-toggle');
    final right = _k('inspector-toggle');
    final library = _k('focus-library');
    final inspector = _k('focus-inspector');
    final sync = _k('sync-status-dot-desktop');
    IconData? glyph(Finder button) =>
        (tester.widget<IconButton>(button).icon as Icon).icon;
    expect(find.text('MANGOnotes'), findsNothing);
    expect(appLogo(), findsOneWidget);
    expect(find.text('Локальные заметки'), findsNothing);
    expect(_k('focus-rail'), findsNothing);
    expect(right, findsNothing);
    await _tap(tester, _k('swipe-sample'));
    expect(inspector, findsNothing);
    expect(lib.showOutline, isFalse);
    await _tap(tester, right);
    expect(lib.showOutline, isTrue);
    expect(_k('close-inspector'), findsNothing);
    expect(glyph(left), Icons.keyboard_double_arrow_left_rounded);
    expect(glyph(right), Icons.keyboard_double_arrow_right_rounded);
    final lowerLeft = tester.getCenter(left);
    final lowerRight = tester.getCenter(right);
    expect(lowerLeft.dy, lowerRight.dy);
    expect(lowerLeft.dy, greaterThan(tester.getCenter(sync).dy + 500));
    expect(tester.getTopRight(library).dx - lowerLeft.dx, lessThan(30));
    expect(lowerRight.dx - tester.getTopLeft(inspector).dx, lessThan(30));
    await _tap(tester, left);
    await _tap(tester, right);
    expect(library, findsNothing);
    expect(inspector, findsNothing);
    expect(_k('focus-notes-column'), findsOneWidget);
    expect(_k('swipe-sample'), findsOneWidget);
    expect(glyph(left), Icons.keyboard_double_arrow_right_rounded);
    expect(glyph(right), Icons.keyboard_double_arrow_left_rounded);
    expect(left.hitTestable(), findsOneWidget);
    expect(right.hitTestable(), findsOneWidget);
    expect(find.byType(NoteEditor), findsOneWidget);
    await _tap(tester, left);
    await _tap(tester, right);
    expect(library, findsOneWidget);
    expect(inspector, findsOneWidget);
    lib.notes.single.locked = true;
    lib.changed(lib.notes.single);
    await tester.pumpAndSettle();
    expect(right, findsNothing);
    expect(inspector, findsNothing);
  });

  testWidgets('Desktop tags scroll independently below a fixed chevron', (
    tester,
  ) async {
    final lib = await _open(tester, const Size(1024, 540));
    lib.notes.first.tags = List.generate(
      45,
      (i) => '#long-filter-$i',
    ).join(' ');
    lib.changed(lib.notes.first);
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Работа').first);
    final footer = _k('focus-tags-footer');
    final lastTag = _k('sidebar-tag-#long-filter-9');
    final note = _k('swipe-sample');
    final before = tester.getTopLeft(note);
    expect(lastTag.hitTestable(), findsNothing);
    await tester.ensureVisible(lastTag);
    await tester.pumpAndSettle();
    expect(lastTag.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(note), before);
    final toggle = _k('global-tags-toggle');
    expect(toggle.hitTestable(), findsOneWidget);
    await _tap(tester, toggle);
    expect(lib.showGlobalTags, isFalse);
    expect(footer, findsOneWidget);
    expect(lastTag, findsNothing);
    expect(toggle.hitTestable(), findsOneWidget);
    await _tap(tester, toggle);
    expect(lib.showGlobalTags, isTrue);
    expect(lastTag, findsOneWidget);

    // The full system folder list remains accessible in its own column.
    final attachments = find.text('Вложения').first;
    await tester.ensureVisible(attachments);
    await tester.pumpAndSettle();
    expect(attachments.hitTestable(), findsOneWidget);
    await _tap(tester, attachments);
    expect(_k('attachments-catalog-view'), findsOneWidget);
    expect(footer, findsOneWidget);
  });

  testWidgets('File export and text copy call different native functions', (
    tester,
  ) async {
    final calls = <Map<String, dynamic>>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    final clipboardWrites = <String>[];
    if (!Platform.isWindows) {
      // Android and other non-Windows hosts use Flutter's plain clipboard.
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardWrites.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
    }
    messenger.setMockDecodedMessageHandler(Native.channel, (data) async {
      final call = jsonDecode(data!) as Map<String, dynamic>;
      calls.add(call);
      return '{"value":true}';
    });
    addTearDown(
      () => messenger.setMockDecodedMessageHandler(Native.channel, null),
    );
    await _open(tester, const Size(1280, 800));
    await _tap(tester, _k('swipe-sample'));
    await _tap(tester, _k('focus-export'));
    await _tap(tester, _k('export-fmt-text'));
    final export = calls.singleWhere((c) => c['method'] == 'export');
    expect(export['args']['name'], 'Идеи для проекта.txt');
    expect(
      utf8.decode(base64Decode(export['args']['data'] as String)),
      contains('Проверка'),
    );
    await _tap(tester, _k('focus-export'));
    await _tap(tester, _k('export-send-copy'));
    expect(_k('export-note-dialog'), findsNothing);
    expect(_k('export-fmt-clipboard'), findsNothing);
    if (Platform.isWindows) {
      final clipboard = calls.singleWhere(
        (c) => c['method'] == 'writeClipboardRich',
      );
      expect(clipboard['args']['text'], contains('Проверка'));
      expect(clipboard['args']['html'], contains('Проверка'));
    } else {
      expect(clipboardWrites.single, contains('Проверка'));
      expect(calls.where((c) => c['method'] == 'writeClipboardRich'), isEmpty);
    }
    expect(calls.where((c) => c['method'] == 'export'), hasLength(1));
  });

  testWidgets(
    'Desktop global tags stay in the folder column and filter AND/OR',
    (tester) async {
      final lib = await _open(tester, const Size(1280, 800));
      lib.notes.add(
        Note(
          id: 'only-project',
          folder: 'work',
          title: 'Отдельная',
          tags: '#проект',
        ),
      );
      lib.changed(lib.notes.last);
      await tester.pumpAndSettle();
      final footer = _k('focus-tags-footer');
      expect(
        tester.getBottomLeft(footer).dy,
        lessThanOrEqualTo(tester.getTopLeft(_k('folder-sidebar-toggle')).dy),
      );
      expect(
        tester.getTopLeft(footer).dx,
        lessThan(tester.getTopLeft(_k('focus-notes-column')).dx),
      );
      expect(
        find.descendant(of: footer, matching: _k('sidebar-tag-#проект')),
        findsOneWidget,
      );
      await _tap(tester, _k('sidebar-tag-#проект'));
      await _tap(tester, _k('sidebar-tag-#текст'));
      expect(_k('swipe-sample'), findsOneWidget);
      expect(_k('swipe-only-project'), findsNothing);
      await tester.ensureVisible(_k('tag-match-any'));
      await _tap(tester, _k('tag-match-any'));
      expect(lib.tagMatchMode, 'any');
      expect(_k('swipe-only-project'), findsOneWidget);
      await _tap(tester, _k('global-tags-toggle'));
      expect(_k('tag-match-any'), findsNothing);
      expect(_k('tag-filter-clear').hitTestable(), findsOneWidget);
      expect(_k('swipe-only-project'), findsOneWidget);
      await _tap(tester, _k('global-tags-toggle'));
      expect(_k('tag-match-any').hitTestable(), findsOneWidget);
    },
  );

  for (final phone in [false, true]) {
    testWidgets(
      'Unused tags disappear without stranding the filter ($phone)',
      (tester) async {
        final lib = await _open(
          tester,
          phone ? const Size(390, 844) : const Size(1280, 800),
        );
        final second = Note(
          id: 'another-project',
          title: 'Другой проект',
          tags: '#проект',
        );
        lib.notes.add(second);
        lib.changed(second);
        await tester.pumpAndSettle();
        final tag = _k('sidebar-tag-#проект');
        await tester.ensureVisible(tag);
        await _tap(tester, tag);
        await _tap(tester, _k('swipe-sample'));

        final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
        editor.removeTag('#проект');
        await tester.pumpAndSettle();
        expect(lib.tags(), contains('#проект'));
        expect(find.byType(NoteEditor), findsOneWidget);
        if (phone) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        expect(_k('swipe-another-project'), findsOneWidget);
        expect(_k('swipe-sample'), findsNothing);

        await _tap(tester, _k('swipe-another-project'));
        tester
            .state<NoteEditorState>(find.byType(NoteEditor))
            .removeTag('#проект');
        await tester.pumpAndSettle();
        expect(lib.tags(), isNot(contains('#проект')));
        expect(find.byType(NoteEditor), findsOneWidget);
        if (phone) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        expect(_k('swipe-sample'), findsOneWidget);
        expect(_k('swipe-another-project'), findsOneWidget);
        if (phone) await _tap(tester, _k('back-to-folders'));
        expect(tag, findsNothing);
        expect(_k('sidebar-tag-#текст'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(
        phone ? TargetPlatform.android : TargetPlatform.windows,
      ),
    );
  }

  testWidgets(
    'Desktop sync dot distinguishes configuration from success and error',
    (tester) async {
      final lib = await _open(tester, const Size(1280, 800));
      final dot = _k('sync-status-dot-desktop');
      final tooltip = find.descendant(of: dot, matching: find.byType(Tooltip));
      String tip() => tester.widget<Tooltip>(tooltip).message!;
      Color? color() =>
          (tester.widget<AnimatedContainer>(_k('sync-status-fill')).decoration!
                  as BoxDecoration)
              .color;
      expect(
        tester.getCenter(dot).dx,
        lessThan(tester.getCenter(_k('workspace-more-menu')).dx),
      );
      const green = Color(0xff16a34a);
      lib.lastSyncedAt = DateTime(2026, 12, 16, 11, 42).millisecondsSinceEpoch;
      lib.changed(lib.notes.first);
      await tester.pumpAndSettle();
      expect(tip(), contains('Синхронизация не настроена'));
      expect(color(), isNot(green));
      lib.webDavUrl = 'https://example.invalid';
      lib.webDavUser = 'fixture';
      lib.webDavPassword = 'fixture';
      lib.lastSyncedAt = null;
      lib.changed(lib.notes.first);
      await tester.pumpAndSettle();
      expect(tip(), contains('WebDAV настроен'));
      expect(color(), isNot(green));
      lib.lastSyncedAt = DateTime(2026, 12, 16, 11, 42).millisecondsSinceEpoch;
      lib.changed(lib.notes.first);
      await tester.pumpAndSettle();
      expect(tip(), contains('Синхронизировано в 11:42'));
      expect(color(), green);
      lib.lastSyncError = 'fixture failed';
      lib.changed(lib.notes.first);
      await tester.pumpAndSettle();
      expect(tip(), contains('Ошибка синхронизации: fixture failed'));
      expect(color(), isNot(green));
    },
  );

  for (final (label, size) in [
    ('desktop', const Size(1280, 800)),
    ('phone', const Size(390, 844)),
  ]) {
    testWidgets('Export and Share are separate on $label', (tester) async {
      final calls = <Map<String, dynamic>>[];
      final plainCopies = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockDecodedMessageHandler(Native.channel, (data) async {
        final call = jsonDecode(data!) as Map<String, dynamic>;
        calls.add(call);
        return '{"value":true}';
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          plainCopies.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockDecodedMessageHandler(Native.channel, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
      int copyCount() => calls.where((c) => c['method'] == 'writeClipboardRich').length + plainCopies.length;
      final lib = await _open(tester, size);
      await lib.preference('showGlobalTags', 'false');
      await tester.pumpAndSettle();
      if (label == 'phone') {
        expect(_k('global-tags-toggle'), findsOneWidget);
        expect(_k('sidebar-tag-#проект'), findsNothing);
        expect(_k('focus-tags-footer'), findsNothing);
        await _tap(tester, find.text('Работа').first);
        expect(_k('sidebar-tag-#проект'), findsNothing);
      }
      await _tap(tester, _k('swipe-sample'));
      final export = _k('focus-export');
      expect(export, findsOneWidget);
      expect(tester.widget<IconButton>(export).tooltip, 'Экспорт');
      expect(find.byTooltip('Экспорт'), findsOneWidget);
      expect(find.text('Экспорт'), findsNothing);
      await _tap(tester, export);
      expect(find.text('Экспорт заметки'), findsOneWidget);
      expect(_k('export-fmt-pdf'), findsOneWidget);
      expect(_k('export-fmt-clipboard'), findsNothing);
      Navigator.of(tester.element(_k('export-note-dialog'))).pop();
      await tester.pumpAndSettle();
      await _tap(tester, _k('note-more-menu'));
      expect(find.text('Редактировать вместе…'), findsOneWidget);
      expect(find.text('Экспорт…'), findsNothing);
      expect(find.text('Отправить копию…'),findsNothing);
      expect(find.text('Скопировать в папку…'),findsNothing);
      expect(find.text('Переместить в папку'),findsOneWidget);
      expect(find.text('Дублировать'),findsOneWidget);
      Navigator.of(tester.element(find.text('Дублировать'))).pop();
      await tester.pumpAndSettle();
      await _tap(tester,export);
      expect(_k('export-fmt-markdown'), findsOneWidget);
      expect(_k('export-fmt-text'), findsOneWidget);
      expect(_k('export-fmt-html'), findsOneWidget);
      expect(_k('export-fmt-pdf'), findsOneWidget);
      expect(copyCount(), 0);
      await _tap(tester,_k('export-send-copy'));
      expect(_k('export-note-dialog'), findsNothing);
      expect(_k('export-fmt-clipboard'), findsNothing);
      expect(find.text('Скопировать текст'), findsNothing);
      expect(copyCount(), 1);

      final note = lib.notes.firstWhere((note) => note.id == 'sample');
      final unsupported = <String, dynamic>{
        'id': 'audit-collaboration-table',
        'type': 'table',
        'cells': [['Sample']],
      };
      note.blocks.add(unsupported);
      final before = jsonEncode(note.content());
      await _tap(tester, _k('note-more-menu'));
      await _tap(tester, find.text('Редактировать вместе…'));
      expect(find.text('Эту заметку нельзя редактировать вместе'), findsOneWidget);
      await _tap(tester, find.text('Отправить копию'));
      expect(_k('export-note-dialog'), findsNothing);
      expect(jsonEncode(note.content()), before);
      expect(copyCount(), 2);
      expect(calls.where((c) => c['method'] == 'export'), isEmpty);
    });
  }

  test('Focus & Graphite stay neutral and preserve custom accent choices', () {
    final light = FolioTheme.build(dark: false, accentId: 'amber').colorScheme;
    final dark = FolioTheme.build(dark: true, accentId: 'amber').colorScheme;
    expect(light.surface, Colors.white);
    expect(dark.surface, const Color(0xff1f2022));
    expect(dark.surfaceContainerLowest, const Color(0xff17181a));
    expect(dark.surfaceContainer, const Color(0xff2c2d30));
    expect(dark.surfaceTint, Colors.transparent);
    expect(
      FolioTheme.build(dark: true, accentId: 'blue').colorScheme.primary,
      isNot(dark.primary),
    );
  });

  for (final dark in [false, true]) {
    testWidgets('Desktop Focus: outline, tags and collapse (dark: $dark)', (
      tester,
    ) async {
      final lib = await _open(tester, const Size(1280, 800), dark: dark);
      expect(_k('focus-rail'), findsNothing);
      expect(_k('focus-library'), findsOneWidget);
      expect(_k('focus-inspector'), findsNothing);
      await _tap(tester, _k('swipe-sample'));
      expect(_k('focus-inspector'), findsNothing);
      await _tap(tester, _k('inspector-toggle'));
      expect(_k('focus-inspector'), findsOneWidget);
      expect(_k('inspector-heading-heading'), findsOneWidget);
      expect(_k('inspector-tag-#проект'), findsOneWidget);
      expect(_k('inspector-remove-#текст'), findsNothing);
      await _tap(tester, _k('inspector-add-tag'));
      await tester.enterText(_k('inspector-tag-input'), 'архитектура');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(lib.notes.single.tags, contains('#архитектура'));
      await _tap(tester, _k('inspector-remove-#архитектура'));
      expect(lib.notes.single.tags, '#проект');
      await _tap(tester, _k('inspector-heading-heading'));
      expect(
        tester
            .state<NoteEditorState>(find.byType(NoteEditor))
            .focus('heading')
            .hasFocus,
        isTrue,
      );
      await _tap(tester, _k('inspector-toggle'));
      expect(_k('focus-inspector'), findsNothing);
      expect(_k('editor-tag-#проект'), findsOneWidget);
      await _tap(tester, _k('inspector-toggle'));
      await _tap(tester, _k('folder-sidebar-toggle'));
      expect(_k('focus-library'), findsNothing);
      expect(find.byType(NoteEditor), findsOneWidget);
      await _tap(tester, _k('folder-sidebar-toggle'));
      expect(_k('focus-library'), findsOneWidget);
    });

    testWidgets('Phone can collapse and reopen global tags (dark: $dark)', (
      tester,
    ) async {
      final phone = dark ? const Size(320, 568) : const Size(390, 844);
      final lib = await _open(tester, phone, dark: dark);
      final toggle = _k('global-tags-toggle');
      final tag = _k('sidebar-tag-#проект');
      expect(find.text('Локальные заметки'), findsNothing);
      expect(find.text('MANGOnotes'), findsNothing);
      expect(appLogo(), findsOneWidget);
      expect(_k('folder-sidebar-toggle'), findsNothing);
      expect(_k('inspector-toggle'), findsNothing);
      expect(find.byType(NavigationBar), findsNothing);
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      expect(tester.getSize(toggle).shortestSide, greaterThanOrEqualTo(48));
      expect(tag, findsOneWidget);
      await _tap(tester, toggle);
      expect(lib.showGlobalTags, isFalse);
      expect(toggle.hitTestable(), findsOneWidget);
      expect(tag, findsNothing);
      final folder = find.text('Работа').first;
      await tester.ensureVisible(folder);
      await tester.pumpAndSettle();
      await _tap(tester, folder);
      expect(toggle, findsNothing);
      await _tap(tester, _k('back-to-folders'));
      expect(toggle, findsOneWidget);
      expect(tag, findsNothing);

      // Both layouts read and write the same persisted preference.
      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpAndSettle();
      expect(_k('focus-tags-footer'), findsOneWidget);
      expect(tag, findsNothing);
      await _tap(tester, toggle);
      expect(lib.showGlobalTags, isTrue);
      tester.view.physicalSize = phone;
      await tester.pumpAndSettle();
      expect(tag, findsOneWidget);
      await tester.ensureVisible(tag);
      await tester.pumpAndSettle();
      await _tap(tester, tag);
      expect(_k('swipe-sample'), findsOneWidget);
    });

    testWidgets(
      'Desktop editor scrolls the tools strip, not the note (dark: $dark)',
      (tester) async {
        final lib = await _open(tester, const Size(1280, 800), dark: dark);
        await _tap(tester, _k('swipe-sample'));
        final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
        final body = editor.controller(lib.notes.single.blocks.last);
        editor.focus('body').requestFocus();
        const selected = TextSelection(baseOffset: 0, extentOffset: 4);
        body.selection = selected;
        await tester.pumpAndSettle();
        final shelf = _k('editor-toolbar');
        final strip = _k('editor-tools-scroll');
        final controller = tester
            .widget<SingleChildScrollView>(strip)
            .controller!;
        final document = documentScroll(tester);
        final before = document.offset;
        final aaPosition = tester.getCenter(_k('focus-format'));
        expect(
          find.descendant(of: shelf, matching: find.byType(RawScrollbar)),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: shelf,
            matching: find.byType(PopupMenuButton<String>),
          ),
          findsNothing,
        );
        expect(_k('workspace-more-menu'), findsOneWidget);
        expect(controller.position.maxScrollExtent, greaterThan(0));
        expect(_k('focus-edit-commands').hitTestable(), findsNothing);

        Future<void> wheel(Offset delta, PointerDeviceKind kind) async {
          await tester.sendEventToBinding(
            PointerScrollEvent(
              kind: kind,
              position: tester.getCenter(strip),
              scrollDelta: delta,
            ),
          );
          await tester.pumpAndSettle();
        }

        final step = controller.position.maxScrollExtent / 8;
        await wheel(Offset(0, step), PointerDeviceKind.mouse);
        expect(controller.offset, greaterThan(0));
        final afterWheel = controller.offset;
        await wheel(Offset(step, 0), PointerDeviceKind.trackpad);
        expect(controller.offset, greaterThan(afterWheel));
        final afterTrackpad = controller.offset;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await wheel(Offset(0, step), PointerDeviceKind.mouse);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        expect(controller.offset, greaterThan(afterTrackpad));
        final afterShiftWheel = controller.offset;
        await tester.drag(
          strip,
          const Offset(-160, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(controller.offset, greaterThan(afterShiftWheel));

        expect(document.offset, before);
        expect(tester.getCenter(_k('focus-format')), aaPosition);
        expect(editor.focus('body').hasFocus, isTrue);
        expect(body.selection, selected);
        await wheel(const Offset(0, 1600), PointerDeviceKind.mouse);
        final commands = _k('focus-edit-commands');
        expect(commands.hitTestable(), findsOneWidget);
        await _tap(tester, commands);
        final typography = _k('focus-typography');
        await tester.ensureVisible(typography);
        await tester.pumpAndSettle();
        final setting = lib.typographicReplacements;
        await _tap(tester, typography);
        expect(lib.typographicReplacements, !setting);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets(
      'Narrow Android editor swipes to tools with keyboard open (dark: $dark)',
      (tester) async {
        final lib = await _open(tester, const Size(320, 640), dark: dark);
        await _tap(tester, find.text('Все заметки').first);
        await _tap(tester, _k('swipe-sample'));
        final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
        final body = editor.controller(lib.notes.single.blocks.last);
        editor.focus('body').requestFocus();
        const selected = TextSelection(baseOffset: 0, extentOffset: 4);
        body.selection = selected;
        tester.view.viewInsets = const FakeViewPadding(bottom: 270);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();

        final strip = _k('editor-tools-scroll');
        final shelf = _k('editor-toolbar');
        final aaPosition = tester.getCenter(_k('focus-format'));
        final controller = tester
            .widget<SingleChildScrollView>(strip)
            .controller!;
        expect(tester.getRect(shelf).bottom, lessThanOrEqualTo(370));
        expect(controller.position.maxScrollExtent, greaterThan(0));
        final firstTools = [
          'focus-format', 'focus-bold', 'focus-italic', 'focus-link',
          'focus-checklist', 'focus-lists', 'focus-attach',
        ];
        for (var i = 0; i < firstTools.length; i++) {
          final button = _k(firstTools[i]).hitTestable();
          expect(button, findsOneWidget);
          expect(tester.getSize(button).width, greaterThanOrEqualTo(44));
          if (i > 0) {
            expect(tester.getCenter(button).dx,
                greaterThan(tester.getCenter(_k(firstTools[i - 1])).dx));
          }
        }
        expect(_k('focus-insert').hitTestable(), findsNothing);
        for (
          var i = 0;
          i < 6 && _k('focus-insert').hitTestable().evaluate().isEmpty;
          i++
        ) {
          await tester.drag(strip, const Offset(-174, 0));
          await tester.pumpAndSettle();
        }

        expect(controller.offset, greaterThan(0));
        expect(_k('focus-insert').hitTestable(), findsOneWidget);
        expect(editor.focus('body').hasFocus, isTrue);
        expect(body.selection, selected);
        expect(tester.getCenter(_k('focus-format')), aaPosition);
        expect(
          find.descendant(
            of: shelf,
            matching: find.byKey(const ValueKey('editor-text-tools')),
          ),
          findsNothing,
        );
        expect(_k('note-more-menu'), findsOneWidget);
        await tester.ensureVisible(_k('focus-highlight'));
        await tester.pumpAndSettle();
        await _tap(tester, _k('focus-highlight'));
        final purple = _k('btn-hl:purple').hitTestable();
        expect(purple, findsOneWidget);
        expect(tester.getRect(purple).bottom, lessThan(370));
        await _tap(tester, purple);
        expect(editor.focus('body').hasFocus, isTrue);
        expect(body.selection, selected);
        expect(body.marks, contains(equals({'a': 0, 'b': 4, 's': 'hl:purple'})));

        await tester.ensureVisible(_k('focus-insert'));
        await tester.pumpAndSettle();
        await _tap(tester, _k('focus-insert'));
        await _tap(tester, _k('focus-table'));
        expect(
          lib.notes.single.blocks.any((b) => b['type'] == 'table'),
          isTrue,
        );
        await _tap(tester, _k('focus-format'));
        expect(_k('format-panel'), findsNothing);
        expect(_k('focus-style-subheading').hitTestable(), findsOneWidget);
        expect(tester.getRect(shelf).bottom, lessThanOrEqualTo(370));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets('Phone Focus: folders, list, search and editor (dark: $dark)', (
      tester,
    ) async {
      final lib = await _open(tester, const Size(390, 844), dark: dark);
      expect(find.byType(NavigationBar), findsNothing);
      await _tap(tester, find.text('Работа').first);
      expect(_k('focus-compose-mobile'), findsOneWidget);
      await _tap(tester, _k('swipe-sample'));
      expect(find.byType(NoteEditor), findsOneWidget);
      expect(_k('focus-inspector'), findsNothing);
      await _tap(tester, _k('note-more-menu'));
      await _tap(tester, find.text('Структура и теги'));
      expect(_k('inspector-heading-heading'), findsOneWidget);
      await _tap(tester, _k('close-inspector'));
      await _tap(tester, find.byTooltip('Заметки'));
      await _tap(tester, _k('back-to-folders'));
      await _tap(tester, _k('focus-launch-search'));
      await tester.enterText(_k('focus-search'), 'несуществующая');
      await tester.pumpAndSettle();
      expect(find.text('Ничего не найдено'), findsOneWidget);
      await _tap(tester, _k('focus-compose-mobile'));
      expect(lib.notes.length, 2);
      expect(find.byType(NoteEditor), findsOneWidget);
    });
  }

  testWidgets(
    'Compact windows switch folders and notes without hiding either permanently',
    (tester) async {
      await _open(tester, const Size(1024, 392));
      await _tap(tester, find.text('Работа').first);
      expect(_k('swipe-sample'), findsOneWidget);
      expect(_k('focus-notes-column'), findsOneWidget);
      await _tap(tester, _k('folder-sidebar-toggle'));
      expect(_k('swipe-sample'), findsOneWidget);
      await _tap(tester, _k('folder-sidebar-toggle'));
      expect(find.text('Работа').first.hitTestable(), findsOneWidget);
      final pinned = find.text('Закреплённые').first;
      await tester.ensureVisible(pinned);
      await tester.pumpAndSettle();
      await _tap(tester, pinned);
      expect(_k('swipe-sample'), findsNothing);
      expect(_k('global-tags-toggle'), findsOneWidget);
    },
  );

  testWidgets(
    'Compact Windows retains the existing four navigation tabs',
    (tester) async {
      await _open(tester, const Size(390, 844));
      expect(_k('focus-bottom-nav'), findsOneWidget);
      expect(find.byType(NavigationDestination), findsNWidgets(4));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Android folders fill the safe area without tabs, and Back returns to folders',
    (tester) async {
      tester.view.padding = const FakeViewPadding(bottom: 24);
      addTearDown(tester.view.resetPadding);
      await _open(tester, const Size(390, 844));
      final folders = find.ancestor(
        of: find.text('Все заметки'),
        matching: find.byType(SingleChildScrollView),
      );
      expect(find.byType(NavigationBar), findsNothing);
      expect(tester.getBottomLeft(folders).dy, 844 - 24);
      await _tap(tester, _k('folders-more-menu'));
      await _tap(tester, find.text('Настройки'));
      expect(_k('settings-dialog'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_k('settings-dialog'), findsNothing);
      await _tap(tester, find.text('Все заметки'));
      await _tap(tester, _k('swipe-sample'));
      expect(find.byType(NoteEditor), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_k('back-to-folders'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_k('focus-launch-search').hitTestable(), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('Phone navigation works on a narrow device', (tester) async {
    await _open(tester, const Size(320, 568));
    await _tap(tester, find.text('Все заметки').first);
    expect(_k('swipe-sample'), findsOneWidget);
    await _tap(tester, _k('back-to-folders'));
    await _tap(tester, _k('focus-launch-search'));
    expect(_k('focus-search'), findsOneWidget);
    final field = tester.widget<TextField>(_k('focus-search'));
    expect(field.focusNode!.hasFocus, isTrue);
    tester.view.viewInsets = const FakeViewPadding(bottom: 225);
    await tester.pumpAndSettle();
    await _tap(tester, _k('back-to-folders'));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Changing widths never discloses a protected note in the inspector',
    (tester) async {
      final lib = await _open(tester, const Size(1280, 720));
      await _tap(tester, _k('swipe-sample'));
      await _tap(tester, _k('inspector-toggle'));
      expect(_k('focus-inspector'), findsOneWidget);
      lib.notes.single.locked = true;
      lib.changed(lib.notes.single);
      await tester.pumpAndSettle();
      for (final width in [940.0, 770.0, 360.0, 1440.0]) {
        tester.view.physicalSize = Size(width, 720);
        await tester.pumpAndSettle();
        expect(_k('focus-inspector'), findsNothing);
        expect(_k('inspector-tag-#проект'), findsNothing);
        expect(find.text('Заголовок'), findsNothing);
      }
    },
  );
}
