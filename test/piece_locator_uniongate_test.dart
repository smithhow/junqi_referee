import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';
import 'package:junqi_referee/services/piece_locator.dart';

void main() {
  test('长宽比>2 的斜框被拒，矩形并集被接受', () {
    // 斜平行四边形：四角 ~74.6°/105.4°，长宽比 2.4（会被误当并集切成半颗）。
    final skewed = [
      const LineSegment(
          normalDeg: 90, rho: 0, support: 120, ax: 0, ay: 0, bx: 120, by: 0),
      const LineSegment(
          normalDeg: 90,
          rho: 50,
          support: 120,
          ax: 13.8,
          ay: 50,
          bx: 133.8,
          by: 50),
      const LineSegment(
          normalDeg: 164.6,
          rho: 0,
          support: 52,
          ax: 0,
          ay: 0,
          bx: 13.8,
          by: 50),
      const LineSegment(
          normalDeg: 164.6,
          rho: -115.7,
          support: 52,
          ax: 120,
          ay: 0,
          bx: 133.8,
          by: 50),
    ];
    expect(
        candidateRects(skewed,
            minSidePx: 10,
            maxSidePx: 300,
            maxAspectRatio: 3.2,
            angleTolDeg: 20),
        isEmpty,
        reason: '长宽比>2 且四角偏离直角的斜框应被拒（否则被误切成半颗棋子）');

    // 矩形并集（两颗短边相接）：四角 90°，应被接受。
    final rect = [
      const LineSegment(
          normalDeg: 90, rho: 0, support: 120, ax: 0, ay: 0, bx: 120, by: 0),
      const LineSegment(
          normalDeg: 90, rho: 50, support: 120, ax: 0, ay: 50, bx: 120, by: 50),
      const LineSegment(
          normalDeg: 0, rho: 0, support: 50, ax: 0, ay: 0, bx: 0, by: 50),
      const LineSegment(
          normalDeg: 0, rho: 120, support: 50, ax: 120, ay: 0, bx: 120, by: 50),
    ];
    expect(
        candidateRects(rect,
            minSidePx: 10,
            maxSidePx: 300,
            maxAspectRatio: 3.2,
            angleTolDeg: 20),
        isNotEmpty,
        reason: '矩形并集（长宽比>2、四角 90°）应被接受');
  });
}
