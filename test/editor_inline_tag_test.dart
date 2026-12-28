import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';

class _Library extends Library {
  @override
  void changed(Note note) => notifyListeners();

  @override
  Future<void> preference(String key, String value) async {}
}

Future<NoteEditorState> openEditor(
  WidgetTester tester,
  Note note, {
  bool phone = false,
}) async {
  tester.view.physicalSize = phone
      ? const Size(390, 844)
      : const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final lib = _Library()..notes.add(note);
  addTearDown(lib.dispose);
  await tester.pumpWidget(app.Folio(lib: lib));
  await tester.pumpAndSettle();
  if (phone) {
    await tester.tap(find.text('All Notes').first);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.text(note.title).first);
  await tester.pumpAndSettle();
  final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
  editor.focus('body').requestFocus();
  await tester.pumpAndSettle();
  return editor;
}

Note fixture({
  String text = '',
  String tags = '',
  bool quote = false,
  bool list = false,
}) => Note(
  id: 'inline-tag',
  title: 'Inline Tag Fixture',
  tags: tags,
  blocks: [
    {
      'id': 'body',
      'type': list ? 'check' : 'text',
      if (quote) 'quote': true,
      'text': text,
      'marks': <dynamic>[],
    },
  ],
);

Future<void> input(
  WidgetTester tester,
  String text, {
  int? caret,
  TextRange composing = TextRange.empty,
}) async {
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: caret ?? text.length),
      composing: composing,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Space moves #tag to note tags, preserves surrounding styles and undo',
    (tester) async {
      final note = fixture(text: 'до #Тег-1_а после', tags: '#архив');
      final before = note.blocks.single['text'] as String;
      note.blocks.single['marks'] = [
        {'a': 0, 'b': 2, 's': 'bold'},
        {'a': before.length - 5, 'b': before.length, 's': 'italic'},
      ];
      final editor = await openEditor(tester, note);
      final c = editor.controller(note.blocks.single);
      c.selection = TextSelection.collapsed(offset: before.indexOf(' после'));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(note.tags, '#архив #тег-1_а');
      expect(c.text, 'до после');
      expect(c.selection.start, 3);
      expect(c.marks, [
        {'a': 0, 'b': 2, 's': 'bold'},
        {'a': 3, 'b': 8, 's': 'italic'},
      ]);
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.tags, '#архив');
      expect(note.blocks.single['text'], before);
      editor.redo();
      await tester.pumpAndSettle();
      expect(note.tags, '#архив #тег-1_а');
      expect(note.blocks.single['text'], 'до после');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Android IME commits just a finished standalone tag and deduplicates',
    (tester) async {
      final note = fixture();
      final editor = await openEditor(tester, note, phone: true);
      final c = editor.controller(note.blocks.single);
      await input(
        tester,
        '#текст',
        composing: const TextRange(start: 1, end: 6),
      );
      expect(note.tags, isEmpty);
      await input(tester, '#текст ');
      expect(note.tags, '#текст');
      expect(c.text, isEmpty);
      await input(tester, 'План #ТЕКСТ');
      await input(tester, 'План #ТЕКСТ ');
      expect(note.tags, '#текст');
      expect(c.text, 'План ');
      await input(tester, 'План #Срочно');
      await input(tester, 'План #Срочно\n');
      expect(note.tags, '#текст #срочно');
      expect(c.text, 'План\n');
      expect(c.selection.start, 5);
      for (final value in [
        'https://site.test/#ссылка',
        '##heading',
        'шифр#слово',
        '#',
      ]) {
        await input(tester, value);
        await input(tester, value + ' ');
        // A bare # followed by space at line start is now a heading
        // shortcut, not a tag. All other incomplete/non-tag forms stay literal.
        expect(c.text, value == '#' ? '' : value + ' ');
        expect(note.tags, '#текст #срочно');
      }
      await input(tester, 'Вставка #новый ');
      expect(c.text, 'Вставка #новый ');
      await input(tester, '#ещё');
      await input(
        tester,
        '#ещё ',
        composing: const TextRange(start: 1, end: 5),
      );
      expect(c.text, '#ещё ');
      expect(note.tags, '#текст #срочно');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Enter after a tag counts toward the three quote exit presses',
    (tester) async {
      final note = fixture(quote: true);
      await openEditor(tester, note);
      await input(tester, 'Цитата #мысль');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(note.tags, '#мысль');
      expect(note.blocks.single['text'], 'Цитата\n');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(note.blocks.single['text'], 'Цитата\n\n');
      expect(note.blocks.single['quote'], isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(note.blocks.first['text'], 'Цитата');
      expect(note.blocks.last['quote'], isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Enter finishes the tag and continues the checklist',
    (tester) async {
      final note = fixture(list: true);
      await openEditor(tester, note, phone: true);
      await input(tester, 'Купить #задача');
      await input(tester, 'Купить #задача\n');
      expect(note.tags, '#задача');
      expect(note.blocks.first['text'], 'Купить');
      expect(note.blocks.length, 2);
      expect(note.blocks.last['type'], 'check');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('Continuous editor only applies pending tags on confirmation', (
    tester,
  ) async {
    final note = fixture(text: 'Заметка');
    final editor = await openEditor(tester, note);
    final continuous = find.byKey(const ValueKey('continuous-document-mode'));
    for (final action in ['Cancel', 'Apply']) {
      await tester.ensureVisible(continuous);
      await tester.pumpAndSettle();
      await tester.tap(continuous);
      await tester.pumpAndSettle();
      await input(tester, 'Заметка #архив');
      await input(tester, 'Заметка #архив ');
      final field = find.byKey(const ValueKey('continuous-document-field'));
      expect(tester.widget<TextField>(field).controller!.text, 'Заметка ');
      expect(note.tags, isEmpty);
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      if (action == 'Cancel') expect(note.tags, isEmpty);
    }
    expect(note.tags, '#архив');
    expect(note.blocks.single['text'], 'Заметка ');
    editor.undo();
    await tester.pumpAndSettle();
    expect(note.tags, isEmpty);
    expect(note.blocks.single['text'], 'Заметка');
  });
}
