import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/piece_locator.dart';

RectCandidate rect(double cx, double cy, double a, {double score = 1.0}) =>
    RectCandidate(
        cx: cx, cy: cy, sideA: a, sideB: a, angleDeg: 0, score: score, edgeSupport: score);

void main() {
  group('suppressOverlaps', () {
    test('近乎重合的两个候选只留分高者', () {
      final rs = [rect(50, 50, 40, score: 0.8), rect(52, 51, 40, score: 0.9)];
      final out = suppressOverlaps(rs);
      expect(out.length, 1);
      expect(out.first.score, 0.9);
    });

    test('分离的两个候选都保留', () {
      final rs = [rect(50, 50, 40), rect(200, 200, 40)];
      expect(suppressOverlaps(rs).length, 2);
    });
  });

  group('bestPair', () {
    test('尺寸相近且相邻的两颗 -> 选出一对', () {
      final rs = [rect(100, 100, 40), rect(140, 100, 42), rect(400, 400, 120)];
      final p = bestPair(rs);
      expect(p, isNotNull);
      expect({p!.$1.cx, p.$2.cx}, {100.0, 140.0});
    });

    test('尺寸差异大 -> 不配对', () {
      final rs = [rect(100, 100, 40), rect(140, 100, 160)];
      expect(bestPair(rs), isNull);
    });

    test('距离过远 -> 不配对', () {
      final rs = [rect(100, 100, 40), rect(900, 900, 40)];
      expect(bestPair(rs), isNull);
    });

    test('只有一个候选 -> null', () {
      expect(bestPair([rect(10, 10, 40)]), isNull);
    });

    test('三个尺寸相近的 -> 取分最高的一对', () {
      final rs = [
        rect(100, 100, 40, score: 0.5),
        rect(140, 100, 40, score: 0.9),
        rect(100, 140, 40, score: 0.9),
      ];
      final p = bestPair(rs);
      expect(p, isNotNull);
      final s = p!.$1.score + p.$2.score;
      expect(s, closeTo(1.8, 1e-6));
    });
  });
}
