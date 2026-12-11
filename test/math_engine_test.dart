import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor/math_engine.dart';
import 'package:folio/models.dart';

void main() {
  group('MathEngine.evaluateExpression', () {
    test('handles arithmetic, precedence, parentheses, and float precision', () {
      expect(MathEngine.evaluateExpression('2 + 3 * 4').value, 14);
      expect(MathEngine.evaluateExpression('(2 + 3) * 4').value, 20);
      expect(MathEngine.evaluateExpression('2^3^2').value, 512);
      expect(
        MathEngine.formatNumber(MathEngine.evaluateExpression('0.1 + 0.2').value!),
        '0.3',
      );
      expect(MathEngine.evaluateExpression('3,5 + 1,5').value, 5);
      expect(MathEngine.evaluateExpression('2(3 + 4)').value, 14);
      expect(MathEngine.evaluateExpression('5!').value, 120);
    });

    test('handles smart percentages in EN and RU', () {
      expect(MathEngine.evaluateExpression('200 + 15%').value, 230);
      expect(MathEngine.evaluateExpression('200 - 15%').value, 170);
      expect(MathEngine.evaluateExpression('15% of 200').value, 30);
      expect(MathEngine.evaluateExpression('15% от 200').value, 30);
    });

    test('handles roots, scientific functions, and constants', () {
      expect(MathEngine.evaluateExpression('√16 + sqrt(9)').value, 7);
      expect(MathEngine.evaluateExpression('корень(25)').value, 5);
      expect(
        MathEngine.formatNumber(MathEngine.evaluateExpression('sind(30)').value!),
        '0.5',
      );
      expect(MathEngine.evaluateExpression('log(100)').value, 2);
      expect(MathEngine.evaluateExpression('log(8, 2)').value, 3);
      expect(MathEngine.evaluateExpression('max(2, 9, 4)').value, 9);
      expect(MathEngine.evaluateExpression('avg(10, 20, 30)').value, 20);
      expect(MathEngine.evaluateExpression('round(3.14159, 2)').value, 3.14);
      expect(
        MathEngine.evaluateExpression('2pi').value!,
        closeTo(6.283185307, 1e-6),
      );
    });

    test('safely rejects division by zero and invalid syntax', () {
      expect(MathEngine.evaluateExpression('10 / 0').value, isNull);
      expect(MathEngine.evaluateExpression('hello world').value, isNull);
    });
  });

  group('MathEngine.evaluateNote', () {
    test('resolves Cyrillic & Latin variables and dependency chains', () {
      final note = Note(
        id: 'math-1',
        title: 'Бюджет',
        blocks: [
          {
            'id': 'b1',
            'type': 'text',
            'text': 'цена = 1500\nколичество = 3\nитого = цена * количество - 15% =',
            'marks': <dynamic>[],
          },
          {
            'id': 'b2',
            'type': 'text',
            'text': 'итого + 175 = 3000',
            'marks': <dynamic>[],
          },
        ],
      );

      final eval = MathEngine.evaluateNote(note);
      expect(eval.variables['цена'], 1500);
      expect(eval.variables['количество'], 3);
      expect(eval.variables['итого'], 3825);
      expect(eval.hasAnyEvaluatedMath, isTrue);

      final b2Lines = eval.byBlockId['b2']!;
      expect(b2Lines.length, 1);
      expect(b2Lines.first.hasExistingResult, isTrue);
      expect(b2Lines.first.formattedValue, '4000');
    });

    test('protects against self/cyclic definitions and ignores URLs', () {
      final note = Note(
        id: 'math-2',
        blocks: [
          {
            'id': 'b1',
            'type': 'text',
            'text': 'a = a + 1\nurl = https://example.com/?x=1\nx == 5',
            'marks': <dynamic>[],
          },
        ],
      );
      final eval = MathEngine.evaluateNote(note);
      expect(eval.variables, isEmpty);
      expect(eval.hasAnyEvaluatedMath, isFalse);
    });
  });
}
