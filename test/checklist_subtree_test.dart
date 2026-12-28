import 'dart:convert';
import 'package:folio/editor/list_table_utils.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> item(
  String id,
  int indent, {
  String type = 'text',
  bool done = false,
  String? list,
}) => {
  'id': id,
  'type': type,
  'indent': indent,
  'text': id,
  if (type == 'check') 'done': done,
  if (list != null) 'list': list,
  'marks': <Map<String, dynamic>>[],
};

void main() {
  test(
    'Completion stops at peers, respects nested checks and never writes marks',
    () {
      final blocks = [
        item('parent', 0, type: 'check', done: true),
        item('number', 1, list: 'number'),
        item('child', 1, type: 'check'),
        item('subtext', 2),
        item('self_done', 2, type: 'check', done: true),
        item('self_child', 3, list: 'bullet'),
        item('sibling', 0, type: 'check'),
        item('peer_child', 1),
        item('ordinary', 0),
        item('ordinary_indent', 1),
      ];
      blocks[3]['marks'] = [
        {'a': 0, 'b': 3, 's': 'strike'},
      ];
      final before = jsonEncode(blocks);
      expect(ChecklistUtils.completedTextIds(blocks), {
        'parent',
        'number',
        'child',
        'subtext',
        'self_done',
        'self_child',
      });
      expect(jsonEncode(blocks), before);
      blocks.first['done'] = false;
      expect(ChecklistUtils.completedTextIds(blocks), {
        'self_done',
        'self_child',
      });
      expect(blocks[2]['done'], false);
      expect(blocks[3]['marks'], [
        {'a': 0, 'b': 3, 's': 'strike'},
      ]);
    },
  );

  test(
    'Auto-sort preserves contiguous mixed-format subtree and stable neighbors',
    () {
      final blocks = [
        item('header', 0),
        item('done', 0, type: 'check', done: true),
        item('number', 1, list: 'number'),
        item('text', 2),
        item('child', 1, type: 'check'),
        item('deep', 2, list: 'bullet'),
        item('next', 0, type: 'check'),
        item('nextChild', 1, list: 'bullet'),
        item('boundary', 0),
        item('after', 0, type: 'check'),
      ];
      expect(ChecklistUtils.sortContiguousRun(blocks, 1), true);
      expect(blocks.map((b) => b['id']), [
        'header',
        'next',
        'nextChild',
        'done',
        'number',
        'text',
        'child',
        'deep',
        'boundary',
        'after',
      ]);
      expect(ChecklistUtils.completedTextIds(blocks), {
        'done',
        'number',
        'text',
        'child',
        'deep',
      });
      expect(blocks[6]['done'], false);
      expect(ChecklistUtils.sortContiguousRun(blocks, 3), false);
    },
  );

  test('Nested sort is limited to neighboring tasks under the same parent', () {
    final blocks = [
      item('parent', 0, type: 'check'),
      item('done', 1, type: 'check', done: true),
      item('detail', 2),
      item('todo', 1, type: 'check'),
      item('ordinary', 1),
      item('other', 0, type: 'check'),
      item('otherChild', 1, type: 'check'),
    ];
    expect(ChecklistUtils.sortContiguousRun(blocks, 1), true);
    expect(blocks.map((b) => b['id']), [
      'parent',
      'todo',
      'done',
      'detail',
      'ordinary',
      'other',
      'otherChild',
    ]);
  });
}
