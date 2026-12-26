import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/data/search_query.dart';
import 'package:folio/editor.dart';
import 'package:folio/ui/search_highlight.dart';

class _Fixture extends Library {
  _Fixture(bool dark) {
    language = 'ru';
    theme = dark ? 'dark' : 'light';
    defaultGroupBy = 'none';
    autoCorrect = false;
    folders.add(Folder(id: 'work', name: 'Работа'));
    notes.addAll([
      Note(id: 'match', title: 'ПРИОЗЁРСК', folder: 'work',
        tags: '#тест', blocks: [
          {'id':'rich', 'type':'text', 'text': 'ПРИОЗЁРСК и English',
            'marks': [
              {'a':0,'b':9,'s':'bold'},
              {'a':0,'b':9,'s':'italic'},
            ]},
          {'id':'check', 'type':'check','text':'English задача','done':false},
          {'id':'table', 'type':'table','cells': [['English', 'приозерск']]},
        ]),
      Note(id: 'deep', title: 'Длинная заметка', folder: 'work',
        blocks: [{'id':'long','type':'text','text':'${'а' * 300} English ПРИОЗЁРСК'}]),
      Note(id:'miss', title:'приозерск English', folder:'work'),
      Note(id:'locked', title:'ПРИОЗЁРСК English', folder:'work', locked:true),
    ]);
  }
  @override
  void changed(Note note) => notifyListeners();
}

Iterable<TextSpan> spans(InlineSpan? span) sync* {
  if (span is TextSpan) {
    yield span;
    for (final child in span.children ?? const <InlineSpan>[]) {
      yield* spans(child);
    }
  }
}

List<String> highlights(InlineSpan? span) => [
  for (final part in spans(span))
    if (part.style?.backgroundColor == const Color(0xffffdb78) ||
        part.style?.backgroundColor == const Color(0xff70510a))
      if (part.text != null) part.text!,
];

Finder key(String name) => find.byKey(ValueKey(name));

void main() {
  test('shared matching follows exact AND, case, offsets, overlap and е/ё', () {
    final q = SearchQuery(' ЁЖ  English ёж ');
    expect(q.matches('🙂 ёж and ENGLISH'), true);
    expect(q.matches('еж English'), false);
    expect(q.ranges('🙂 ЁЖ and ENGLISH'),
        [(start:3,end:5), (start:10,end:17)]);
    expect(SearchQuery('aba ba').ranges('ababa'), [(start:0,end:5)]);
    final many = SearchQuery('a').ranges('a' * 100000);
    expect(many, [(start:0,end:100000)]);
    expect(SearchQuery.containsOffset(many, 99999), true);
    expect(SearchQuery.containsOffset(many, 100000), false);
    final snippet = q.snippet('Title', 'start', () => '${'x' * 400} ёж English');
    expect(snippet.startsWith('…'), true);
    expect(q.ranges(snippet).length, 2);
    expect(SearchQuery('   ').ranges('English'), isEmpty);
  });

  for (final phone in [true,false]) {
    testWidgets('actual global search results, editor and clear ($phone)', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = phone ? const Size(390,844) : const Size(1360,900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final lib = _Fixture(phone);
      addTearDown(lib.dispose);
      final note = lib.notes.first;
      final before = jsonEncode(note.blocks);
      await tester.pumpWidget(app.Folio(lib:lib));
      await tester.pumpAndSettle();
      if (phone) {
        await tester.tap(key('focus-launch-search'));
        await tester.pumpAndSettle();
      }
      await tester.enterText(key('focus-search'), 'приозёрск english');
      await tester.pumpAndSettle();
      expect(key('swipe-match'), findsOneWidget);
      expect(key('swipe-deep'), findsOneWidget);
      expect(key('swipe-miss'), findsNothing);
      expect(key('swipe-locked'), findsNothing);
      final result = find.descendant(of:key('swipe-deep'), matching:find.byType(RichText));
      expect(tester.widgetList<RichText>(result).expand((r)=>highlights(r.text)),
          containsAll(['English','ПРИОЗЁРСК']));
      await tester.tap(key('swipe-match'));
      await tester.pumpAndSettle();
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      final body = editor.controller(note.blocks.first);
      final field = find.byWidgetPredicate((w) => w is EditableText && w.controller == body);
      final rendered = tester.state<EditableTextState>(field).renderEditable;
      expect(highlights(rendered.text), containsAll(['ПРИОЗЁРСК','English']));
      expect(spans(rendered.text).any((s)=>s.text=='ПРИОЗЁРСК' && s.style?.fontWeight==FontWeight.w700), true);
      final editorFields = find.descendant(of:find.byType(NoteEditor), matching:find.byType(EditableText));
      final everyHit = tester.stateList<EditableTextState>(editorFields)
          .expand((state)=>highlights(state.renderEditable.text)).toList();
      expect(everyHit.where((s)=>s=='English').length, greaterThanOrEqualTo(3));
      expect(everyHit.where((s)=>s=='ПРИОЗЁРСК').length, greaterThanOrEqualTo(2));
      expect(jsonEncode(note.blocks), before);
      // Query clearing must not affect controller contents or saved styling.
      if (phone) {
        await tester.tap(find.byTooltip('Заметки'));
        await tester.pumpAndSettle();
      }
      await tester.enterText(key('focus-search'), '');
      await tester.pumpAndSettle();
      if (phone) {
        await tester.tap(key('swipe-match'));
        await tester.pumpAndSettle();
      }
      expect(tester.stateList<EditableTextState>(find.descendant(
        of:find.byType(NoteEditor), matching:find.byType(EditableText)))
        .expand((s)=>highlights(s.renderEditable.text)), isEmpty);
      expect(jsonEncode(note.blocks), before);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('editable highlight leaves text and composing unchanged', (tester) async {
    final controller = SearchHighlightController(text:'a English b')
      ..searchQuery = SearchQuery('english');
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:TextField(controller:controller))));
    controller.value = controller.value.copyWith(composing: const TextRange(start:2,end:9),
        selection:const TextSelection.collapsed(offset:9));
    await tester.pump();
    expect(controller.text, 'a English b');
    expect(controller.selection.baseOffset,9);
    expect(highlights(tester.state<EditableTextState>(find.byType(EditableText)).renderEditable.text),
        ['English']);
  });
}
