import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/search_index.dart';
import 'package:folio/data/smart_search.dart';
import 'package:folio/models.dart';

void main() {
  group('SmartSearchQuery', () {
    test('parses Russian natural language queries', () {
      final today = SmartSearchQuery.parse('Созданные сегодня');
      expect(today.activeFilters, contains(SearchFilterKind.createdToday));
      expect(today.terms, isEmpty);

      final docs = SmartSearchQuery.parse('Заметки с документами договор');
      expect(docs.activeFilters, contains(SearchFilterKind.documents));
      expect(docs.terms, equals(['договор']));

      final tasks = SmartSearchQuery.parse('Заметки с невыполненными задачами');
      expect(tasks.activeFilters, contains(SearchFilterKind.uncheckedTasks));
      expect(tasks.terms, isEmpty);
    });

    test('parses English natural language queries and inline tags', () {
      final q = SmartSearchQuery.parse('Notes with unchecked tasks #work report');
      expect(q.activeFilters, contains(SearchFilterKind.uncheckedTasks));
      expect(q.tags, contains('#work'));
      expect(q.terms, equals(['report']));
    });

    test('strictly excludes locked notes from matching', () {
      final lockedNote = Note(
        id: 'locked-1',
        title: 'Secret document',
        locked: true,
        blocks: [
          {'id': 'b1', 'type': 'check', 'text': 'secret task', 'done': false},
        ],
      );
      final q = SmartSearchQuery.parse('with unchecked tasks');
      expect(q.matchesStructuredFilters(lockedNote), isFalse);
    });

    test('matches documents, unchecked tasks, and trash notes accurately', () {
      final now = DateTime(2026, 12, 11, 14, 0);
      final noteDoc = Note(
        id: 'n-doc',
        title: 'Contract',
        created: now.millisecondsSinceEpoch,
        updated: now.millisecondsSinceEpoch,
        blocks: [
          {'id': 'f1', 'type': 'file', 'name': 'contract.docx'},
        ],
      );
      final noteTask = Note(
        id: 'n-task',
        title: 'Todo',
        created: now.subtract(const Duration(days: 3)).millisecondsSinceEpoch,
        updated: now.millisecondsSinceEpoch,
        blocks: [
          {'id': 'c1', 'type': 'check', 'text': 'Buy milk', 'done': false},
        ],
      );
      final trashNote = Note(
        id: 'n-trash',
        title: 'Old draft',
        deleted: now.millisecondsSinceEpoch,
      );

      expect(
        SmartSearchQuery.parse('Созданные сегодня').matchesStructuredFilters(
          noteDoc,
          now: now,
        ),
        isTrue,
      );
      expect(
        SmartSearchQuery.parse('Заметки с документами').matchesStructuredFilters(
          noteDoc,
          now: now,
        ),
        isTrue,
      );
      expect(
        SmartSearchQuery.parse('Заметки с невыполненными задачами')
            .matchesStructuredFilters(noteTask, now: now),
        isTrue,
      );
      expect(
        SmartSearchQuery.parse('В корзине').matchesStructuredFilters(
          trashNote,
          now: now,
        ),
        isTrue,
      );
    });
  });

  group('SearchHighlightHelper & FTS query sanitization', () {
    test('finds case-insensitive and case-sensitive match ranges', () {
      final ci = SearchHighlightHelper.findRanges(
        'Привет мир, ПРИВЕТ MANGOnotes',
        ['привет'],
      );
      expect(ci.length, 2);
      expect(ci[0].start, 0);
      expect(ci[0].end, 6);
      expect(ci[1].start, 12);
      expect(ci[1].end, 18);

      final cs = SearchHighlightHelper.findRanges(
        'Привет мир, ПРИВЕТ',
        ['Привет'],
        caseSensitive: true,
      );
      expect(cs.length, 1);
    });

    test('sanitizes FTS5 match tokens safely', () {
      expect(
        SearchIndex.buildFtsMatchQuery(['договор', '"аренды"*', '(2026)']),
        equals('"договор"* "аренды"* "2026"*'),
      );
    });
  });
}
