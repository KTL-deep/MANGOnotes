import 'dart:async';

import '../database.dart';
import '../models.dart';

typedef _Snapshot = ({Note note, String title, String tags});

/// SQLite narrows candidates only. Dart still decides exact substring matches.
/// Index only immutable serialized bodies: accessing the mutable editor body
/// makes that note fall back to Dart automatically, including same-tick edits.
class NoteSearchIndex {
  NoteSearchIndex({NoteDatabase Function()? database})
    : _makeDatabase = database ?? NoteDatabase.new;

  static final _safeAsciiTerm = RegExp(r'^[a-z0-9]{3,64}$');
  static final _safeTrigramTerm = RegExp(r'^[a-z0-9а-яё]{3,64}$');

  final NoteDatabase Function() _makeDatabase;
  final _indexed = <String, _Snapshot>{};
  NoteDatabase? _db;
  bool _busy = false;
  bool _ready = false;
  bool _unsupported = false;
  int _epoch = 0;
  String? _word;
  Set<String>? _hits;

  void clear() {
    _epoch++;
    _db?.close();
    _db = null;
    _ready = false;
    _indexed.clear();
    _hits = null;
    _word = null;
  }

  bool _eligible(Note n) =>
      n.isBodyDeferred && !n.locked && !n.purged && n.deleted == null;

  bool Function(Note)? lookup(
    List<Note> notes,
    List<String> terms,
    void Function() onReady,
  ) {
    if (_unsupported || notes.length < 50) return null;
    // Dart already lowercases both the query and the indexed text. A quoted
    // case-sensitive trigram phrase is only a negative prefilter. Limit it to
    // contiguous BMP alphanumerics; punctuation, short terms and combining
    // marks still go through exact Dart matching.
    final word =
        terms.where(_safeAsciiTerm.hasMatch).firstOrNull ??
        terms.where(_safeTrigramTerm.hasMatch).firstOrNull;
    if (word == null) return null;
    if (_word == word && _hits != null) {
      final hits = _hits!;
      return (note) {
        final saved = _indexed[note.id];
        return saved != null &&
            identical(saved.note, note) &&
            _eligible(note) &&
            note.title == saved.title &&
            note.tags == saved.tags &&
            !hits.contains(note.id);
      };
    }
    if (!_busy) {
      _busy = true;
      unawaited(_prepare(notes.toList(), word, _epoch, onReady));
    }
    return null;
  }

  Future<void> _prepare(
    List<Note> notes,
    String word,
    int epoch,
    void Function() onReady,
  ) async {
    bool notify = false;
    try {
      if (!_ready) {
        final db = _db = _makeDatabase();
        await db.open('', searchOnly: true);
        if (epoch != _epoch) {
          db.close();
          return;
        }
        await db.execute(
          "CREATE VIRTUAL TABLE note_search USING fts5(id UNINDEXED, body, tokenize='trigram case_sensitive 1')",
        );
        var budget = 2000000;
        var count = 0;
        for (final note in notes) {
          if (epoch != _epoch) return;
          if (!_eligible(note)) continue;
          if (count++ % 8 == 0) await Future<void>.delayed(Duration.zero);
          if (epoch != _epoch) return;
          if (!_eligible(note)) continue;
          final plain = note.plain.toLowerCase();
          if (plain.length > 32768 ||
              plain.length > budget ||
              plain.contains('\u0000') ||
              note.id.contains('\u0000'))
            continue;
          final snapshot = (note: note, title: note.title, tags: note.tags);
          final id = NoteDatabase.quote(note.id);
          final body = NoteDatabase.quote(plain);
          await db.execute('INSERT INTO note_search VALUES ($id, $body)');
          if (epoch != _epoch) return;
          _indexed[note.id] = snapshot;
          budget -= plain.length;
        }
        _ready = true;
      }
      final hits = await _db!.query(
        "SELECT id FROM note_search WHERE body MATCH '\"$word\"'",
      );
      if (epoch == _epoch) {
        _word = word;
        _hits = hits.toSet();
        notify = true;
      }
    } catch (_) {
      if (epoch == _epoch) {
        _unsupported = true;
        clear();
      }
    } finally {
      _busy = false;
    }
    if (notify) onReady();
  }
}
