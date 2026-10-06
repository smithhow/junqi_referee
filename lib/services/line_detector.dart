import 'dart:math' as math;
import 'dart:typed_data';

/// 灰度图上的梯度场。
///
/// [lineAngleDeg] 是**边缘/线段自身的方向**（不是梯度方向），取值 [0,180)。
/// 惯例：梯度方向 = atan2(gy,gx)；线段方向 = 梯度方向 + 90°。
/// 之所以存线段方向，是因为后续"找平行线"关心的是线本身的方向。
class Gradients {
  final Float32List mag;
  final Float32List lineAngleDeg;
  const Gradients(this.mag, this.lineAngleDeg);
}

/// RGBA -> 灰度（0.299R + 0.587G + 0.114B）。
Float32List toGray(Uint8List rgba, int w, int h) {
  final g = Float32List(w * h);
  for (var i = 0; i < w * h; i++) {
    final o = i * 4;
    g[i] = 0.299 * rgba[o] + 0.587 * rgba[o + 1] + 0.114 * rgba[o + 2];
  }
  return g;
}

/// Sobel 梯度。边界一圈留 0（不参与后续统计）。
Gradients sobelGradients(Float32List gray, int w, int h) {
  final mag = Float32List(w * h);
  final ang = Float32List(w * h);
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      final gx = -gray[i - w - 1] - 2 * gray[i - 1] - gray[i + w - 1] +
          gray[i - w + 1] + 2 * gray[i + 1] + gray[i + w + 1];
      final gy = -gray[i - w - 1] - 2 * gray[i - w] - gray[i - w + 1] +
          gray[i + w - 1] + 2 * gray[i + w] + gray[i + w + 1];
      mag[i] = math.sqrt(gx * gx + gy * gy).toDouble();
      // 线段方向 = 梯度方向 + 90°
      var a = math.atan2(gy, gx) * 180.0 / math.pi + 90.0;
      a = a % 180.0;
      if (a < 0) a += 180.0;
      ang[i] = a;
    }
  }
  return Gradients(mag, ang);
}
