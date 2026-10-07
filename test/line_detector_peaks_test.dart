import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';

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
}
