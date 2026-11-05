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

Uint8List _sixBlobs({int w = 640, int h = 480}) {
  const colors = <(int, int, int)>[
    (230, 140, 20),
    (110, 60, 200),
    (20, 80, 220),
    (30, 170, 60),
    (220, 30, 40),
    (150, 90, 40),
  ];
  const origins = <(int, int)>[
    (50, 100),
    (250, 100),
    (450, 100),
    (50, 300),
    (250, 300),
    (450, 300),
  ];
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120;
      for (var i = 0; i < colors.length; i++) {
        final ox = origins[i].$1, oy = origins[i].$2;
        if (x >= ox && x < ox + 100 && y >= oy && y < oy + 60) {
          r = colors[i].$1;
          g = colors[i].$2;
          b = colors[i].$3;
          break;
        }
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

Uint8List _chainedBlobs({int w = 640, int h = 480}) {
  const colors = <(int, int, int)>[
    (100, 100, 100),
    (108, 100, 100),
    (116, 100, 100),
  ];
  const origins = <(int, int)>[
    (80, 180),
    (280, 180),
    (480, 180),
  ];
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 200, g = 200, b = 200;
      for (var i = 0; i < colors.length; i++) {
        final ox = origins[i].$1, oy = origins[i].$2;
        if (x >= ox && x < ox + 80 && y >= oy && y < oy + 60) {
          r = colors[i].$1;
          g = colors[i].$2;
          b = colors[i].$3;
          break;
        }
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

  test('超过 maxCandidates 时 Task 1 仍返回全部有效块', () {
    const w = 640, h = 480;
    final regions =
        colorBlobRegions(_sixBlobs(w: w, h: h), w, h, k: 8);
    expect(regions.length, 6);
  });

  test('链式合并后 colorCluster 取组内最小簇 id', () {
    const w = 640, h = 480;
    final regions = colorBlobRegions(_chainedBlobs(w: w, h: h), w, h);
    expect(regions.length, 3);
    expect(regions.map((r) => r.colorCluster).toSet(), {1});
  });
}
