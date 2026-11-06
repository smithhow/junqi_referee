import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/region_quad.dart';
import 'package:junqi_referee/services/region_side_support.dart';

Uint8List _twoPieces(int w, int h) {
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
  return rgba;
}

void main() {
  test('side support: 单边墙只算 1 条，四边墙算 4 条', () {
    const w = 100, h = 100;
    final one = Uint8List(w * h);
    for (var x = 10; x <= 90; x++) {
      one[10 * w + x] = 1;
    }
    final r = sideSupportCount(const [
      (10.0, 10.0),
      (90.0, 10.0),
      (90.0, 90.0),
      (10.0, 90.0),
    ], one, w, h);
    expect(r.supported, 1);
    expect(r.frame, 0);

    final four = Uint8List(w * h);
    for (var x = 10; x <= 90; x++) {
      four[10 * w + x] = 1;
      four[90 * w + x] = 1;
    }
    for (var y = 10; y <= 90; y++) {
      four[y * w + 10] = 1;
      four[y * w + 90] = 1;
    }
    final r4 = sideSupportCount(const [
      (10.0, 10.0),
      (90.0, 10.0),
      (90.0, 90.0),
      (10.0, 90.0),
    ], four, w, h);
    expect(r4.supported, 4);
  });

  test('side support filter keeps the two real rectangles', () {
    const w = 640, h = 480;
    final rgba = _twoPieces(w, h);
    final wall = strongEdgeWall(rgba, w, h);
    final regions = edgeRegions(rgba, w, h);
    final kept = filterBySideSupport(regions, wall, w, h);
    expect(regions.length, greaterThanOrEqualTo(2));
    expect(kept.length, 2);
  });
}
