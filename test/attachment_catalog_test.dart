import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/attachments_view.dart';

void main() {
  testWidgets('catalog filters by media type and hides stale protected previews',
      (tester) async {
    final lib = Library();
    addTearDown(lib.dispose);
    final public = Note(id: 'public', title: 'Meeting notes');
    public.blocks.addAll([
      {'id': 'voice', 'type': 'file', 'name': 'voice.M4A', 'size': 1300},
      {'id': 'clip', 'type': 'file', 'name': 'clip.mov', 'size': 8000},
      {'id': 'pdf', 'type': 'file', 'name': 'readme.pdf', 'size': 3400},
    ]);
    final hidden = Note(id: 'hidden', title: 'Sensitive title')..locked = true;
    hidden.blocks.add({'id': 'private', 'type': 'file', 'name': 'secret.wav'});
    lib.notes.addAll([public, hidden]);
    Note? opened;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AttachmentsCatalogView(
          lib: lib,
          onOpenSourceNote: (note) => opened = note,
          onError: (error) => fail('$error'),
        ),
      ),
    ));
    expect(lib.attachmentCatalog(category: 'audio').single.title, 'voice.M4A');
    expect(lib.attachmentCatalog(category: 'video').single.title, 'clip.mov');
    expect(lib.attachmentCatalog(category: 'docs').single.title, 'readme.pdf');
    expect(find.textContaining('Sensitive title'), findsNothing);
    final audioChip = find.byKey(const ValueKey('att-cat-audio'));
    await tester.ensureVisible(audioChip);
    await tester.tap(audioChip);
    await tester.pumpAndSettle();
    expect(find.text('voice.M4A'), findsOneWidget);
    expect(find.text('clip.mov'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('att-source-public:voice')));
    expect(opened, same(public));
    await tester.tap(find.descendant(
      of: find.byKey(const ValueKey('att-card-public:voice')),
      matching: find.byIcon(Icons.audio_file_outlined),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Go to note'), findsOneWidget);
    public.locked = true;
    // Simulate the library notification produced by locking a note.
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    lib.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Attachment is unavailable.'), findsOneWidget);
    expect(find.text('voice.M4A'), findsNothing);
    expect(find.textContaining('Meeting notes'), findsNothing);
  });
}
