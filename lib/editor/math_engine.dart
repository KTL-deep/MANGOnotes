import 'dart:math' as math;
import '../models.dart';

/// Modes for Math Notes evaluation across the editor.
enum MathNotesMode {
  auto,
  suggest,
  off;

  static MathNotesMode parse(String? raw) => switch (raw) {
    'suggest' => MathNotesMode.suggest,
    'off' => MathNotesMode.off,
    _ => MathNotesMode.auto,
  };

  String get storageKey => name;
}

class MathLineResult {
  final String blockId;
  final int lineIndex;
  final int lineStartOffset;
  final int lineEndOffset;
  final String rawLine;
  final String expression;
  final String? assignedVar;
  final bool hasTrailingEquals;
  final bool hasExistingResult;
  final int? existingResultStart;
  final int? existingResultEnd;
  final double? value;
  final String formattedValue;
  final String? error;
  final Set<String> dependencies;

  const MathLineResult({
    required this.blockId,
    required this.lineIndex,
    required this.lineStartOffset,
    required this.lineEndOffset,
    required this.rawLine,
    required this.expression,
    this.assignedVar,
    required this.hasTrailingEquals,
    required this.hasExistingResult,
    this.existingResultStart,
    this.existingResultEnd,
    this.value,
    required this.formattedValue,
    this.error,
    required this.dependencies,
  });

  bool get isValid => value != null && error == null;
}

class MathDocumentEvaluation {
  final Map<String, double> variables;
  final Map<String, Set<String>> dependencyGraph;
  final List<MathLineResult> lines;
  final Map<String, List<MathLineResult>> byBlockId;

  const MathDocumentEvaluation({
    required this.variables,
    required this.dependencyGraph,
    required this.lines,
    required this.byBlockId,
  });

  bool get hasAnyEvaluatedMath =>
      lines.any((l) => l.isValid && (l.hasTrailingEquals || l.hasExistingResult));
}

enum _TokKind {
  number,
  ident,
  plus,
  minus,
  star,
  slash,
  caret,
  percent,
  bang,
  lparen,
  rparen,
  comma,
  eof,
}

class _Token {
  final _TokKind kind;
  final String text;
  final double? numValue;
  const _Token(this.kind, this.text, [this.numValue]);
}

class _EvalException implements Exception {
  final String message;
  const _EvalException(this.message);
}

/// Safe, deterministic, zero-`eval` mathematical expression parser & evaluator
/// with arithmetic, smart percentages, powers, roots, scientific functions,
/// constants (`pi`, `e`, `tau`, `phi`), Latin/Cyrillic variables, and a
/// cycle-safe dependency graph.
class MathEngine {
  static const Map<String, double> constants = {
    'pi': math.pi,
    'π': math.pi,
    'e': math.e,
    'tau': math.pi * 2,
    'τ': math.pi * 2,
    'phi': 1.618033988749895,
    'φ': 1.618033988749895,
  };

  static const Set<String> _functionNames = {
    'sqrt',
    'корень',
    'cbrt',
    'abs',
    'sign',
    'pow',
    'exp',
    'ln',
    'log',
    'log10',
    'log2',
    'sin',
    'cos',
    'tan',
    'tg',
    'asin',
    'acos',
    'atan',
    'sinh',
    'cosh',
    'tanh',
    'sind',
    'cosd',
    'tand',
    'deg',
    'rad',
    'round',
    'floor',
    'ceil',
    'trunc',
    'min',
    'max',
    'sum',
    'avg',
  };

  static final RegExp _identStartRe = RegExp(r'[\p{L}_πτφ]', unicode: true);
  static final RegExp _identBodyRe = RegExp(r'[\p{L}\p{N}_πτφ]', unicode: true);
  static final RegExp _pureIdentRe = RegExp(
    r'^[\p{L}_][\p{L}\p{N}_]*$',
    unicode: true,
  );
  static final RegExp _numericTokenRe = RegExp(
    r'^[+-]?\d+(?:[\s\u00A0]\d{3})*(?:[.,]\d+)?(?:[eE][+-]?\d+)?$',
  );

  /// Evaluates a single expression string safely against optional [variables].
  static ({double? value, Set<String> deps, String? error}) evaluateExpression(
    String rawExpr, {
    Map<String, double> variables = const {},
  }) {
    final normalized = _preprocessExpression(rawExpr);
    if (normalized.isEmpty) {
      return (value: null, deps: const {}, error: 'Empty expression');
    }
    try {
      final tokens = _tokenize(normalized);
      if (tokens.length <= 1) {
        return (value: null, deps: const {}, error: 'Empty expression');
      }
      final parser = _Parser(tokens, variables);
      final result = parser.parse();
      if (result.isNaN || result.isInfinite) {
        return (value: null, deps: parser.usedVars, error: 'Undefined result');
      }
      return (value: result, deps: parser.usedVars, error: null);
    } on _EvalException catch (e) {
      return (value: null, deps: const {}, error: e.message);
    } catch (_) {
      return (value: null, deps: const {}, error: 'Invalid expression');
    }
  }

  /// Evaluates every line across all text blocks in [note], resolving variables
  /// in document order with dependency tracking and cycle protection.
  static MathDocumentEvaluation evaluateNote(Note note) {
    final vars = <String, double>{};
    final depGraph = <String, Set<String>>{};
    final results = <MathLineResult>[];
    final byBlock = <String, List<MathLineResult>>{};

    for (final b in note.blocks) {
      final type = b['type'] as String? ?? 'text';
      if (type != 'text' && type != 'check') continue;
      final blockId = b['id'] as String? ?? '';
      final text = b['text'] as String? ?? '';
      if (text.isEmpty || !text.contains('=')) continue;

      int offset = 0;
      final rawLines = text.split('\n');
      for (int li = 0; li < rawLines.length; li++) {
        final line = rawLines[li];
        final lineStart = offset;
        final lineEnd = offset + line.length;
        offset = lineEnd + 1;

        if (!line.contains('=')) continue;
        final parsed = _evaluateSingleLine(
          blockId: blockId,
          lineIndex: li,
          lineStartOffset: lineStart,
          lineEndOffset: lineEnd,
          rawLine: line,
          vars: vars,
          depGraph: depGraph,
        );
        if (parsed != null) {
          results.add(parsed);
          byBlock.putIfAbsent(blockId, () => []).add(parsed);
        }
      }
    }

    return MathDocumentEvaluation(
      variables: vars,
      dependencyGraph: depGraph,
      lines: results,
      byBlockId: byBlock,
    );
  }

  /// Fast check used by the «Математические заметки» system section.
  static bool noteHasMath(Note note) {
    if (note.locked || note.purged) return false;
    if (note.folder == SystemFolders.mathNotes || note.source == 'math') {
      return true;
    }
    return evaluateNote(note).hasAnyEvaluatedMath;
  }

  static MathLineResult? _evaluateSingleLine({
    required String blockId,
    required int lineIndex,
    required int lineStartOffset,
    required int lineEndOffset,
    required String rawLine,
    required Map<String, double> vars,
    required Map<String, Set<String>> depGraph,
  }) {
    final trimmedRight = rawLine.trimRight();
    final trimmed = trimmedRight.trim();
    if (trimmed.isEmpty) return null;
    // Ignore URLs, markdown separators, or comparison operators (==, !=, <=, >=, =>)
    if (trimmed.contains('://') ||
        trimmed.contains('==') ||
        trimmed.contains('!=') ||
        trimmed.contains('<=') ||
        trimmed.contains('>=') ||
        trimmed.contains('=>')) {
      return null;
    }

    final eqPositions = <int>[];
    for (int i = 0; i < rawLine.length; i++) {
      if (rawLine[i] == '=') eqPositions.add(i);
    }
    if (eqPositions.isEmpty) return null;

    // Pattern A: `var = expr =` OR `var = expr = <existingNumber>`
    if (eqPositions.length == 2) {
      final firstEq = eqPositions[0];
      final secondEq = eqPositions[1];
      final lhsVar = rawLine.substring(0, firstEq).trim();
      final midExpr = rawLine.substring(firstEq + 1, secondEq).trim();
      final tail = rawLine.substring(secondEq + 1).trim();
      if (!_isValidVarName(lhsVar) || midExpr.isEmpty) return null;
      final tailEmpty = tail.isEmpty;
      final tailIsNum = !tailEmpty && _numericTokenRe.hasMatch(tail);
      if (!tailEmpty && !tailIsNum) return null;

      final varKey = lhsVar.toLowerCase();
      final eval = evaluateExpression(midExpr, variables: vars);
      if (eval.value == null || _wouldCreateCycle(varKey, eval.deps, depGraph)) {
        return null;
      }
      vars[varKey] = eval.value!;
      depGraph[varKey] = eval.deps;

      return MathLineResult(
        blockId: blockId,
        lineIndex: lineIndex,
        lineStartOffset: lineStartOffset,
        lineEndOffset: lineEndOffset,
        rawLine: rawLine,
        expression: midExpr,
        assignedVar: lhsVar,
        hasTrailingEquals: tailEmpty,
        hasExistingResult: tailIsNum,
        existingResultStart: lineStartOffset + secondEq + 1,
        existingResultEnd: lineEndOffset,
        value: eval.value,
        formattedValue: formatNumber(eval.value!),
        error: null,
        dependencies: eval.deps,
      );
    }

    // Pattern B: single `=` in line
    if (eqPositions.length == 1) {
      final eqIdx = eqPositions.first;
      final lhs = rawLine.substring(0, eqIdx).trim();
      final rhs = rawLine.substring(eqIdx + 1).trim();
      if (lhs.isEmpty) return null;

      // Case B1: `expr =` (trailing equals awaiting result)
      if (rhs.isEmpty) {
        if (!_looksLikeExpression(lhs, vars)) return null;
        final eval = evaluateExpression(lhs, variables: vars);
        if (eval.value == null) return null;
        return MathLineResult(
          blockId: blockId,
          lineIndex: lineIndex,
          lineStartOffset: lineStartOffset,
          lineEndOffset: lineEndOffset,
          rawLine: rawLine,
          expression: lhs,
          assignedVar: null,
          hasTrailingEquals: true,
          hasExistingResult: false,
          existingResultStart: lineStartOffset + eqIdx + 1,
          existingResultEnd: lineEndOffset,
          value: eval.value,
          formattedValue: formatNumber(eval.value!),
          error: null,
          dependencies: eval.deps,
        );
      }

      // Case B2: `var = expr` (variable assignment, e.g., `цена = 1500` or `скидка = 15%`)
      if (_isValidVarName(lhs)) {
        final varKey = lhs.toLowerCase();
        final eval = evaluateExpression(rhs, variables: vars);
        if (eval.value != null && !_wouldCreateCycle(varKey, eval.deps, depGraph)) {
          vars[varKey] = eval.value!;
          depGraph[varKey] = eval.deps;
          return MathLineResult(
            blockId: blockId,
            lineIndex: lineIndex,
            lineStartOffset: lineStartOffset,
            lineEndOffset: lineEndOffset,
            rawLine: rawLine,
            expression: rhs,
            assignedVar: lhs,
            hasTrailingEquals: false,
            hasExistingResult: false,
            value: eval.value,
            formattedValue: formatNumber(eval.value!),
            error: null,
            dependencies: eval.deps,
          );
        }
      }

      // Case B3: `expr = <existingNumber>` (previously evaluated expression -> auto-recalculate!)
      if (_numericTokenRe.hasMatch(rhs) && _looksLikeExpression(lhs, vars)) {
        final eval = evaluateExpression(lhs, variables: vars);
        if (eval.value != null) {
          return MathLineResult(
            blockId: blockId,
            lineIndex: lineIndex,
            lineStartOffset: lineStartOffset,
            lineEndOffset: lineEndOffset,
            rawLine: rawLine,
            expression: lhs,
            assignedVar: null,
            hasTrailingEquals: false,
            hasExistingResult: true,
            existingResultStart: lineStartOffset + eqIdx + 1,
            existingResultEnd: lineEndOffset,
            value: eval.value,
            formattedValue: formatNumber(eval.value!),
            error: null,
            dependencies: eval.deps,
          );
        }
      }
    }

    return null;
  }

  static bool _isValidVarName(String name) {
    if (!_pureIdentRe.hasMatch(name)) return false;
    final lower = name.toLowerCase();
    return !constants.containsKey(lower) && !_functionNames.contains(lower);
  }

  static bool _looksLikeExpression(String lhs, Map<String, double> vars) {
    final trimmed = lhs.trim();
    if (trimmed.isEmpty) return false;
    // If it's a single known variable or constant (e.g. `итого =` or `pi =`), allow!
    final lower = trimmed.toLowerCase();
    if (vars.containsKey(lower) || constants.containsKey(lower)) return true;
    // Plain bare number with no operator (`5 =`) is usually not a calculation unless it has `%` or `!`
    if (_numericTokenRe.hasMatch(trimmed)) return false;
    // Must contain at least one operator, paren, root, percent, or function call.
    return RegExp(r'[+\-*/×÷·^()%!√]').hasMatch(trimmed) ||
        RegExp(r'(?:^|\s)(?:of|от)(?=$|\s)', caseSensitive: false, unicode: true)
            .hasMatch(trimmed);
  }

  static bool _wouldCreateCycle(
    String target,
    Set<String> deps,
    Map<String, Set<String>> graph,
  ) {
    if (deps.contains(target)) return true;
    final visited = <String>{};
    final stack = <String>[...deps];
    while (stack.isNotEmpty) {
      final cur = stack.removeLast();
      if (cur == target) return true;
      if (!visited.add(cur)) continue;
      final next = graph[cur];
      if (next != null) stack.addAll(next);
    }
    return false;
  }

  static String _preprocessExpression(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    // Normalize unicode operators
    s = s
        .replaceAll('×', '*')
        .replaceAll('·', '*')
        .replaceAll('÷', '/')
        .replaceAll('−', '-')
        .replaceAll('–', '-')
        .replaceAll('—', '-')
        .replaceAll('\u00A0', ' ');

    // Support "15% of 200" / "15% от 200" -> "(15% * 200)"
    s = s.replaceAllMapped(
      RegExp(
        r'(\d+(?:[.,]\d+)?)\s*%\s*(?:of|от)\s+',
        caseSensitive: false,
        unicode: true,
      ),
      (m) => '(${m.group(1)}%)*',
    );

    // Support √(expr) -> sqrt(expr) and √16 -> sqrt(16)
    s = s.replaceAll('√(', 'sqrt(');
    s = s.replaceAllMapped(
      RegExp(r'√\s*(\d+(?:[.,]\d+)?|[\p{L}_][\p{L}\p{N}_]*)', unicode: true),
      (m) => 'sqrt(${m.group(1)})',
    );

    // Convert decimal commas inside numbers (`3,5`) to `.` while preserving
    // function argument commas (`max(2, 5)` -> has space or sits inside func args).
    // Heuristic: digit`,`digit with NO space after comma is a decimal comma if not preceded by `(`.
    // To be extra safe with `max(2,5)`, only convert `,` to `.` when not inside a multi-arg call OR
    // when the comma is immediately surrounded by digits and the expression has no multi-arg function name.
    final hasFuncCall = RegExp(r'[\p{L}_]\s*\(', unicode: true).hasMatch(s);
    if (!hasFuncCall) {
      s = s.replaceAllMapped(
        RegExp(r'(\d),(\d)'),
        (m) => '${m.group(1)}.${m.group(2)}',
      );
    }
    return s;
  }

  static List<_Token> _tokenize(String input) {
    final raw = <_Token>[];
    int i = 0;
    while (i < input.length) {
      final ch = input[i];
      if (ch.trim().isEmpty) {
        i++;
        continue;
      }
      if (RegExp(r'[0-9]').hasMatch(ch) ||
          (ch == '.' && i + 1 < input.length && RegExp(r'[0-9]').hasMatch(input[i + 1]))) {
        final start = i;
        bool hasDot = ch == '.';
        i++;
        while (i < input.length) {
          final c = input[i];
          if (RegExp(r'[0-9]').hasMatch(c)) {
            i++;
          } else if (c == '.' && !hasDot) {
            hasDot = true;
            i++;
          } else if ((c == 'e' || c == 'E') &&
              i + 1 < input.length &&
              (RegExp(r'[0-9]').hasMatch(input[i + 1]) ||
                  ((input[i + 1] == '+' || input[i + 1] == '-') &&
                      i + 2 < input.length &&
                      RegExp(r'[0-9]').hasMatch(input[i + 2])))) {
            i++;
            if (input[i] == '+' || input[i] == '-') i++;
            while (i < input.length && RegExp(r'[0-9]').hasMatch(input[i])) {
              i++;
            }
            break;
          } else {
            break;
          }
        }
        final str = input.substring(start, i);
        final val = double.tryParse(str);
        if (val == null) throw const _EvalException('Invalid number');
        raw.add(_Token(_TokKind.number, str, val));
        continue;
      }
      if (_identStartRe.hasMatch(ch)) {
        final start = i;
        i++;
        while (i < input.length && _identBodyRe.hasMatch(input[i])) {
          i++;
        }
        raw.add(_Token(_TokKind.ident, input.substring(start, i)));
        continue;
      }
      switch (ch) {
        case '+':
          raw.add(const _Token(_TokKind.plus, '+'));
        case '-':
          raw.add(const _Token(_TokKind.minus, '-'));
        case '*':
          raw.add(const _Token(_TokKind.star, '*'));
        case '/':
          raw.add(const _Token(_TokKind.slash, '/'));
        case '^':
          raw.add(const _Token(_TokKind.caret, '^'));
        case '%':
          raw.add(const _Token(_TokKind.percent, '%'));
        case '!':
          raw.add(const _Token(_TokKind.bang, '!'));
        case '(':
          raw.add(const _Token(_TokKind.lparen, '('));
        case ')':
          raw.add(const _Token(_TokKind.rparen, ')'));
        case ',':
          raw.add(const _Token(_TokKind.comma, ','));
        default:
          throw _EvalException('Unexpected character: $ch');
      }
      i++;
    }

    // Insert implicit `*` between:
    // number -> ident | lparen
    // rparen | percent | bang -> number | ident | lparen
    final out = <_Token>[];
    for (int k = 0; k < raw.length; k++) {
      final cur = raw[k];
      if (out.isNotEmpty) {
        final prev = out.last;
        final prevIsVal = prev.kind == _TokKind.number ||
            prev.kind == _TokKind.rparen ||
            prev.kind == _TokKind.percent ||
            prev.kind == _TokKind.bang;
        final curStartsVal = cur.kind == _TokKind.ident ||
            cur.kind == _TokKind.lparen ||
            cur.kind == _TokKind.number;
        if (prevIsVal && curStartsVal) {
          out.add(const _Token(_TokKind.star, '*'));
        }
      }
      out.add(cur);
    }
    out.add(const _Token(_TokKind.eof, ''));
    return out;
  }

  /// Formats a numeric result cleanly without IEEE-754 floating-point noise.
  static String formatNumber(double value) {
    if (value == 0 || value.abs() < 1e-12) return '0';
    final absVal = value.abs();
    if (absVal >= 1e12 || absVal < 1e-6) {
      final exp = value.toStringAsExponential(6);
      return exp.replaceAll(RegExp(r'\.?0+(?=e)'), '');
    }
    // Round to 10 significant digits to eliminate 0.1 + 0.2 = 0.30000000000000004
    final rounded = double.parse(value.toStringAsPrecision(10));
    if (rounded == rounded.truncateToDouble()) {
      return rounded.toInt().toString();
    }
    var str = rounded.toStringAsFixed(8);
    str = str.replaceAll(RegExp(r'0+$'), '');
    str = str.replaceAll(RegExp(r'\.$'), '');
    return str == '-0' ? '0' : str;
  }
}

class _Parser {
  final List<_Token> _tokens;
  final Map<String, double> _vars;
  final Set<String> usedVars = {};
  int _pos = 0;

  _Parser(this._tokens, this._vars);

  _Token get _cur => _tokens[_pos];
  _Token _advance() => _tokens[_pos++];

  double parse() {
    final val = _parseAddSub();
    if (_cur.kind != _TokKind.eof) {
      throw const _EvalException('Unexpected trailing tokens');
    }
    return val;
  }

  double _parseAddSub() {
    var left = _parseMulDiv().value;
    while (_cur.kind == _TokKind.plus || _cur.kind == _TokKind.minus) {
      final op = _advance().kind;
      final rightTerm = _parseMulDiv();
      // Smart percentage: `200 + 15%` -> `200 + 200 * 0.15`; `200 - 15%` -> `200 - 200 * 0.15`
      final delta = rightTerm.isPercent
          ? left * rightTerm.value
          : rightTerm.value;
      left = op == _TokKind.plus ? (left + delta) : (left - delta);
    }
    return left;
  }

  ({double value, bool isPercent}) _parseMulDiv() {
    final first = _parseUnary();
    double left = first.value;
    bool isPct = first.isPercent;
    while (_cur.kind == _TokKind.star || _cur.kind == _TokKind.slash) {
      isPct = false;
      final op = _advance().kind;
      final right = _parseUnary().value;
      if (op == _TokKind.star) {
        left *= right;
      } else {
        if (right == 0) throw const _EvalException('Division by zero');
        left /= right;
      }
    }
    return (value: left, isPercent: isPct);
  }

  ({double value, bool isPercent}) _parseUnary() {
    if (_cur.kind == _TokKind.plus) {
      _advance();
      return _parseUnary();
    }
    if (_cur.kind == _TokKind.minus) {
      _advance();
      final inner = _parseUnary();
      return (value: -inner.value, isPercent: inner.isPercent);
    }
    return _parsePower();
  }

  ({double value, bool isPercent}) _parsePower() {
    final base = _parsePostfix();
    if (_cur.kind == _TokKind.caret) {
      _advance();
      final exp = _parseUnary().value;
      return (value: math.pow(base.value, exp).toDouble(), isPercent: false);
    }
    return base;
  }

  ({double value, bool isPercent}) _parsePostfix() {
    double val = _parsePrimary();
    bool isPct = false;
    while (_cur.kind == _TokKind.percent || _cur.kind == _TokKind.bang) {
      if (_cur.kind == _TokKind.percent) {
        _advance();
        val = val / 100.0;
        isPct = true;
      } else {
        _advance();
        val = _factorial(val);
        isPct = false;
      }
    }
    return (value: val, isPercent: isPct);
  }

  double _parsePrimary() {
    if (_cur.kind == _TokKind.number) {
      return _advance().numValue!;
    }
    if (_cur.kind == _TokKind.lparen) {
      _advance();
      final val = _parseAddSub();
      if (_cur.kind != _TokKind.rparen) {
        throw const _EvalException('Unclosed parenthesis');
      }
      _advance();
      return val;
    }
    if (_cur.kind == _TokKind.ident) {
      final name = _advance().text;
      final lower = name.toLowerCase();
      if (_cur.kind == _TokKind.lparen) {
        _advance();
        final args = <double>[];
        if (_cur.kind != _TokKind.rparen) {
          args.add(_parseAddSub());
          while (_cur.kind == _TokKind.comma) {
            _advance();
            args.add(_parseAddSub());
          }
        }
        if (_cur.kind != _TokKind.rparen) {
          throw const _EvalException('Missing closing parenthesis in call');
        }
        _advance();
        return _callFunction(lower, args);
      }
      if (MathEngine.constants.containsKey(lower)) {
        return MathEngine.constants[lower]!;
      }
      if (_vars.containsKey(lower)) {
        usedVars.add(lower);
        return _vars[lower]!;
      }
      throw _EvalException('Unknown identifier: $name');
    }
    throw const _EvalException('Expected value');
  }

  static double _factorial(double n) {
    if (n < 0 || n > 170 || n != n.truncateToDouble()) {
      throw const _EvalException('Factorial requires integer 0..170');
    }
    double acc = 1;
    for (int i = 2; i <= n.toInt(); i++) {
      acc *= i;
    }
    return acc;
  }

  static double _callFunction(String name, List<double> args) {
    void need(int count) {
      if (args.length != count) {
        throw _EvalException('$name expects $count argument(s)');
      }
    }

    switch (name) {
      case 'sqrt':
      case 'корень':
        need(1);
        if (args[0] < 0) throw const _EvalException('Negative sqrt');
        return math.sqrt(args[0]);
      case 'cbrt':
        need(1);
        final v = args[0];
        return v < 0 ? -math.pow(-v, 1 / 3).toDouble() : math.pow(v, 1 / 3).toDouble();
      case 'abs':
        need(1);
        return args[0].abs();
      case 'sign':
        need(1);
        return args[0] > 0 ? 1 : (args[0] < 0 ? -1 : 0);
      case 'pow':
        need(2);
        return math.pow(args[0], args[1]).toDouble();
      case 'exp':
        need(1);
        return math.exp(args[0]);
      case 'ln':
        need(1);
        if (args[0] <= 0) throw const _EvalException('Non-positive ln');
        return math.log(args[0]);
      case 'log10':
        need(1);
        if (args[0] <= 0) throw const _EvalException('Non-positive log');
        return math.log(args[0]) / math.ln10;
      case 'log2':
        need(1);
        if (args[0] <= 0) throw const _EvalException('Non-positive log');
        return math.log(args[0]) / math.ln2;
      case 'log':
        if (args.length == 1) {
          if (args[0] <= 0) throw const _EvalException('Non-positive log');
          return math.log(args[0]) / math.ln10;
        }
        need(2);
        if (args[0] <= 0 || args[1] <= 0 || args[1] == 1) {
          throw const _EvalException('Invalid log arguments');
        }
        return math.log(args[0]) / math.log(args[1]);
      case 'sin':
        need(1);
        return math.sin(args[0]);
      case 'cos':
        need(1);
        return math.cos(args[0]);
      case 'tan':
      case 'tg':
        need(1);
        return math.tan(args[0]);
      case 'asin':
        need(1);
        return math.asin(args[0]);
      case 'acos':
        need(1);
        return math.acos(args[0]);
      case 'atan':
        need(1);
        return math.atan(args[0]);
      case 'sinh':
        need(1);
        return (math.exp(args[0]) - math.exp(-args[0])) / 2;
      case 'cosh':
        need(1);
        return (math.exp(args[0]) + math.exp(-args[0])) / 2;
      case 'tanh':
        need(1);
        final ep = math.exp(args[0]);
        final em = math.exp(-args[0]);
        return (ep - em) / (ep + em);
      case 'sind':
        need(1);
        return math.sin(args[0] * math.pi / 180.0);
      case 'cosd':
        need(1);
        return math.cos(args[0] * math.pi / 180.0);
      case 'tand':
        need(1);
        return math.tan(args[0] * math.pi / 180.0);
      case 'deg':
        need(1);
        return args[0] * 180.0 / math.pi;
      case 'rad':
        need(1);
        return args[0] * math.pi / 180.0;
      case 'round':
        if (args.length == 1) return args[0].roundToDouble();
        need(2);
        final factor = math.pow(10, args[1].clamp(0, 10).round()).toDouble();
        return (args[0] * factor).roundToDouble() / factor;
      case 'floor':
        need(1);
        return args[0].floorToDouble();
      case 'ceil':
        need(1);
        return args[0].ceilToDouble();
      case 'trunc':
        need(1);
        return args[0].truncateToDouble();
      case 'min':
        if (args.isEmpty) throw const _EvalException('min needs arguments');
        return args.reduce(math.min);
      case 'max':
        if (args.isEmpty) throw const _EvalException('max needs arguments');
        return args.reduce(math.max);
      case 'sum':
        if (args.isEmpty) throw const _EvalException('sum needs arguments');
        return args.reduce((a, b) => a + b);
      case 'avg':
        if (args.isEmpty) throw const _EvalException('avg needs arguments');
        return args.reduce((a, b) => a + b) / args.length;
      default:
        throw _EvalException('Unknown function: $name');
    }
  }
}
