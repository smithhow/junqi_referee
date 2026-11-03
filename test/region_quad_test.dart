import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/region_quad.dart';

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
}
