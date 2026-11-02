import 'dart:math' as math;
import 'dart:typed_data';

class GradMag {
  final Float32List mag, gx, gy;
  final int w, h;
  final double max;
  GradMag(this.mag, this.gx, this.gy, this.w, this.h, this.max);
}

GradMag colorSobel(Uint8List rgba, int w, int h) {
  final mag = Float32List(w * h);
  final gx = Float32List(w * h);
  final gy = Float32List(w * h);
  var m = 0.0;
  int px(int x, int y, int c) => rgba[(y * w + x) * 4 + c];
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      var best = 0.0, bgx = 0.0, bgy = 0.0;
      for (var c = 0; c < 3; c++) {
        final sx = (px(x + 1, y - 1, c) +
                2 * px(x + 1, y, c) +
                px(x + 1, y + 1, c)) -
            (px(x - 1, y - 1, c) +
                2 * px(x - 1, y, c) +
                px(x - 1, y + 1, c));
        final sy = (px(x - 1, y + 1, c) +
                2 * px(x, y + 1, c) +
                px(x + 1, y + 1, c)) -
            (px(x - 1, y - 1, c) +
                2 * px(x, y - 1, c) +
                px(x + 1, y - 1, c));
        final g = math.sqrt((sx * sx + sy * sy).toDouble());
        if (g > best) {
          best = g;
          bgx = sx.toDouble();
          bgy = sy.toDouble();
        }
      }
      final i = y * w + x;
      mag[i] = best;
      gx[i] = bgx;
      gy[i] = bgy;
      if (best > m) m = best;
    }
  }
  return GradMag(mag, gx, gy, w, h, m);
}
