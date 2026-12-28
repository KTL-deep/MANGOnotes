import 'package:folio/io/markdown_importer.dart';
import 'package:folio/io/note_exporter.dart';
import 'package:folio/models.dart';
import 'package:flutter_test/flutter_test.dart';

const standardDocument = '''
# Standard Markdown fixture

-- Literal text

- Hyphen bullet
* Star bullet
+ Plus bullet
1. Numbered
- [ ] Pending
  + [x] Nested completed
* [ ] Star pending
+ [X] Plus completed
- [x] **Bold completed**

## Section

> Quote
''';

List<Map<String, dynamic>> semantics(List<Map<String, dynamic>> blocks) => [
  for (final b in blocks)
    {
      'text': b['text'],
      'type': b['type'],
      'list': const ['dash', 'bullet'].contains(b['list'])
          ? 'bullet'
          : b['list'],
      'done': b['type'] == 'check' ? b['done'] : null,
      'indent': b['indent'] ?? 0,
      'quote': b['quote'] == true,
      'marks': b['marks'] ?? [],
    },
];

void main() {
  test('Literal double hyphen is not recognized as Markdown task syntax', () {
    expect(MarkdownImporter.parseClipboard('-- Literal text'), isNull);
    final imported = MarkdownImporter.parse(
      '-- Literal text',
      asFragment: true,
    );
    expect(imported.blocks.single['text'], '-- Literal text');
    expect(imported.blocks.single['type'], 'text');
    expect(imported.blocks.single['list'], isNull);
    expect(imported.blocks.single['done'], isNull);
  });

  test(
    'Standard GFM bullet/task import and export round trip preserves semantics',
    () {
      final parsed = MarkdownImporter.parse(standardDocument.trimLeft());
      expect(parsed.title, 'Standard Markdown fixture');
      final blocks = parsed.blocks;
      expect(blocks.map((b) => b['text']), [
        '-- Literal text',
        'Hyphen bullet',
        'Star bullet',
        'Plus bullet',
        'Numbered',
        'Pending',
        'Nested completed',
        'Star pending',
        'Plus completed',
        'Bold completed',
        'Section',
        'Quote',
      ]);
      expect(blocks.map((b) => b['type']), [
        'text',
        'text',
        'text',
        'text',
        'text',
        'check',
        'check',
        'check',
        'check',
        'check',
        'text',
        'text',
      ]);
      for (final i in [1, 2, 3]) {
        expect(blocks[i]['list'], anyOf('bullet', 'dash'));
      }
      expect(blocks[4]['list'], 'number');
      expect(blocks.sublist(5, 10).map((b) => b['done']), [
        false,
        true,
        false,
        true,
        true,
      ]);
      expect(blocks[6]['indent'], 1);
      expect(
        blocks[9]['marks'],
        contains(equals({'a': 0, 'b': 14, 's': 'bold'})),
      );
      expect(blocks[11]['quote'], true);
      final exported = NoteExporter.toMarkdown(
        Note(
          id: 'standard-roundtrip',
          title: parsed.title,
          tags: parsed.tags,
          blocks: blocks,
        ),
      );
      expect(exported, contains('-- Literal text'));
      expect(exported, contains('- [ ] Pending'));
      expect(exported, contains('  - [x] Nested completed'));
      expect(exported, contains('- [ ] Star pending'));
      expect(exported, contains('- [x] Plus completed'));
      expect(exported, contains('- [x] **Bold completed**'));
      final again = MarkdownImporter.parse(exported);
      expect(again.title, parsed.title);
      expect(semantics(again.blocks), semantics(blocks));
    },
  );

  test(
    'Mixed clipboard standard syntax does not reinterpret literal double hyphen',
    () {
      final fragment = MarkdownImporter.parseClipboard(
        '-- literal\n+ list\n* [ ] waiting\n+ [x] completed',
      )!;
      expect(fragment.map((b) => b['text']), [
        '-- literal',
        'list',
        'waiting',
        'completed',
      ]);
      expect(fragment.map((b) => b['type']), [
        'text',
        'text',
        'check',
        'check',
      ]);
      expect(fragment.first['list'], isNull);
      expect(fragment[1]['list'], 'bullet');
      expect(fragment[2]['done'], false);
      expect(fragment[3]['done'], true);
    },
  );
}
