import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/piece_region.dart';

/// 合成"颜色梯度边图"：沿矩形边框（厚度 [thick]）置高幅值，其余为 0。
/// 模拟一枚棋子外轮廓 + 边框环；非边部分即"封闭面内区域"。
void _rectOutline(
    Float32List mag, int w, int h, int x0, int y0, int x1, int y1, int thick) {
  for (var y = math.max(0, y0 - thick); y <= math.min(h - 1, y1 + thick); y++) {
    for (var x = math.max(0, x0 - thick); x <= math.min(w - 1, x1 + thick); x++) {
      final dLeft = (x - x0).abs(), dRight = (x - x1).abs();
      final dTop = (y - y0).abs(), dBottom = (y - y1).abs();
      final inside = x >= x0 - thick && x <= x1 + thick && y >= y0 - thick && y <= y1 + thick;
      final nearEdge = math.min(math.min(dLeft, dRight), math.min(dTop, dBottom)) <= thick;
      if (inside && nearEdge) mag[y * w + x] = 200;
    }
  }
}

void main() {
  group('pieceQuadsFromEdges', () {
    test('两枚相贴方块 → 两颗整颗四边形（含边框），不是并集', () {
      const w = 100, h = 60;
      final mag = Float32List(w * h);
      // 方块 A（左）：x[20,44] y[10,50]；方块 B（右）：x[45,69] y[10,50]，共享列 x=44/45。
      _rectOutline(mag, w, h, 20, 10, 44, 50, 3);
      _rectOutline(mag, w, h, 45, 10, 69, 50, 3);

      final quads = pieceQuadsFromEdges(mag, w, h);
      expect(quads.length, 2, reason: '应得两颗');

      // 两颗大小相近、分居两侧，且都不是"并集"（并集宽 ≈ 2 倍单颗）。
      final sorted = [...quads]..sort((a, b) => a.cx.compareTo(b.cx));
      final left = sorted[0], right = sorted[1];
      expect(left.cx, lessThan(w / 2));
      expect(right.cx, greaterThan(w / 2));

      for (final q in quads) {
        final sw = math.min(q.sideA, q.sideB);
        final lw = math.max(q.sideA, q.sideB);
        // 单颗方块 24x40：长边 ~40、短边 ~24（含 ±4 边框余量）。
        expect(lw, inInclusiveRange(36, 48), reason: '长边应≈40，实际 $lw');
        expect(sw, inInclusiveRange(20, 32), reason: '短边应≈24，实际 $sw');
      }
      // 没有一颗是"两方块并集"（并集长边 ≈ 50、短边 ≈ 24 且中心在中间 x≈44）。
      for (final q in quads) {
        expect(math.max(q.sideA, q.sideB), lessThan(50),
            reason: '不应出现并集四边形（长边≈50）');
      }
    });

    test('单枚方块 → 不足两块，返回空', () {
      const w = 100, h = 60;
      final mag = Float32List(w * h);
      _rectOutline(mag, w, h, 20, 10, 44, 50, 3);
      expect(pieceQuadsFromEdges(mag, w, h), isEmpty);
    });

    test('无强边 → 空', () {
      const w = 100, h = 60;
      final mag = Float32List(w * h); // 全 0
      expect(pieceQuadsFromEdges(mag, w, h), isEmpty);
    });
  });
}
