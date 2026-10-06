import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';

void main() {
  group('toGray', () {
    test('纯白 -> 255，纯黑 -> 0，中灰 -> 约 128', () {
      final rgba = Uint8List.fromList([
        255, 255, 255, 255,
        0, 0, 0, 255,
        128, 128, 128, 255,
      ]);
      final g = toGray(rgba, 3, 1);
      expect(g[0], closeTo(255, 0.5));
      expect(g[1], closeTo(0, 0.5));
      expect(g[2], closeTo(128, 1.0));
    });

    test('按亮度加权（绿最重）', () {
      final rgba = Uint8List.fromList([
        255, 0, 0, 255, // 红
        0, 255, 0, 255, // 绿
        0, 0, 255, 255, // 蓝
      ]);
      final g = toGray(rgba, 3, 1);
      expect(g[1], greaterThan(g[0])); // 绿 > 红
      expect(g[0], greaterThan(g[2])); // 红 > 蓝
    });
  });

  group('sobelGradients', () {
    test('竖直边缘 -> 梯度幅值在边缘处最大', () {
      // 4x4：左半黑、右半白，形成一条竖直边缘
      const w = 4, h = 4;
      final gray = Float32List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          gray[y * w + x] = x < 2 ? 0 : 255;
        }
      }
      final g = sobelGradients(gray, w, h);
      // 边缘在 x=1|2 之间，内部列具有大梯度
      expect(g.mag[1 * w + 1], greaterThan(500));
      expect(g.mag[1 * w + 2], greaterThan(500));
      // 远离边缘的列梯度小
      expect(g.mag[1 * w + 0], lessThan(1));
    });

    test('竖直线段的 lineAngle 接近 90 度（边缘方向沿竖直）', () {
      const w = 5, h = 5;
      final gray = Float32List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          gray[y * w + x] = x < 2 ? 0 : 255;
        }
      }
      final g = sobelGradients(gray, w, h);
      final a = g.lineAngleDeg[2 * w + 2];
      // 允许 90 或 90 附近；取模到 [0,180)
      expect(a, closeTo(90, 5));
    });

    test('水平边缘的 lineAngle 接近 0（或 180 等价）', () {
      const w = 5, h = 5;
      final gray = Float32List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          gray[y * w + x] = y < 2 ? 0 : 255;
        }
      }
      final g = sobelGradients(gray, w, h);
      final a = g.lineAngleDeg[2 * w + 2] % 180;
      expect(a < 5 || a > 175, isTrue, reason: '实际 $a');
    });
  });
}
