import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor/note_find.dart';

void main() {
  test('finds literal, case-insensitive matches in title, checks and cells', () {
    final blocks = <Map<String, dynamic>>[
      {'type': 'text', 'text': '😀 Тест. тест.'},
      {'type': 'check', 'text': 'ТЕСТ.'},
      {'type': 'table', 'cells': [['тест.', '']]},
      {'type': 'file', 'name': 'тест.'},
    ];
    final hits = findInNote('Тест.', blocks, 'тест.');
    expect(hits.length, 5);
    expect(hits[1].start, 3);
    expect(hits[4].row, 0);
    expect(hits[4].col, 0);
    expect(findInNote('Тест!', blocks, 'Тест?'), isEmpty);
    expect(findInNote('Тест!', blocks, ''), isEmpty);
  });

  test('replace all uses original offsets and retains style metadata', () {
    final blocks = <Map<String, dynamic>>[
      {'type': 'text', 'text': 'aa aa!', 'marks': [
        {'a': 0, 'b': 2, 's': 'bold'},
        {'a': 3, 'b': 6, 's': 'italic'},
      ]},
      {'type': 'table', 'cells': [['aa']], 'cellStyles': {'0:0': {'bold': true}}},
      {'type': 'check', 'text': 'aA', 'done': true},
    ];
    final hits = findInNote('AA', blocks, 'aa');
    expect(replaceNoteHits('AA', blocks, hits, 'x'), 'x');
    expect(blocks.first['text'], 'x x!');
    expect(blocks.first['marks'], [
      {'a': 0, 'b': 1, 's': 'bold'},
      {'a': 2, 'b': 4, 's': 'italic'},
    ]);
    expect(blocks[1]['cells'][0][0], 'x');
    expect(blocks[1]['cellStyles']['0:0']['bold'], true);
    expect(blocks[2]['done'], true);
  });
}
