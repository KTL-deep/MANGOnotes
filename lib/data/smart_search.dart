import '../models.dart';
import 'smart_folder_rules.dart';

enum SearchFilterKind {
  attachments,
  documents,
  images,
  uncheckedTasks,
  checklists,
  tables,
  links,
  drawings,
  pinned,
  createdToday,
  updatedToday,
  yesterday,
  last7Days,
  last30Days,
  inTrash,
}

extension SearchFilterKindLabel on SearchFilterKind {
  String label({required bool ru}) => switch (this) {
    SearchFilterKind.attachments => ru ? 'С вложениями' : 'Attachments',
    SearchFilterKind.documents => ru ? 'С документами' : 'Documents',
    SearchFilterKind.images => ru ? 'С изображениями' : 'Images',
    SearchFilterKind.uncheckedTasks =>
      ru ? 'Невыполненные задачи' : 'Unchecked tasks',
    SearchFilterKind.checklists => ru ? 'С задачами' : 'Checklists',
    SearchFilterKind.tables => ru ? 'С таблицами' : 'Tables',
    SearchFilterKind.links => ru ? 'Со ссылками' : 'Links',
    SearchFilterKind.drawings => ru ? 'С рисунками' : 'Drawings',
    SearchFilterKind.pinned => ru ? 'Закреплённые' : 'Pinned',
    SearchFilterKind.createdToday => ru ? 'Созданные сегодня' : 'Created today',
    SearchFilterKind.updatedToday => ru ? 'Изменённые сегодня' : 'Updated today',
    SearchFilterKind.yesterday => ru ? 'Вчера' : 'Yesterday',
    SearchFilterKind.last7Days => ru ? 'За 7 дней' : 'Last 7 days',
    SearchFilterKind.last30Days => ru ? 'За 30 дней' : 'Last 30 days',
    SearchFilterKind.inTrash => ru ? 'В корзине' : 'In Trash',
  };
}

class _PhrasePattern {
  final RegExp regex;
  final SearchFilterKind filter;
  const _PhrasePattern(this.regex, this.filter);
}

/// Parsed representation of a global or list search query combining free-text
/// FTS5 terms, `#tag` filters, explicit UI chips, and natural-language RU/EN phrases.
class SmartSearchQuery {
  final String raw;
  final String textQuery;
  final List<String> terms;
  final Set<String> tags;
  final Set<SearchFilterKind> parsedFilters;
  final Set<SearchFilterKind> activeFilters;
  final bool includeTrash;

  const SmartSearchQuery({
    required this.raw,
    required this.textQuery,
    required this.terms,
    required this.tags,
    required this.parsedFilters,
    required this.activeFilters,
    required this.includeTrash,
  });

  bool get isEmpty =>
      terms.isEmpty && tags.isEmpty && activeFilters.isEmpty;

  bool get hasAnyCriteria => !isEmpty;

  static final List<_PhrasePattern> _patterns = [
    // Unchecked tasks (must precede general checklist patterns)
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:заметки\s+)?(?:с\s+)?(?:невыполненн\p{L}*|незаверш[её]нн\p{L}*|открыт\p{L}*)\s+задач\p{L}*(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.uncheckedTasks,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:notes\s+)?(?:with\s+)?(?:unchecked|incomplete|open|unfinished)\s+(?:tasks?|todos?|checklists?|items?)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.uncheckedTasks,
    ),
    // General checklists / tasks
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:заметки\s+)?(?:с\s+задачами|с\s+чек-?листами|чек-?листы|списки\s+дел)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.checklists,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:notes\s+)?(?:with|has)\s+(?:checklists?|tasks?|todos?)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.checklists,
    ),
    // Documents / PDF
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:заметки\s+)?(?:с\s+документ\p{L}*|с\s+pdf|с\s+пдф|документы)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.documents,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:notes\s+)?(?:with|has)\s+(?:documents?|docs?|pdfs?)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.documents,
    ),
    // Images / photos
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:заметки\s+)?(?:с\s+изображен\p{L}*|с\s+картинк\p{L}*|с\s+фото\p{L}*)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.images,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:notes\s+)?(?:with|has)\s+(?:images?|photos?|pictures?)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.images,
    ),
    // Attachments
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:заметки\s+)?(?:с\s+вложен\p{L}*|с\s+файл\p{L}*)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.attachments,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:notes\s+)?(?:with|has)\s+(?:attachments?|files?)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.attachments,
    ),
    // Tables
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:заметки\s+)?с\s+таблиц\p{L}*(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.tables,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:notes\s+)?(?:with|has)\s+tables?(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.tables,
    ),
    // Links
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:заметки\s+)?со?\s+ссылк\p{L}*(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.links,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:notes\s+)?(?:with|has)\s+links?(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.links,
    ),
    // Drawings
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:заметки\s+)?с\s+рисунк\p{L}*(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.drawings,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:notes\s+)?(?:with|has)\s+(?:drawings?|sketches?)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.drawings,
    ),
    // Pinned
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:закрепл[её]нн\p{L}*(?:\s+заметки)?|pinned(?:\s+notes)?)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.pinned,
    ),
    // Dates: created today / updated today / today / yesterday / week / month
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:созданн\p{L}*\s+сегодня|создано\s+сегодня|created\s+today)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.createdToday,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:измен[её]нн\p{L}*\s+сегодня|обновл[её]нн\p{L}*\s+сегодня|(?:updated|edited|modified)\s+today)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.updatedToday,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:заметки\s+за\s+сегодня|сегодня|today)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.createdToday,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:созданн\p{L}*\s+вчера|за\s+вчера|вчера|yesterday)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.yesterday,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:за\s+(?:последн\p{L}+\s+)?(?:7\s+дней|недел\p{L}*)|на\s+этой\s+неделе|last\s+7\s+days|this\s+week|past\s+week)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.last7Days,
    ),
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:за\s+(?:последн\p{L}+\s+)?(?:30\s+дней|месяц\p{L}*)|в\s+этом\s+месяце|last\s+30\s+days|this\s+month|past\s+month)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.last30Days,
    ),
    // Trash / deleted
    _PhrasePattern(
      RegExp(
        r'(?:^|\s)(?:в\s+корзине|недавно\s+удал[её]нн\p{L}*|удал[её]нн\p{L}*(?:\s+заметки)?|in\s+trash|recently\s+deleted|deleted(?:\s+notes)?)(?=$|\s)',
        caseSensitive: false,
        unicode: true,
      ),
      SearchFilterKind.inTrash,
    ),
  ];

  static SmartSearchQuery parse(
    String raw, {
    Set<SearchFilterKind> explicitFilters = const {},
    bool includeTrash = false,
  }) {
    var working = raw.trim();
    final parsedFilters = <SearchFilterKind>{};

    // 1. Extract natural-language filter phrases (RU + EN)
    for (final p in _patterns) {
      if (p.regex.hasMatch(working)) {
        parsedFilters.add(p.filter);
        working = working.replaceAll(p.regex, ' ').trim();
      }
    }

    // 2. Extract inline #tags
    final tags = <String>{};
    final tagRe = RegExp(r'(?:^|\s)(#[\p{L}\p{N}_\-/]+)', unicode: true);
    for (final m in tagRe.allMatches(working)) {
      final norm = TagUtils.normalize(m.group(1) ?? '');
      if (norm.isNotEmpty) tags.add(norm);
    }
    if (tags.isNotEmpty) {
      working = working.replaceAll(tagRe, ' ').trim();
    }

    // 3. Remove leftover bare filler words ONLY if at least one smart filter matched
    if (parsedFilters.isNotEmpty && working.isNotEmpty) {
      working = working
          .replaceAll(
            RegExp(
              r'^(?:заметки|заметка|найти|показать|notes|note|find|show)\s*$',
              caseSensitive: false,
              unicode: true,
            ),
            '',
          )
          .trim();
    }

    final activeFilters = <SearchFilterKind>{
      ...parsedFilters,
      ...explicitFilters,
    };

    final terms = working
        .split(RegExp(r'\s+'))
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList();

    return SmartSearchQuery(
      raw: raw,
      textQuery: terms.join(' '),
      terms: terms,
      tags: tags,
      parsedFilters: parsedFilters,
      activeFilters: activeFilters,
      includeTrash: includeTrash || activeFilters.contains(SearchFilterKind.inTrash),
    );
  }

  /// Checks whether [note] passes all structured filters (tags, chips, dates, trash).
  /// Free-text matching is handled separately by FTS5 / fallback ranking.
  bool matchesStructuredFilters(Note note, {DateTime? now}) {
    if (note.purged) return false;
    final trashOnly = activeFilters.contains(SearchFilterKind.inTrash);
    if (trashOnly) {
      if (note.deleted == null) return false;
    } else if (!includeTrash && note.deleted != null) {
      return false;
    }

    // Locked notes MUST NEVER leak content via search/filter matching.
    if (note.locked) return false;

    if (tags.isNotEmpty) {
      final nt = note.tagSet;
      if (!tags.every(nt.contains)) return false;
    }

    final ref = now ?? DateTime.now();
    final startOfToday = DateTime(ref.year, ref.month, ref.day);
    final startOfYesterday = startOfToday.subtract(const Duration(days: 1));
    final sevenDaysAgo = ref.subtract(const Duration(days: 7));
    final thirtyDaysAgo = ref.subtract(const Duration(days: 30));

    for (final f in activeFilters) {
      switch (f) {
        case SearchFilterKind.inTrash:
          if (note.deleted == null) return false;
        case SearchFilterKind.pinned:
          if (!note.pinned) return false;
        case SearchFilterKind.attachments:
          if (!_hasAnyAttachment(note)) return false;
        case SearchFilterKind.documents:
          if (!_hasDocument(note)) return false;
        case SearchFilterKind.images:
          if (!_hasImage(note)) return false;
        case SearchFilterKind.uncheckedTasks:
          if (!_hasUncheckedTask(note)) return false;
        case SearchFilterKind.checklists:
          if (!note.blocks.any((b) => b['type'] == 'check')) return false;
        case SearchFilterKind.tables:
          if (!note.blocks.any((b) => b['type'] == 'table')) return false;
        case SearchFilterKind.links:
          if (!note.blocks.any((b) => b['type'] == 'link')) return false;
        case SearchFilterKind.drawings:
          if (!note.blocks.any((b) => b['type'] == 'drawing')) return false;
        case SearchFilterKind.createdToday:
          if (note.created < startOfToday.millisecondsSinceEpoch) return false;
        case SearchFilterKind.updatedToday:
          if (note.updated < startOfToday.millisecondsSinceEpoch) return false;
        case SearchFilterKind.yesterday:
          final c = note.created;
          final u = note.updated;
          final s = startOfYesterday.millisecondsSinceEpoch;
          final e = startOfToday.millisecondsSinceEpoch;
          final ok = (c >= s && c < e) || (u >= s && u < e);
          if (!ok) return false;
        case SearchFilterKind.last7Days:
          final ms = sevenDaysAgo.millisecondsSinceEpoch;
          if (note.created < ms && note.updated < ms) return false;
        case SearchFilterKind.last30Days:
          final ms = thirtyDaysAgo.millisecondsSinceEpoch;
          if (note.created < ms && note.updated < ms) return false;
      }
    }
    return true;
  }

  static bool _hasAnyAttachment(Note n) => n.blocks.any(
    (b) => b['type'] == 'file' || b['type'] == 'drawing' || b['type'] == 'link',
  );

  static bool _hasDocument(Note n) => n.blocks.any((b) {
    if (b['type'] != 'file') return false;
    final name = (b['name'] as String? ?? '').toLowerCase();
    return name.endsWith('.pdf') ||
        name.endsWith('.doc') ||
        name.endsWith('.docx') ||
        name.endsWith('.txt') ||
        name.endsWith('.rtf') ||
        name.endsWith('.md') ||
        name.endsWith('.xls') ||
        name.endsWith('.xlsx') ||
        name.endsWith('.ppt') ||
        name.endsWith('.pptx');
  });

  static bool _hasImage(Note n) => n.blocks.any((b) {
    if (b['type'] != 'file') return false;
    final name = (b['name'] as String? ?? '').toLowerCase();
    return name.endsWith('.png') ||
        name.endsWith('.jpg') ||
        name.endsWith('.jpeg') ||
        name.endsWith('.webp') ||
        name.endsWith('.gif') ||
        name.endsWith('.bmp');
  });

  static bool _hasUncheckedTask(Note n) =>
      n.blocks.any((b) => b['type'] == 'check' && b['done'] != true);
}

class TextMatchRange {
  final int start;
  final int end;
  const TextMatchRange(this.start, this.end);
}

class SearchHighlightHelper {
  /// Returns sorted, non-overlapping match intervals in [text] for [terms].
  static List<TextMatchRange> findRanges(
    String text,
    List<String> terms, {
    bool caseSensitive = false,
  }) {
    if (text.isEmpty || terms.isEmpty) return const [];
    final haystack = caseSensitive ? text : text.toLowerCase();
    final needles = terms
        .map((t) => caseSensitive ? t : t.toLowerCase())
        .where((t) => t.isNotEmpty)
        .toSet()
        .toList();
    if (needles.isEmpty) return const [];

    final raw = <TextMatchRange>[];
    for (final needle in needles) {
      int start = 0;
      while (true) {
        final idx = haystack.indexOf(needle, start);
        if (idx < 0) break;
        raw.add(TextMatchRange(idx, idx + needle.length));
        start = idx + needle.length;
      }
    }
    if (raw.isEmpty) return const [];
    raw.sort((a, b) {
      final c = a.start.compareTo(b.start);
      return c != 0 ? c : b.end.compareTo(a.end);
    });
    final merged = <TextMatchRange>[raw.first];
    for (int i = 1; i < raw.length; i++) {
      final prev = merged.last;
      final cur = raw[i];
      if (cur.start <= prev.end) {
        if (cur.end > prev.end) {
          merged[merged.length - 1] = TextMatchRange(prev.start, cur.end);
        }
      } else {
        merged.add(cur);
      }
    }
    return merged;
  }

  /// Extracts a compact contextual snippet centered around the first matching term.
  static String extractSnippet(
    String source,
    List<String> terms, {
    int maxChars = 150,
  }) {
    final normalized = source.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty) return '';
    if (terms.isEmpty) {
      return normalized.length <= maxChars
          ? normalized
          : '${normalized.substring(0, maxChars - 1)}…';
    }
    final ranges = findRanges(normalized, terms);
    if (ranges.isEmpty) {
      return normalized.length <= maxChars
          ? normalized
          : '${normalized.substring(0, maxChars - 1)}…';
    }
    final first = ranges.first;
    final half = (maxChars - (first.end - first.start)) ~/ 2;
    int start = (first.start - half).clamp(0, normalized.length);
    int end = (start + maxChars).clamp(0, normalized.length);
    if (end == normalized.length && end - start < maxChars) {
      start = (end - maxChars).clamp(0, normalized.length);
    }
    // Snap to nearby word boundary when possible.
    if (start > 0) {
      final sp = normalized.indexOf(' ', start);
      if (sp > start && sp - start < 14 && sp < first.start) start = sp + 1;
    }
    if (end < normalized.length) {
      final sp = normalized.lastIndexOf(' ', end);
      if (sp > first.end && end - sp < 14) end = sp;
    }
    final prefix = start > 0 ? '…' : '';
    final suffix = end < normalized.length ? '…' : '';
    return '$prefix${normalized.substring(start, end).trim()}$suffix';
  }
}
