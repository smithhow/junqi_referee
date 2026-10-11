import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';

/// 直接构造梯度场：在给定像素处放置强梯度，方向 [ang]（线段自身方向）。
Gradients syntheticGradients(
    int w, int h, List<(int, int, double)> edges, {double mag = 255}) {
  final m = Float32List(w * h);
  final a = Float32List(w * h);
  for (final e in edges) {
    final i = e.$2 * w + e.$1;
    m[i] = mag;
    a[i] = e.$3;
  }
  return Gradients(m, a);
}

/// 构造一张只有一条竖直白线的图。
Gradients verticalBar(int w, int h, int barX) {
  final gray = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      gray[y * w + x] = (x == barX || x == barX + 1) ? 255 : 0;
    }
  }
  return sobelGradients(gray, w, h);
}

/// 法线角是否落在以 0 度（等价 180 度）为中心的 ±tol 内。
bool isVerticalFamily(double normalDeg, double tol) =>
    normalDeg < tol || normalDeg > 180 - tol;

void main() {
  group('detectLines', () {
    test('一条竖直条 -> 检出法线角≈0（或≈180）的线，且 rho 反映该条的 x 位置', () {
      final g = verticalBar(40, 40, 20);
      final lines = detectLines(g, 40, 40);
      expect(lines, isNotEmpty, reason: '应检出线');

      final v = lines.where((l) => isVerticalFamily(l.normalDeg, 12)).toList();
      expect(v, isNotEmpty,
          reason: '竖直线段的法线是水平方向（normalDeg≈0），'
              '实际 ${lines.map((e) => e.normalDeg.toStringAsFixed(1)).toList()}');

      // 竖直线段的法线沿 x 轴，故 rho 直接体现 x 位置（条在 x=20/21，边缘约 20 与 22）
      final rhoMin = v.map((e) => e.rho).reduce((a, b) => a < b ? a : b);
      final rhoMax = v.map((e) => e.rho).reduce((a, b) => a > b ? a : b);
      expect(rhoMin, greaterThan(14),
          reason: 'rho 应落在条的 x 附近而不是 y 附近，实际 [$rhoMin,$rhoMax]');
      expect(rhoMax, lessThan(30),
          reason: 'rho 应落在条的 x 附近而不是 y 附近，实际 [$rhoMin,$rhoMax]');
    });

    test('平行双线 -> 同一法线角族上有两个不同的 rho 峰', () {
      final gray = Float32List(60 * 60);
      for (var y = 0; y < 60; y++) {
        for (var x = 0; x < 60; x++) {
          final onBar = (x >= 10 && x <= 11) || (x >= 40 && x <= 41);
          gray[y * 60 + x] = onBar ? 255 : 0;
        }
      }
      final g = sobelGradients(gray, 60, 60);
      final lines = detectLines(g, 60, 60);
      final v = lines.where((l) => isVerticalFamily(l.normalDeg, 12)).toList()
        ..sort((a, b) => a.rho.compareTo(b.rho));
      expect(v.length, greaterThanOrEqualTo(2),
          reason: '两条竖线应产生至少两个 rho 峰，实际 ${v.map((e) => e.rho).toList()}');
      // 两组 rho 应分别靠近两条竖线的 x（约 10~12 与 40~42）
      expect(v.last.rho - v.first.rho, greaterThan(15),
          reason: '两个峰应明显分离，实际 ${v.map((e) => e.rho).toList()}');
    });

    test('全黑图 -> 无线', () {
      final g = sobelGradients(Float32List(40 * 40), 40, 40);
      expect(detectLines(g, 40, 40), isEmpty);
    });

    test('support 随线长增长（长线 support 更大）', () {
      final short = detectLines(verticalBar(40, 40, 20), 40, 40);
      final long = detectLines(verticalBar(40, 120, 20), 40, 120);
      final sMax = short.isEmpty
          ? 0
          : short.map((e) => e.support).reduce((a, b) => a > b ? a : b);
      final lMax = long.isEmpty
          ? 0
          : long.map((e) => e.support).reduce((a, b) => a > b ? a : b);
      expect(lMax, greaterThan(sMax));
    });
  });

  group('detectLines 线段有效性（连续·直）', () {
    test('连续直线 -> 产出线段，端点覆盖该条，straightness 高', () {
      const w = 40, h = 80;
      final edges = <(int, int, double)>[
        for (var y = 0; y < h; y++) (20, y, 90.0),
      ];
      final g = syntheticGradients(w, h, edges);
      // orientBins=37：桶中心恰好落在 90°，法线角为 0°，rho≈x。
      final lines = detectLines(g, w, h, orientBins: 37);
      expect(lines, isNotEmpty, reason: '连续竖直线应被检出');
      final seg = lines.firstWhere((l) => isVerticalFamily(l.normalDeg, 5));
      expect(seg.ax, isNotNull);
      expect(seg.straightness, greaterThan(0.8));
      final y0 = math.min(seg.ay!, seg.by!);
      final y1 = math.max(seg.ay!, seg.by!);
      expect(y0, lessThan(3), reason: '端点应覆盖该条顶部');
      expect(y1, greaterThan(h - 4), reason: '端点应覆盖该条底部');
    });

    test('共线但中间断开 -> 断成两段，且没有任何线段跨越缺口', () {
      const w = 40, h = 100;
      final edges = <(int, int, double)>[
        for (var y = 0; y < 40; y++) (20, y, 90.0), // 上段
        for (var y = 60; y < 100; y++) (20, y, 90.0), // 下段，缺口 y∈[40,60)
      ];
      final g = syntheticGradients(w, h, edges);
      final lines = detectLines(g, w, h, orientBins: 37);
      final v =
          lines.where((l) => isVerticalFamily(l.normalDeg, 5)).toList();
      expect(v.length, greaterThanOrEqualTo(2),
          reason: '应断成两段，实际 ${v.length} 段');
      for (final s in v) {
        final lo = math.min(s.ay!, s.by!);
        final hi = math.max(s.ay!, s.by!);
        expect(lo > 45 && hi < 55, isFalse,
            reason: '线段跨越了缺口 y∈[40,60)：$s');
      }
    });

    test('弯曲强边 -> 不被接受为一条长直段', () {
      const w = 100, h = 100;
      final edges = <(int, int, double)>[];
      // 四分之一圆弧：沿弧撒点，切线方向随位置变化
      for (var t = 0; t <= 90; t += 2) {
        final rad = t * math.pi / 180;
        final x = (50 + 30 * math.cos(rad)).round();
        final y = (50 + 30 * math.sin(rad)).round();
        final ang = (t + 90) % 180; // 切线方向
        edges.add((x, y, ang.toDouble()));
      }
      final g = syntheticGradients(w, h, edges);
      final lines = detectLines(g, w, h);
      final long = lines.where((l) => l.support > 30).toList();
      expect(long, isEmpty,
          reason: '弯曲边应被分散到多个方向桶，不应产出长直段，'
              '实际 ${long.map((e) => e.support).toList()}');
    });

    test('同一方向桶内的连续游程但不共线 -> 直线度门槛拒绝该段', () {
      // 单列像素是直的，但两列交错的锯齿让整段像素**不共线**：
      // 相对 TLS 拟合线左右各偏 2px（>1.5px）。方向全为 90° → 同桶；
      // 两列 rho 只差 1~2 个 rho 桶，落在同一峰的邻域带内。
      // 若无 straightness 门槛，这段（80px、连续、同方向）会被当作一条长直线。
      const w = 80, h = 80;
      final edges = <(int, int, double)>[
        for (var y = 0; y < h; y++) ((y % 2 == 0) ? 38 : 42, y, 90.0),
      ];
      final g = syntheticGradients(w, h, edges);
      final lines = detectLines(g, w, h, orientBins: 37);
      final v =
          lines.where((l) => isVerticalFamily(l.normalDeg, 5)).toList();
      expect(v, isEmpty,
          reason: '不共线的连续游程应被直线度门槛拒绝，实际 ${v.length} 段');
    });
  });
}
