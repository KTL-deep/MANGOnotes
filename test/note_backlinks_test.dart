import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';

void main() {
  test(
    'backlinks deduplicate inline, section, and card references by note ID',
    () {
      final lib = Library();
      addTearDown(lib.dispose);

      List<Map<String, dynamic>> links() => [
        {
          'id': 'inline',
          'type': 'check',
          'text': 'one ' * 3000,
          'marks': [
            {'a': 0, 'b': 3, 's': 'note:target#heading|auto'},
          ],
        },
        {'type': 'link', 'noteId': 'target', 'display': 'compact'},
        {'type': 'link', 'noteId': 'target', 'display': 'card'},
      ];

      final target = Note(id: 'target', title: 'Destination', blocks: links());
      final source = Note.fromStorage(
        jsonEncode(Note(id: 'source', title: 'Source', blocks: links()).json()),
      );
      final earlier = Note(
        id: 'earlier',
        title: 'A source',
        blocks: [
          {'type': 'link', 'noteId': 'target', 'display': 'card'},
        ],
      );
      final mention = Note(
        id: 'mention',
        blocks: [
          {
            'type': 'text',
            'text': 'Destination',
            'marks': [
              {'a': 0, 'b': 11, 's': 'url:https://example.test/target'},
              {'a': 8, 'b': 8, 's': 'note:target'},
            ],
          },
        ],
      );
      lib.notes.addAll([
        target,
        source,
        earlier,
        mention,
        Note(id: 'secret', locked: true, blocks: links()),
        Note(id: 'trashed', deleted: 1, blocks: links()),
        Note(id: 'purged', purged: true, blocks: links()),
      ]);

      expect(lib.backlinksTo(target), [earlier, source]);
      expect(source.isBodyDeferred, isTrue);
      target.title = 'Renamed destination';
      expect(lib.backlinksTo(target), [earlier, source]);

      source.blocks.clear();
      source.updated++;
      earlier.deleted = 1;
      expect(lib.backlinksTo(target), isEmpty);
      earlier.deleted = null;
      expect(lib.backlinksTo(target), [earlier]);
      target.locked = true;
      expect(lib.backlinksTo(target), isEmpty);
    },
  );
}
