import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';
import 'package:junqi_referee/services/piece_locator.dart';

/// 画一个实心白方块（圆角不参与这一层测试），验证能构造出对应矩形。
Gradients solidSquare(int w, int h, int x0, int y0, int x1, int y1) {
  final gray = Float32List(w * h);
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      gray[y * w + x] = 255;
    }
  }
  return sobelGradients(gray, w, h);
}

void main() {
  group('candidateRects', () {
    test('一个方形 -> 至少一个接近该尺寸的候选', () {
      final g = solidSquare(120, 120, 30, 30, 90, 90);
      final lines = detectLines(g, 120, 120);
      final rects = candidateRects(lines);
      expect(rects, isNotEmpty, reason: '应能从 4 条边线构造出矩形');
      final hit = rects.where((r) =>
          (r.sideA - 60).abs() < 25 && (r.sideB - 60).abs() < 25);
      expect(hit, isNotEmpty,
          reason: '存在的候选边长应接近 60，实际 ${rects.map((e) => '${e.sideA.toStringAsFixed(0)}x${e.sideB.toStringAsFixed(0)}').toList()}');
    });

    test('平行线不足 -> 空', () {
      // 只有一条线
      final g = solidSquare(80, 80, 40, 40, 41, 79);
      final lines = detectLines(g, 80, 80);
      expect(candidateRects([if (lines.isNotEmpty) lines.first]),
          isEmpty);
    });

    test('边长过小被过滤', () {
      // 50px 方块：边缘足够长（能通过 detectLines 的 minSupport=24），
      // 但把 minSidePx 提到 80 后应被过滤 —— 这条才真正测到过滤逻辑。
      final g = solidSquare(200, 200, 60, 60, 110, 110);
      final lines = detectLines(g, 200, 200);
      expect(lines, isNotEmpty, reason: '前置：50px 边应能检出线，否则本测试空跑');
      final rects = candidateRects(lines, minSidePx: 80);
      expect(rects, isEmpty, reason: '边长 50 < minSidePx 80，应被过滤');
    });

    test('相邻等大方格：并集格被 dropContainers 剔除，只留下两个紧致格', () {
      // 两张等大正方形左右相贴，共享一条中间竖线：
      // 竖线（法线 0°，ρ=x=10/50/90）+ 横线（法线 90°，ρ=y=10/50）。
      // 判据（用户）：一颗棋子 = 不含其它棋子胞的最紧致格。
      // candidateRects 原始枚举给出 (10–50)×(10–50)、(50–90)×(10–50) 与
      // 并集 (10–90)×(10–50)（10–50 与 50–90 都被并集完全装下，各占 ~50% 面积）。
      // dropContainers 把"完全装下某个 ≥25% 子胞"的并集格清走，只留两个紧致格。
      final lines = [
        const LineSegment(normalDeg: 0, rho: 10, support: 50),
        const LineSegment(normalDeg: 0, rho: 50, support: 50),
        const LineSegment(normalDeg: 0, rho: 90, support: 50),
        const LineSegment(normalDeg: 90, rho: 10, support: 50),
        const LineSegment(normalDeg: 90, rho: 50, support: 50),
      ];
      final rects = candidateRects(lines, minSidePx: 10, maxSidePx: 100);
      expect(rects, isNotEmpty, reason: '前置：候选应非空');
      final tight = dropContainers(rects);
      String key(RectCandidate r) {
        final sides = [r.sideA, r.sideB]..sort();
        return '(${r.cx.round()},${r.cy.round()}) '
            '${sides[0].round()}x${sides[1].round()}';
      }

      final distinct = tight.map(key).toSet();
      expect(distinct, {
        '(30,30) 40x40', // 左格
        '(70,30) 40x40', // 右格
      }, reason: '实际 ${distinct.join(', ')}：并集大格（10–90 / 40x80）不应出现');
    });
  });

  group('selectLinesForRects', () {
    test('线数不超上限时原样返回', () {
      final ls = [
        const LineSegment(normalDeg: 0, rho: 0, support: 5),
        const LineSegment(normalDeg: 90, rho: 0, support: 5),
      ];
      expect(selectLinesForRects(ls, maxLines: 10).length, 2);
    });

    test('超上限时保留 support 最高的那批', () {
      final ls = List<LineSegment>.generate(
          10, (i) => LineSegment(normalDeg: 0, rho: i.toDouble(), support: i));
      final picked = selectLinesForRects(ls, maxLines: 3);
      expect(picked.length, 3);
      expect(picked.map((e) => e.support).toList()..sort(), [7, 8, 9]);
    });
  });

  group('edgeSupport', () {
    test('真方块的边支持率高', () {
      final g = solidSquare(120, 120, 30, 30, 90, 90);
      final rects = candidateRects(detectLines(g, 120, 120));
      final hit = rects.firstWhere(
          (r) => (r.sideA - 60).abs() < 25 && (r.sideB - 60).abs() < 25);
      final s = edgeSupport(hit, g, 120, 120);
      expect(s, greaterThan(0.5), reason: '真方块的边应大多落在强边缘上，实际 $s');
    });

    test('空图上的矩形边支持率为 0', () {
      final r = RectCandidate(
          cx: 60, cy: 60, sideA: 40, sideB: 40, angleDeg: 0, score: 0, edgeSupport: 0);
      final s = edgeSupport(r, sobelGradients(Float32List(120 * 120), 120, 120), 120, 120);
      expect(s, lessThan(0.2));
    });
  });

  group('scoreRect 手指遮挡容差', () {
    test('恰好一条边弱 → 用最强三条边平均，不判死', () {
      // 方块 x∈[10,90], y∈[10,90]；候选四条边：上/左/右落在方块边缘（强），
      // 底边 y=95 落在方块下方（无梯度）→ 恰好一条弱边（模拟手指挡住）。
      final g = solidSquare(120, 120, 10, 10, 90, 90);
      final r = RectCandidate(
          cx: 50, cy: 52.5, sideA: 80, sideB: 85,
          angleDeg: 0, score: 0, edgeSupport: 0);
      final es = edgeHitRatios(r, g, 120, 120);
      final weak = es.where((e) => e < kWeakEdgeSupport).toList();
      expect(weak, hasLength(1), reason: '前置：应恰好一条弱边，实际 $es');
      final scored = scoreRect(r, g, 120, 120);
      expect(scored.score, greaterThan(0.8),
          reason: '手指挡住一条边不应判死，实际 score=${scored.score}');
      expect(scored.edgeSupport, lessThan(scored.score),
          reason: 'edgeSupport 保留四边原口径，应低于遮挡容差后的 score');
    });
  });
}
