import 'dart:convert';
import '../models.dart';

/// Pure tag parsing, normalization, autocomplete, rename, merge, delete,
/// and plain-text conversion utilities.
class TagUtils {
  /// Matches `#tag` tokens supporting Unicode letters (including Cyrillic),
  /// digits, hyphens, and underscores, preceded by start-of-string or a delimiter.
  static final RegExp tagMatchPattern = RegExp(
    r'(^|[^\p{L}\p{N}_-])(#[\p{L}\p{N}_-]+)',
    unicode: true,
  );

  static final RegExp validTagChars = RegExp(
    r'[\p{L}\p{N}_-]+',
    unicode: true,
  );

  /// Normalizes user input into a canonical `#tag` (lowercase) or empty string.
  static String normalize(String raw) {
    final cleaned = raw.trim().replaceFirst(RegExp(r'^#+'), '');
    final m = validTagChars.firstMatch(cleaned);
    if (m == null) return '';
    return '#${m.group(0)!.toLowerCase()}';
  }

  /// Extracts all unique normalized `#tags` from [text].
  static Set<String> extract(String text) => tagMatchPattern
      .allMatches(text)
      .map((m) => m.group(2)!.toLowerCase())
      .toSet();

  /// Replaces every occurrence of [oldTag] with [newTag] in [text], deduplicating
  /// adjacent/whitespace-only tag lists cleanly.
  static String renameInString(
    String text,
    String oldTag,
    String newTag, {
    bool isTagListField = false,
  }) {
    final oldNorm = normalize(oldTag);
    final newNorm = normalize(newTag);
    if (oldNorm.isEmpty || newNorm.isEmpty || oldNorm == newNorm) return text;
    if (isTagListField) {
      final list = <String>[];
      final seen = <String>{};
      for (final m in tagMatchPattern.allMatches(text)) {
        final raw = m.group(2)!;
        final lower = raw.toLowerCase();
        final next = lower == oldNorm ? newNorm : lower;
        if (seen.add(next)) list.add(next);
      }
      return list.join(' ');
    }
    return text.replaceAllMapped(tagMatchPattern, (m) {
      final prefix = m.group(1)!;
      final token = m.group(2)!;
      if (token.toLowerCase() == oldNorm) {
        return '$prefix$newNorm';
      }
      return m.group(0)!;
    });
  }

  /// Removes every occurrence of [tag] from [text].
  static String removeFromString(
    String text,
    String tag, {
    bool isTagListField = false,
  }) {
    final norm = normalize(tag);
    if (norm.isEmpty) return text;
    if (isTagListField) {
      final list = <String>[];
      final seen = <String>{};
      for (final m in tagMatchPattern.allMatches(text)) {
        final lower = m.group(2)!.toLowerCase();
        if (lower != norm && seen.add(lower)) list.add(lower);
      }
      return list.join(' ');
    }
    final replaced = text.replaceAllMapped(tagMatchPattern, (m) {
      final prefix = m.group(1)!;
      final token = m.group(2)!;
      if (token.toLowerCase() == norm) {
        return prefix;
      }
      return m.group(0)!;
    });
    return replaced.replaceAll(RegExp(r'[ \t]{2,}'), ' ').trimRight();
  }

  /// Converts every `#tag` occurrence into plain text (`tag` without `#`).
  static String convertToPlainInString(String text, String tag) {
    final norm = normalize(tag);
    if (norm.isEmpty) return text;
    return text.replaceAllMapped(tagMatchPattern, (m) {
      final prefix = m.group(1)!;
      final token = m.group(2)!;
      if (token.toLowerCase() == norm) {
        return '$prefix${token.substring(1)}';
      }
      return m.group(0)!;
    });
  }

  /// Returns matching tag autocomplete suggestions for [prefix].
  static List<String> suggestions(
    Iterable<String> allTags,
    String prefix, {
    Set<String> exclude = const {},
    int limit = 8,
  }) {
    final q = prefix.trim().toLowerCase().replaceFirst(RegExp(r'^#+'), '');
    final excluded = exclude.map((t) => t.toLowerCase()).toSet();
    final starts = <String>[];
    final contains = <String>[];
    for (final raw in allTags) {
      final norm = raw.toLowerCase();
      if (excluded.contains(norm)) continue;
      final bare = norm.startsWith('#') ? norm.substring(1) : norm;
      if (q.isEmpty || bare.startsWith(q)) {
        starts.add(norm);
      } else if (bare.contains(q)) {
        contains.add(norm);
      }
    }
    starts.sort();
    contains.sort();
    return [...starts, ...contains].take(limit).toList();
  }

  /// Creates a valid `#tag` slug from a folder name (for folder -> smart folder conversion).
  static String slugForFolderName(String name) {
    final collapsed = name
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'[^\p{L}\p{N}_-]', unicode: true), '');
    if (collapsed.isEmpty) return '#folder';
    return '#$collapsed';
  }
}

/// Logical combinator for smart folder conditions.
enum SmartMatchMode { all, any }

/// Supported filter dimensions for smart folders.
enum SmartConditionType {
  tag,
  keyword,
  titleContains,
  created,
  updated,
  folder,
  hasAttachments,
  attachmentType,
  hasLinks,
  hasTable,
  hasDrawing,
  hasChecklist,
  checklistCompleted,
  checklistIncomplete,
  quickNote,
  pinned,
  locked,
}

/// Relative or range date matcher for `created` / `updated` conditions.
class SmartDateFilter {
  /// Relative preset: `today`, `yesterday`, `last7days`, `last30days`,
  /// `thisMonth`, `thisYear`, `lastNDays`, or `range`.
  final String mode;
  final int? days;
  final int? fromMs;
  final int? toMs;

  const SmartDateFilter({
    this.mode = 'last7days',
    this.days,
    this.fromMs,
    this.toMs,
  });

  factory SmartDateFilter.fromJson(Map<String, dynamic> j) => SmartDateFilter(
    mode: (j['mode'] as String?) ?? 'last7days',
    days: (j['days'] as num?)?.toInt(),
    fromMs: (j['fromMs'] as num?)?.toInt(),
    toMs: (j['toMs'] as num?)?.toInt(),
  );

  Map<String, dynamic> toJson() => {
    'mode': mode,
    if (days != null) 'days': days,
    if (fromMs != null) 'fromMs': fromMs,
    if (toMs != null) 'toMs': toMs,
  };

  bool matches(int timestampMs, DateTime now) {
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final startOfToday = DateTime(now.year, now.month, now.day);
    switch (mode) {
      case 'today':
        return !dt.isBefore(startOfToday);
      case 'yesterday':
        final startOfYesterday = startOfToday.subtract(const Duration(days: 1));
        return !dt.isBefore(startOfYesterday) && dt.isBefore(startOfToday);
      case 'last7days':
        final cutoff = startOfToday.subtract(const Duration(days: 6));
        return !dt.isBefore(cutoff);
      case 'last30days':
        final cutoff = startOfToday.subtract(const Duration(days: 29));
        return !dt.isBefore(cutoff);
      case 'thisMonth':
        return dt.year == now.year && dt.month == now.month;
      case 'thisYear':
        return dt.year == now.year;
      case 'lastNDays':
        final n = (days ?? 7).clamp(1, 3650);
        final cutoff = startOfToday.subtract(Duration(days: n - 1));
        return !dt.isBefore(cutoff);
      case 'range':
        if (fromMs != null && timestampMs < fromMs!) return false;
        if (toMs != null && timestampMs > toMs!) return false;
        return true;
      default:
        return true;
    }
  }
}

/// Single filter condition inside a [SmartFolderRule].
class SmartCondition {
  final SmartConditionType type;

  /// When true, inverts the condition (e.g., "does not have tag", "is not pinned").
  final bool negate;

  /// Generic value: `#tag` or `'*'` (any tag), folder ID, or attachment category.
  final String? value;

  /// Date filter for `created` / `updated`.
  final SmartDateFilter? date;

  const SmartCondition({
    required this.type,
    this.negate = false,
    this.value,
    this.date,
  });

  factory SmartCondition.fromJson(Map<String, dynamic> j) {
    final typeName = (j['type'] as String?) ?? 'tag';
    final type = SmartConditionType.values.firstWhere(
      (e) => e.name == typeName,
      orElse: () => SmartConditionType.tag,
    );
    return SmartCondition(
      type: type,
      negate: j['negate'] == true,
      value: j['value'] as String?,
      date: j['date'] is Map
          ? SmartDateFilter.fromJson(Map<String, dynamic>.from(j['date']))
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'type': type.name,
    if (negate) 'negate': true,
    if (value != null) 'value': value,
    if (date != null) 'date': date!.toJson(),
  };

  SmartCondition copyWith({
    SmartConditionType? type,
    bool? negate,
    String? value,
    SmartDateFilter? date,
  }) => SmartCondition(
    type: type ?? this.type,
    negate: negate ?? this.negate,
    value: value ?? this.value,
    date: date ?? this.date,
  );

  bool matches(
    Note n,
    DateTime now, {
    Map<String, Set<String>>? folderDescendants,
  }) {
    final raw = _matchesPositive(
      n,
      now,
      folderDescendants: folderDescendants,
    );
    // Protected notes never satisfy content-based checks (even negated) to prevent leaking info.
    if (n.locked && _isContentCondition(type)) return false;
    return negate ? !raw : raw;
  }

  static bool _isContentCondition(SmartConditionType t) => switch (t) {
    SmartConditionType.tag ||
    SmartConditionType.keyword ||
    SmartConditionType.titleContains ||
    SmartConditionType.hasAttachments ||
    SmartConditionType.attachmentType ||
    SmartConditionType.hasLinks ||
    SmartConditionType.hasTable ||
    SmartConditionType.hasDrawing ||
    SmartConditionType.hasChecklist ||
    SmartConditionType.checklistCompleted ||
    SmartConditionType.checklistIncomplete => true,
    _ => false,
  };

  static bool _matchesAnyKeyword(String haystack, String? rawQuery) {
    final q = (rawQuery ?? '').trim();
    if (q.isEmpty) return false;
    final lower = haystack.toLowerCase();
    final terms = q
        .split(RegExp(r'[,;\n]+'))
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toList();
    if (terms.isEmpty) return false;
    return terms.any((term) => lower.contains(term));
  }

  bool _matchesPositive(
    Note n,
    DateTime now, {
    Map<String, Set<String>>? folderDescendants,
  }) {
    switch (type) {
      case SmartConditionType.tag:
        final v = (value ?? '*').trim().toLowerCase();
        if (v == '*') return n.tagSet.isNotEmpty;
        if (v.isEmpty) return false;
        final norm = TagUtils.normalize(v);
        return norm.isNotEmpty && n.tagSet.contains(norm);
      case SmartConditionType.keyword:
        final corpus = '${n.effectiveTitle}\n${n.plain}\n${n.tags}';
        return _matchesAnyKeyword(corpus, value);
      case SmartConditionType.titleContains:
        return _matchesAnyKeyword(n.effectiveTitle, value);
      case SmartConditionType.created:
        return (date ?? const SmartDateFilter()).matches(n.created, now);
      case SmartConditionType.updated:
        return (date ?? const SmartDateFilter()).matches(n.updated, now);
      case SmartConditionType.folder:
        final fid = value ?? SystemFolders.notes;
        if (fid == SystemFolders.all) return true;
        final family = folderDescendants?[fid];
        if (family != null) return family.contains(n.folder);
        return n.folder == fid;
      case SmartConditionType.hasAttachments:
        return n.blocks.any(
          (b) => SmartFolderRule.attachmentCategory(b) != null,
        );
      case SmartConditionType.attachmentType:
        final cat = (value ?? 'image').toLowerCase();
        return n.blocks.any((b) => SmartFolderRule.attachmentCategory(b) == cat);
      case SmartConditionType.hasLinks:
        return n.blocks.any((b) {
          if (b['type'] == 'link') return true;
          if (SmartFolderRule.attachmentCategory(b) == 'link') return true;
          final marks = b['marks'] as List? ?? const [];
          return marks.any((m) {
            final s = (m is Map ? m['s'] : null)?.toString() ?? '';
            return s.startsWith('link:') || s.startsWith('note:');
          });
        });
      case SmartConditionType.hasTable:
        return n.blocks.any((b) => b['type'] == 'table');
      case SmartConditionType.hasDrawing:
        return n.blocks.any((b) => b['type'] == 'drawing');
      case SmartConditionType.hasChecklist:
        return n.blocks.any((b) => b['type'] == 'check');
      case SmartConditionType.checklistCompleted:
        return n.blocks.any((b) => b['type'] == 'check' && b['done'] == true);
      case SmartConditionType.checklistIncomplete:
        return n.blocks.any((b) => b['type'] == 'check' && b['done'] != true);
      case SmartConditionType.quickNote:
        return n.folder == SystemFolders.quickNotes || n.source == 'quick';
      case SmartConditionType.pinned:
        return n.pinned;
      case SmartConditionType.locked:
        return n.locked;
    }
  }
}

/// Complete smart folder filter specification with AND/OR logic and full
/// backward compatibility with legacy single-string rules (`pinned`, `checklist`,
/// `attachments`, `locked`, `quick`, `math`, `#tag`).
class SmartFolderRule {
  final SmartMatchMode match;
  final List<SmartCondition> conditions;

  const SmartFolderRule({
    this.match = SmartMatchMode.all,
    required this.conditions,
  });

  /// Parses either a v2 JSON rule or a legacy string rule.
  static SmartFolderRule parse(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const SmartFolderRule(conditions: []);
    }
    final trimmed = raw.trim();
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, dynamic>) {
          final mode = decoded['match'] == 'any'
              ? SmartMatchMode.any
              : SmartMatchMode.all;
          final list = (decoded['conditions'] as List? ?? const [])
              .whereType<Map>()
              .map((m) => SmartCondition.fromJson(Map<String, dynamic>.from(m)))
              .toList();
          return SmartFolderRule(match: mode, conditions: list);
        }
      } catch (_) {
        // Fall through to legacy string parser
      }
    }
    // Legacy string rules
    return switch (trimmed) {
      'pinned' => const SmartFolderRule(
        conditions: [SmartCondition(type: SmartConditionType.pinned)],
      ),
      'checklist' => const SmartFolderRule(
        conditions: [SmartCondition(type: SmartConditionType.hasChecklist)],
      ),
      'attachments' => const SmartFolderRule(
        conditions: [SmartCondition(type: SmartConditionType.hasAttachments)],
      ),
      'locked' => const SmartFolderRule(
        conditions: [SmartCondition(type: SmartConditionType.locked)],
      ),
      'quick' => const SmartFolderRule(
        conditions: [SmartCondition(type: SmartConditionType.quickNote)],
      ),
      'math' => const SmartFolderRule(
        conditions: [
          SmartCondition(
            type: SmartConditionType.folder,
            value: SystemFolders.mathNotes,
          ),
        ],
      ),
      _ => SmartFolderRule(
        conditions: [
          SmartCondition(
            type: SmartConditionType.tag,
            value: TagUtils.normalize(trimmed),
          ),
        ],
      ),
    };
  }

  String encode() => jsonEncode({
    'v': 2,
    'match': match.name,
    'conditions': [for (final c in conditions) c.toJson()],
  });

  /// True if this rule contains an explicit `locked` condition so locked notes
  /// should be allowed into the smart folder evaluation pipeline.
  bool get allowsLockedNotes =>
      conditions.any((c) => c.type == SmartConditionType.locked);

  bool matches(
    Note n, {
    DateTime? now,
    Map<String, Set<String>>? folderDescendants,
  }) {
    if (conditions.isEmpty) return false;
    final clock = now ?? DateTime.now();
    if (n.locked && !allowsLockedNotes) return false;
    if (match == SmartMatchMode.all) {
      return conditions.every(
        (c) => c.matches(n, clock, folderDescendants: folderDescendants),
      );
    }
    return conditions.any(
      (c) => c.matches(n, clock, folderDescendants: folderDescendants),
    );
  }

  SmartFolderRule renameTag(String oldTag, String newTag) {
    final oldNorm = TagUtils.normalize(oldTag);
    final newNorm = TagUtils.normalize(newTag);
    if (oldNorm.isEmpty || newNorm.isEmpty) return this;
    return SmartFolderRule(
      match: match,
      conditions: [
        for (final c in conditions)
          if (c.type == SmartConditionType.tag &&
              c.value != null &&
              TagUtils.normalize(c.value!) == oldNorm)
            c.copyWith(value: newNorm)
          else
            c,
      ],
    );
  }

  /// Classifies a block into an attachment type category for smart folder rules.
  static String? attachmentCategory(Map<String, dynamic> block) {
    final type = block['type'] as String?;
    if (type == 'drawing') return 'drawing';
    if (type == 'link') return 'link';
    if (type == 'scan') return 'scan';
    if (type == 'audio') return 'audio';
    if (type != 'file') {
      // Detect URL inside text block for 'link' category
      if (type == 'text' &&
          RegExp(r'https?://\S+', caseSensitive: false)
              .hasMatch((block['text'] as String?) ?? '')) {
        return 'link';
      }
      return null;
    }
    if (block['scan'] == true) return 'scan';
    final name = ((block['name'] as String?) ?? '').toLowerCase();
    final ext = name.contains('.') ? name.split('.').last : '';
    if (const ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic', 'svg']
        .contains(ext)) {
      return 'image';
    }
    if (const ['mp4', 'mov', 'avi', 'mkv', 'webm', 'wmv'].contains(ext)) {
      return 'video';
    }
    if (const ['mp3', 'wav', 'm4a', 'ogg', 'flac', 'aac', 'wma']
        .contains(ext)) {
      return 'audio';
    }
    if (ext == 'pdf') return 'pdf';
    if (const ['doc', 'docx', 'rtf', 'txt', 'md', 'odt', 'xls', 'xlsx', 'csv', 'ppt', 'pptx']
        .contains(ext)) {
      return 'document';
    }
    if (name.contains('scan')) return 'scan';
    return 'other';
  }
}
