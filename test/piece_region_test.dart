import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/piece_region.dart';

/// 造一张合成边图：对每个像素按 [isEdge] 决定幅值（on/off），
/// 模拟 `sobelGradientsColor` 的 mag 场（边=强、面内/背景=弱）。
Float32List magFromEdges(
  int w,
  int h,
  bool Function(int x, int y) isEdge, {
  double on = 255,
  double off = 0,
}) {
  final m = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      m[y * w + x] = isEdge(x, y) ? on : off;
    }
  }
  return m;
}

/// 矩形胞的边界像素（x0,x1,y0,y1 为胞的外边界列/行）。
bool onRectRing(int x, int y, int x0, int y0, int x1, int y1) =>
    x == x0 || x == x1 || y == y0 || y == y1;

void main() {
  group('pieceRegionsFromEdges', () {
    test('两个相邻方格（中间有强边接缝）-> 两个紧致区域，不是并集', () {
      const w = 60, h = 60;
      // 左胞 [10,26]，右胞 [27,43]；接缝处 x=26 与 x=27 都是强边，
      // 于是两个胞的内部各自形成独立的封闭区域（非边连通分量）。
      final mag = magFromEdges(
        w,
        h,
        (x, y) =>
            onRectRing(x, y, 10, 10, 26, 26) ||
            onRectRing(x, y, 27, 10, 43, 26),
      );

      final regions = pieceRegionsFromEdges(mag, w, h);
      expect(regions, hasLength(2),
          reason: '应恰有两块封闭内部区域（并集应被接缝强边分开），实际 ${regions.length}');

      final cs = regions.map((r) => (r.cx, r.cy)).toList()
        ..sort((a, b) => a.$1.compareTo(b.$1));
      expect(cs[0].$1, closeTo(18, 2.5), reason: '左区域中心 x≈18');
      expect(cs[1].$1, closeTo(35, 2.5), reason: '右区域中心 x≈35');
      for (final r in regions) {
        expect(r.cy, closeTo(18, 2.5));
        // 并集将是 ~32×15 的单块；两紧致区域短边≈15（膨胀后略小）。
        expect(math.min(r.sideA, r.sideB), greaterThan(8),
            reason: '短边不应退化成并集的联合尺寸以外');
        expect(math.max(r.sideA, r.sideB), lessThan(22),
            reason: '单块紧致区域：长边不该是并集的 ~32');
      }
    });

    test('单个方格 -> 一个区域', () {
      const w = 60, h = 60;
      final mag = magFromEdges(w, h, (x, y) => onRectRing(x, y, 10, 10, 26, 26));

      final regions = pieceRegionsFromEdges(mag, w, h);
      expect(regions, hasLength(1));
      expect(regions.first.cx, closeTo(18, 2.5));
      expect(regions.first.cy, closeTo(18, 2.5));
    });

    test('无强边（全非边）-> 只有触边的背景分量，不返回任何区域', () {
      const w = 40, h = 40;
      final mag = magFromEdges(w, h, (_, _) => false);
      expect(pieceRegionsFromEdges(mag, w, h), isEmpty);
    });

    test('触画面边界的可见面（出画子）-> 默认不返回，includeFrameTouch 时返回', () {
      const w = 60, h = 60;
      // 方格缺左边（该侧直边落到画面外）：可见面被 上/下/右 三条直边 +
      // 画面左边界围住，是一块**触画面边界**的内部区域。
      final mag = magFromEdges(
        w,
        h,
        (x, y) =>
            (y == 10 && x <= 25) || (y == 26 && x <= 25) ||
            (x == 26 && y >= 10 && y <= 26),
      );

      expect(pieceRegionsFromEdges(mag, w, h), isEmpty,
          reason: '默认只取封闭内部区域，触边可见面不应进入');
      final regions =
          pieceRegionsFromEdges(mag, w, h, includeFrameTouch: true);
      expect(regions, hasLength(1),
          reason: 'includeFrameTouch 应纳入触画面边界的可见面');
      expect(math.max(regions.first.sideA, regions.first.sideB),
          closeTo(27, 3), reason: '可见面宽约 27（x=0..26）');
    });
  });
}
