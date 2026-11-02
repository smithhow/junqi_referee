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
    for (var y = 1; y < h - 1; y++) {
      var perRow = 0;
      for (var x = 0; x < w; x++) {
        if (e[y * w + x] != 0) perRow++;
      }
      expect(perRow, 1, reason: 'row $y should have exactly one edge pixel');
    }
    expect(e[5 * w + 2], 0);
  });

  test('nonMaxSuppress thins a 135-degree negative-slope diagonal edge', () {
    const w = 24, h = 24;
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = ((x - y + 3) * 50).clamp(0, 255).toInt();
        final o = (y * w + x) * 4;
        rgba[o] = rgba[o + 1] = rgba[o + 2] = v;
        rgba[o + 3] = 255;
      }
    }
    final e = nonMaxSuppress(colorSobel(rgba, w, h));
    var total = 0;
    for (var y = 1; y < h - 1; y++) {
      var perRow = 0;
      for (var x = 1; x < w - 1; x++) {
        if (e[y * w + x] != 0) perRow++;
      }
      expect(perRow, lessThanOrEqualTo(2), reason: 'row $y too thick');
      total += perRow;
    }
    expect(total, greaterThanOrEqualTo(h), reason: 'edge should not vanish');
    expect(total, lessThanOrEqualTo(2 * h), reason: 'edge should not survive whole');
  });

  test('nonMaxSuppress suppresses an above-threshold non-maximum pixel', () {
    const w = 12, h = 6;
    const vals = [0, 0, 0, 225, 255, 255, 255, 255, 255, 255, 255, 255];
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = vals[x];
        final o = (y * w + x) * 4;
        rgba[o] = rgba[o + 1] = rgba[o + 2] = v;
        rgba[o + 3] = 255;
      }
    }
    final g = colorSobel(rgba, w, h);
    expect(g.mag[2 * w + 2], greaterThan(g.max * 0.85));
    final e = nonMaxSuppress(g);
    expect(e[2 * w + 2], 0);
    expect(e[2 * w + 3], 1);
  });
}
