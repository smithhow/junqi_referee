import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/color_blob_region.dart';

Uint8List _twoBlobs({int w = 640, int h = 480}) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120; // 灰底
      if (y >= 150 && y <= 330 && x >= 80 && x <= 320) {
        r = 230; g = 140; b = 20; // 橙色（旧 4 色之外）
      }
      if (y >= 150 && y <= 330 && x > 320 && x <= 560) {
        r = 110; g = 60; b = 200; // 紫色（旧 4 色之外）
      }
      final o = (y * w + x) * 4;
      rgba[o] = r; rgba[o + 1] = g; rgba[o + 2] = b; rgba[o + 3] = 255;
    }
  }
  return rgba;
}

void main() {
  test('无预设颜色：两块相邻橙/紫块 → 2 个近似四边形', () {
    const w = 640, h = 480;
    final regions = colorBlobRegions(_twoBlobs(w: w, h: h), w, h);
    expect(regions.length, 2);
    for (final r in regions) {
      expect(r.vertexCount, inInclusiveRange(4, 6));
      expect(r.aspect, inInclusiveRange(1.0, 2.6));
      expect(r.minAreaRect.length, 4);
      expect(r.area, greaterThan((w * h * 0.008).round()));
    }
  });
}
