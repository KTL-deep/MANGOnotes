import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/note_search_index.dart';
import 'package:folio/database.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';

class _WithoutFts extends NoteDatabase {
  @override
  Future<void> open(String directory, {bool searchOnly = false}) async {
    throw UnsupportedError('Disable FTS for the exact baseline');
  }
}

List<Note> _corpus(int size) {
  const paragraph =
      'Наблюдения по городской среде и доступности. Записки по работе группы и согласованию. ';
  return List.generate(size, (i) {
    final note = Note(
      id: 'benchmark-$i',
      title: 'Рабочая запись $i',
      updated: i,
      locked: i % 23 == 0,
      deleted: i % 97 == 13 ? i : null,
      blocks: [
        {
          'type': 'text',
          'text': [
            paragraph * (i % 5 == 0 ? 101 : 2),
            if (i % 7 == 0) 'Туристический маршрут у моста',
            if (i % 17 == 0) 'Приозёрск план на север',
            if (i % 13 == 0) 'Версия20 архив-раздел а7Яб чертёж',
            if (i % 31 == 0) 'Каталог жилищных событий: rare2026',
          ].join(' '),
        },
      ],
    );
    // Exercises the same immutable/deferred body path as a reopened library.
    return Note.fromStorage(jsonEncode(note.json()));
  });
}

const _queries = [
  'турист',
  'ПРИОЗЁРСК',
  'план север',
  'версия20',
  'НЕВЕРНЫЙ',
  'маршрут',
  'марш',
  'а7Яб',
  'чертёж',
  'каталог rare2026',
];

double _percentile(List<int> values, double p) {
  final sorted = [...values]..sort();
  return sorted[math.max(0, (sorted.length * p).ceil() - 1)] / 1000;
}

({List<Note> notes, int us}) _search(Library library, String query) {
  final time = Stopwatch()..start();
  final notes = library.visible(SystemFolders.all, query);
  return (notes: notes, us: time.elapsedMicroseconds);
}

Future<({List<Note> notes, int us, int settledUs})> _firstSearch(
  Library library,
  String query,
) async {
  final ready = Completer<void>();
  void markReady() {
    if (!ready.isCompleted) ready.complete();
  }

  library.addListener(markReady);
  final time = Stopwatch()..start();
  try {
    final first = _search(library, query);
    await ready.future.timeout(const Duration(seconds: 15));
    return (
      notes: first.notes,
      us: first.us,
      settledUs: time.elapsedMicroseconds,
    );
  } finally {
    library.removeListener(markReady);
  }
}

List<String> _ids(List<Note> notes) => notes.map((n) => n.id).toList();

void main() {
  for (final size in [1000, 10000]) {
    test(
      'Russian search: $size predominantly Cyrillic notes',
      () async {
        final corpus = _corpus(size);
        final index = NoteSearchIndex();
        final app = Library(searchIndex: index)..notes.addAll(corpus);
        final exact = Library(
          searchIndex: NoteSearchIndex(database: _WithoutFts.new),
        )..notes.addAll(corpus);
        addTearDown(app.dispose);
        addTearDown(exact.dispose);
        final coldExact = <int>[];
        final coldApp = <int>[];
        final settle = <int>[];
        final warmExact = <int>[];
        final warmApp = <int>[];

        // Warm the Dart VM itself; "cold" below means a cleared note index.
        for (final query in _queries) {
          _search(exact, query);
        }
        for (var round = 0; round < 2; round++) {
          for (final query in _queries) {
            index.clear();
            final baseline = _search(exact, query);
            final cold = await _firstSearch(app, query);
            expect(
              _ids(cold.notes),
              _ids(baseline.notes),
              reason: 'cold $query',
            );
            coldExact.add(baseline.us);
            coldApp.add(cold.us);
            settle.add(cold.settledUs);
            for (var trial = 0; trial < 5; trial++) {
              final a = trial.isEven ? app : exact;
              final b = trial.isEven ? exact : app;
              final first = _search(a, query);
              final second = _search(b, query);
              final warmed = trial.isEven ? first : second;
              final scan = trial.isEven ? second : first;
              expect(
                _ids(warmed.notes),
                _ids(scan.notes),
                reason: 'warm $query',
              );
              warmApp.add(warmed.us);
              warmExact.add(scan.us);
            }
          }
        }
        String stats(List<int> xs) =>
            '${_percentile(xs, .5).toStringAsFixed(2)}/'
            '${_percentile(xs, .95).toStringAsFixed(2)} ms';
        // Printing measurements is intentional; timings are not CI assertions.
        // ignore: avoid_print
        print(
          'n=$size deferred=${corpus.where((n) => n.isBodyDeferred).length} '
          '(median/p95) first-scan=${stats(coldExact)} '
          'first-app=${stats(coldApp)} index-ready=${stats(settle)} '
          'repeat-scan=${stats(warmExact)} repeat-app=${stats(warmApp)}',
        );
      },
      skip: !Platform.isLinux,
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
