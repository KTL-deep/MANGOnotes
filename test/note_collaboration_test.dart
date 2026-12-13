import 'package:flutter_test/flutter_test.dart';

import 'package:folio/data/collaboration_api.dart';
import 'package:folio/data/note_collaboration.dart';

Map<String, dynamic> document(
  String first,
  String second, {
  String title = '',
}) => validateCollaborationContent({
  'title': title,
  'tags': '',
  'blocks': [
    {'id': 'first', 'type': 'text', 'text': first},
    {'id': 'second', 'type': 'check', 'text': second, 'done': true},
  ],
});

void main() {
  test('invitation round-trips with a server behind a path prefix', () {
    final server = CollaborationAddress.parseServer(
      'https://notes.example/mango',
    );
    final original = CollaborationAddress(server, 'note-ID', 'edit_token');
    final invitation = CollaborationAddress.parse(original.invitation);
    expect(invitation.server, Uri.parse('https://notes.example/mango/'));
    expect(invitation.id, original.id);
    expect(invitation.token, original.token);
    expect(Uri.parse(original.invitation).query, isEmpty);
    expect(Uri.parse(original.invitation).path, '/mango/');
  });

  test('edits to different blocks and the title merge', () {
    final merged = mergeSharedNote(
      document('first', 'second'),
      document('edited first', 'second', title: 'Title'),
      document('first', 'edited second'),
    );
    expect(merged, document('edited first', 'edited second', title: 'Title'));
  });

  test('divergent edits to the same block require a conflict copy', () {
    final merged = mergeSharedNote(
      document('first', 'second'),
      document('edited here', 'second'),
      document('edited there', 'second'),
    );
    expect(merged, isNull);
  });

  test('deleting a block does not discard an edit to that block', () {
    final base = document('first', 'second');
    final local = {
      ...base,
      'blocks': [(base['blocks'] as List).last],
    };
    final remote = document('edited first', 'second');
    expect(mergeSharedNote(base, local, remote), isNull);
  });
}
