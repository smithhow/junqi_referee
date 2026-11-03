import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/region_quad.dart';

/// 造一张 640x480 的“稀疏边缘”图：
/// - 灰底 (120,120,120)；
/// - A：160x120 高对比白块（梯度峰值最大，兜底高阈值仍能检出）；
/// - B：160x120 低对比块（仅低阈值可检出，高阈值兜底会漏掉）；
/// - C：40x25 低对比小块（面积 < 严格 minAreaFrac，但 > 放宽后的下限）。
///
/// 总边缘像素约 1250 < 640*480*0.005(=1536)，因此会触发 lowEdges 分支；
/// 主阈值（显式 absThreshold=8）能给出 A、B 两块，正是旧兜底会降级的场景。
Uint8List _sparseEdgeImage(int w, int h) {
  final rgba = Uint8List(w * h * 4);
  void fill(int x0, int x1, int y0, int y1, int v) {
    for (var y = y0; y <= y1; y++) {
      for (var x = x0; x <= x1; x++) {
        final o = (y * w + x) * 4;
        rgba[o] = v;
        rgba[o + 1] = v;
        rgba[o + 2] = v;
        rgba[o + 3] = 255;
      }
    }
  }

  fill(0, w - 1, 0, h - 1, 120);
  fill(120, 280, 180, 300, 255); // A：高对比
  fill(281, 441, 180, 300, 145); // B：低对比
  fill(480, 520, 180, 205, 145); // C：低对比小块（仅放宽面积后可保留）
  return rgba;
}

void main() {
  test('edgeRegions finds two similar adjacent regions', () {
    const w = 640, h = 480;
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        var r = 120, g = 120, b = 120;
        if (y >= 150 && y <= 330 && x >= 80 && x <= 320) { r = g = b = 240; }
        if (y >= 150 && y <= 330 && x > 320 && x <= 560) { r = 80; g = 160; b = 240; }
        final o = (y * w + x) * 4;
        rgba[o] = r; rgba[o + 1] = g; rgba[o + 2] = b; rgba[o + 3] = 255;
      }
    }
    // Flat synthetic image yields too few Otsu edge pixels, so edgeRegions
    // takes the relative-threshold fallback path (0.25 * max / minFrac).
    final regions = edgeRegions(rgba, w, h);
    expect(regions.every((r) => r.quad.length == 4), isTrue);
    final pieces = regions.where((r) => r.area > w * h * 0.02 && r.area < w * h * 0.15).toList();
    expect(pieces.length, greaterThanOrEqualTo(2));
    final a = pieces[0].area, b = pieces[1].area;
    expect((a > b ? a / b : b / a), lessThan(1.3));
  });

  // 单调规则：主阈值已给出 >=2 块时，任何兜底都不得把它降级到更少。
  // 旧实现在 lowEdges 时无条件返回 0.25*max 兜底；本图中 0.25*max 只能看见
  // 高对比块 A（1 块），会把主阈值的 A+B(2 块) 降级。新实现取最大计数。
  test('显式阈值：>=2 块主结果不被稀疏边缘兜底降级', () {
    const w = 640, h = 480;
    final rgba = _sparseEdgeImage(w, h);
    // absThreshold=8 远低于低对比块 B/C 的边缘梯度(≈100)，主阈值可见 A+B。
    final regions = edgeRegions(rgba, w, h, absThreshold: 8);
    expect(regions.length, greaterThanOrEqualTo(2),
        reason: '主阈值本可给出 A+B，兜底不得降级为 0/1 块');
  });

  // 显式阈值契约：只允许“放宽最小面积”重试，且对区域数单调不降。
  // 与本图“全程用放宽最小面积(0.002)”的结果相等，即证明放宽候选被保留、
  // 没有退回严格面积下的较少结果。
  test('显式阈值路径对放宽面积重试保持最大计数单调', () {
    const w = 640, h = 480;
    final rgba = _sparseEdgeImage(w, h);
    final explicit = edgeRegions(rgba, w, h, absThreshold: 8);
    final allRelaxed =
        edgeRegions(rgba, w, h, absThreshold: 8, minAreaFrac: 0.002);
    expect(explicit.length, allRelaxed.length);
    // A+B 通过严格面积，C 只有放宽后才能保留。
    expect(explicit.length, greaterThanOrEqualTo(3));
  });
}
