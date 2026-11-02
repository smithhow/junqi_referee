import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart';

void main() {
  test('colorSobel peaks on a black|white vertical edge', () {
    const w = 20, h = 10;
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = x < 10 ? 0 : 255;
        final o = (y * w + x) * 4;
        rgba[o] = rgba[o + 1] = rgba[o + 2] = v;
        rgba[o + 3] = 255;
      }
    }
    final g = colorSobel(rgba, w, h);
    // 梯度峰值应在 x=9/10 边界处
    var peakX = 0;
    var peak = 0.0;
    for (var x = 0; x < w; x++) {
      final m = g.mag[5 * w + x];
      if (m > peak) {
        peak = m;
        peakX = x;
      }
    }
    expect(peakX, anyOf(9, 10));
    expect(peak, greaterThan(100));
  });

  test('nonMaxSuppress thins a step edge to ~1px and drops flat area', () {
    const w = 20, h = 10;
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = x < 10 ? 0 : 255;
        final o = (y * w + x) * 4;
        rgba[o] = rgba[o + 1] = rgba[o + 2] = v;
        rgba[o + 3] = 255;
      }
    }
    final e = nonMaxSuppress(colorSobel(rgba, w, h));
    var perRow = 0;
    for (var x = 0; x < w; x++) {
      if (e[5 * w + x] != 0) perRow++;
    }
    expect(perRow, lessThanOrEqualTo(2));
    expect(e[5 * w + 2], 0);
  });
}
