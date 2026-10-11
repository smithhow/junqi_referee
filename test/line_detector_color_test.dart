import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';

/// 构造一张竖直边界图：左 [left] 色、右 [right] 色，逐像素填充。
Uint8List twoTone(int w, int h, List<int> left, List<int> right, int splitX) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final o = (y * w + x) * 4;
      final c = x < splitX ? left : right;
      rgba[o] = c[0];
      rgba[o + 1] = c[1];
      rgba[o + 2] = c[2];
      rgba[o + 3] = 255;
    }
  }
  return rgba;
}

void main() {
  group('sobelGradientsColor', () {
    test('色差为主（红|蓝）的竖直边界 -> 颜色 mag 明显大于灰度 mag，且方向≈90', () {
      const w = 6, h = 4;
      // 左右亮度不同（红 76 / 蓝 29），但真正的大差异来自 R、B 通道
      final rgba = twoTone(w, h, [255, 0, 0], [0, 0, 255], 3);

      final gray = sobelGradients(toGray(rgba, w, h), w, h);
      final color = sobelGradientsColor(rgba, w, h);

      // 边界处（x=2|3）比较
      final gx = 1 * w + 2; // 边界左侧
      final gy = 1 * w + 3; // 边界右侧
      final colorMag = color.mag[gx] > color.mag[gy] ? color.mag[gx] : color.mag[gy];
      final grayMag = gray.mag[gx] > gray.mag[gy] ? gray.mag[gx] : gray.mag[gy];

      expect(colorMag, greaterThan(500),
          reason: '红|蓝边界的颜色梯度应很大，实际 $colorMag');
      expect(colorMag, greaterThan(3 * grayMag),
          reason: '颜色梯度应显著大于灰度梯度（灰度 $grayMag）');

      // 边界方向沿竖直 -> 线段方向 ≈ 90
      expect(color.lineAngleDeg[gx], closeTo(90, 5));
    });

    test('纯灰阶图 -> 颜色梯度与灰度梯度量级一致（无颜色差异时退化）', () {
      const w = 6, h = 4;
      final rgba = twoTone(w, h, [100, 100, 100], [200, 200, 200], 3);
      final gray = sobelGradients(toGray(rgba, w, h), w, h);
      final color = sobelGradientsColor(rgba, w, h);
      final gx = 1 * w + 2;
      // 灰阶：mR=mG=mB，mag = sqrt(3)*|mC|；灰度 mag = |mC|（每通道相同）
      expect(color.mag[gx], closeTo(gray.mag[gx] * 1.732, 2.0));
    });
  });
}
