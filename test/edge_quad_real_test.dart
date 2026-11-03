import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart';

void main() {
  test('detectQuads finds two adjacent rectangles sharing a seam', () {
    const w = 640, h = 480;
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        var r = 120, g = 120, b = 120;
        if (y >= 150 && y <= 330 && x >= 80 && x <= 320) {
          r = g = b = 240;
        }
        if (y >= 150 && y <= 330 && x > 320 && x <= 560) {
          r = 80;
          g = 160;
          b = 240;
        }
        final o = (y * w + x) * 4;
        rgba[o] = r;
        rgba[o + 1] = g;
        rgba[o + 2] = b;
        rgba[o + 3] = 255;
      }
    }
    final quads = detectQuads(rgba, w, h);
    expect(quads.length, greaterThanOrEqualTo(2));
  });
}
