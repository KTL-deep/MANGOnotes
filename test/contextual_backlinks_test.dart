import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor/link_utils.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';

Map<String, dynamic> mark(int a, int b, [String style = 'note:target']) => {
  'a': a,
  'b': b,
  's': style,
};

void main() {
  test(
    'real links only, bounded context, duplicates removed, protected bodies excluded',
    () {
      final lib = Library();
      addTearDown(lib.dispose);
      final target = Note(
        id: 'target',
        title: 'Target',
        blocks: [
          {
            'id': 'section',
            'type': 'text',
            'text': 'Section',
            'marks': [mark(0, 7, 'heading')],
          },
        ],
      );
      final prefix = 'Очень длинный текст ' * 500;
      final body = '$prefix первая ссылка и вторая ссылка на раздел';
      final first = body.indexOf('первая ссылка');
      final second = body.indexOf('вторая ссылка');
      final blocks = <Map<String, dynamic>>[
        {
          'id': 'inline',
          'type': 'check',
          'text': body,
          'marks': [
            mark(first, first + 13),
            mark(first, first + 13),
            mark(second, second + 13, 'note:target#section|auto'),
            mark(first, first + 6, 'bold'),
            mark(0, 4, 'url:https://example.test/target'),
          ],
        },
        {
          'id': 'card',
          'type': 'link',
          'noteId': 'target',
          'sectionBlockId': 'section',
          'autoTitle': true,
          'description': 'DO NOT PREVIEW DESCRIPTION',
        },
        {
          'id': 'table',
          'type': 'table',
          'cells': [
            ['Target', 'note:target'],
          ],
        },
        {
          'id': 'file',
          'type': 'file',
          'name': 'Target',
          'data': 'DO NOT PREVIEW ATTACHMENT',
        },
      ];
      final source = Note.fromStorage(
        jsonEncode(Note(id: 'source', title: 'Source', blocks: blocks).json()),
      );
      final protected = Note(
        id: 'secret',
        title: 'SECRET',
        locked: true,
        blocks: blocks,
      );
      lib.notes.addAll([
        target,
        source,
        protected,
        Note(id: 'deleted', deleted: 1, blocks: blocks),
        Note(id: 'purged', purged: true, blocks: blocks),
      ]);
      lib.unlocked.add(protected.id);
      final groups = lib.backlinkGroupsTo(target);
      expect(groups.length, 1);
      expect(groups.single.source, source);
      final hits = groups.single.occurrences;
      expect(hits.length, 3);
      expect(hits.map((h) => h.location.blockId), ['inline', 'inline', 'card']);
      expect(hits[0].match, 'первая ссылка');
      expect(hits[1].match, 'вторая ссылка');
      expect(hits[1].location.sectionBlockId, 'section');
      expect(hits[0].before.startsWith('…'), true);
      expect(hits[0].after, contains('и вторая ссылка'));
      expect(hits[2].match, 'Target › Section');
      expect(hits[2].isCard, true);
      expect(
        hits.every(
          (h) => h.before.length + h.match.length + h.after.length <= 120,
        ),
        true,
      );
      expect(source.isBodyDeferred, true);
      source.locked = true;
      expect(lib.backlinkGroupsTo(target), isEmpty);
      expect(
        LinkUtils.resolveBacklink(source, target, hits.first.location),
        isNull,
      );
      source.locked = false;
      target.locked = true;
      expect(lib.backlinkGroupsTo(target), isEmpty);
    },
  );

  test(
    're-resolve moved reference by block ID, no ambiguous or stale selection',
    () {
      final target = Note(id: 'target', title: 'Target');
      final block = <String, dynamic>{
        'id': 'stable',
        'type': 'text',
        'text': 'Target',
        'marks': [mark(0, 6)],
      };
      final source = Note(id: 'source', blocks: [block]);
      final loc = LinkUtils.backlinkOccurrences(source, target).single.location;
      block['text'] = 'See Target';
      block['marks'] = [mark(4, 10)];
      expect(LinkUtils.resolveBacklink(source, target, loc)?.start, 4);
      block['text'] = 'See Target and Target';
      block['marks'] = [mark(4, 10), mark(15, 21)];
      expect(LinkUtils.resolveBacklink(source, target, loc), isNull);
      final two = LinkUtils.backlinkOccurrences(source, target);
      final history = NavigationHistory();
      history.visit(target.id);
      history.visit(source.id, backlink: two[0].location);
      history.visit(source.id, backlink: two[1].location);
      expect(history.back()?.backlink, two[0].location);
      expect(history.back()?.noteId, target.id);
      expect(history.forward()?.backlink, two[0].location);
      expect(history.forward()?.backlink, two[1].location);
      source.blocks.clear();
      expect(
        LinkUtils.resolveBacklink(source, target, two[1].location),
        isNull,
      );
    },
  );
  test(
    'rename auto-title does not change backlink identity; newly linked text appears',
    () {
      final lib = Library();
      addTearDown(lib.dispose);
      final target = Note(id: 'target', title: 'Target');
      final block = <String, dynamic>{
        'id': 'stable',
        'type': 'text',
        'text': 'Read Target',
        'marks': [mark(5, 11, 'note:target|auto')],
      };
      final source = Note(id: 'source', title: 'Original', blocks: [block]);
      lib.notes.addAll([target, source]);
      final old = lib
          .backlinkGroupsTo(target)
          .single
          .occurrences
          .single
          .location;
      target.title = 'New title';
      source.title = 'Renamed source';
      expect(LinkUtils.syncNoteLinkTitles(source, lib.notes), true);
      source.updated++;
      final group = lib.backlinkGroupsTo(target).single;
      expect(group.source.effectiveTitle, 'Renamed source');
      expect(group.occurrences.single.match, 'New title');
      expect(LinkUtils.resolveBacklink(source, target, old)?.blockId, 'stable');
      source.blocks.add({
        'id': 'new',
        'type': 'text',
        'text': 'also New title',
        'marks': [mark(5, 14, 'note:target')],
      });
      source.updated++;
      expect(
        lib
            .backlinkGroupsTo(target)
            .single
            .occurrences
            .map((h) => h.location.blockId),
        ['stable', 'new'],
      );
    },
  );
}
