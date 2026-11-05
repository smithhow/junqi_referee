import 'dart:math' as math;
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
  // Task 2 起需要成对才保留：改为 3 对相邻块（水平间距 9px），
  // 三对面积不同，用于验证成对过滤后的面积降序截断。
  const origins = <(int, int)>[
    (80, 60),
    (208, 60),
    (80, 180),
    (188, 180),
    (80, 300),
    (168, 300),
  ];
  const sizes = <(int, int)>[
    (120, 72),
    (120, 72),
    (100, 60),
    (100, 60),
    (80, 48),
    (80, 48),
  ];
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120;
      for (var i = 0; i < colors.length; i++) {
        final ox = origins[i].$1, oy = origins[i].$2;
        if (x >= ox &&
            x < ox + sizes[i].$1 &&
            y >= oy &&
            y < oy + sizes[i].$2) {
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
  // Task 2 成对过滤需要不同颜色簇的同伙；给每个链式块下方放一个配对块。
  const partnerColors = <(int, int, int)>[
    (30, 30, 180),
    (30, 170, 60),
    (220, 30, 40),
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
        if (x >= ox && x < ox + 80 && y >= 248 && y < 308) {
          r = partnerColors[i].$1;
          g = partnerColors[i].$2;
          b = partnerColors[i].$3;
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

Uint8List _withIsolatedBlob({int w = 640, int h = 480}) {
  final rgba = _twoBlobs(w: w, h: h);
  // 左下角一个 100x100 肤色方块：面积在带内、近似四边形，但没有同伙
  for (var y = 360; y < 460; y++) {
    for (var x = 20; x < 120; x++) {
      final o = (y * w + x) * 4;
      rgba[o] = 200;
      rgba[o + 1] = 150;
      rgba[o + 2] = 120;
      rgba[o + 3] = 255;
    }
  }
  return rgba;
}

Uint8List _twoDifferentArea({int w = 640, int h = 480}) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120;
      // 左 241x181（长宽比 1.33）与右 181x136（长宽比 1.33）长宽比相同，
      // 仅面积比 43621/24616 ≈ 1.77 > 1.3，用于隔离面积比规则。
      if (y >= 150 && y <= 330 && x >= 80 && x <= 320) {
        r = 230; g = 140; b = 20;
      }
      if (y >= 150 && y <= 285 && x > 320 && x <= 501) {
        r = 110; g = 60; b = 200;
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

Uint8List _containedBlobPair({int w = 640, int h = 480}) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120;
      // 左侧大块与右侧大块：同尺寸、相邻 9px，正常成为一对。
      if (x >= 60 && x <= 259 && y >= 120 && y <= 299) {
        r = 230; g = 140; b = 20;
      }
      if (x >= 268 && x <= 467 && y >= 120 && y <= 299) {
        r = 110; g = 60; b = 200;
      }
      // 左侧大块内部的一对小块：若不做包含过滤，它们自身也能配对。
      if (x >= 100 && x <= 149 && y >= 160 && y <= 209) {
        r = 30; g = 170; b = 60;
      }
      if (x >= 158 && x <= 207 && y >= 160 && y <= 209) {
        r = 220; g = 30; b = 40;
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

/// 判断 [a] 在 [all] 中是否仍有配对块（复现成对过滤的几何条件）。
bool _hasPartnerIn(List<BlobRegion> all, BlobRegion a) {
  for (final b in all) {
    if (identical(a, b)) continue;
    if (a.colorCluster == b.colorCluster) continue;
    final mn = math.min(a.area, b.area);
    final mx = math.max(a.area, b.area);
    if (mx == 0 || mn / mx < 1 / 1.3) continue;
    if ((a.aspect - b.aspect).abs() > 0.4) continue;
    final dx = math.max(0, math.max(a.minX - b.maxX, b.minX - a.maxX));
    final dy = math.max(0, math.max(a.minY - b.maxY, b.minY - a.maxY));
    if (math.sqrt(dx * dx + dy * dy) >= 10) continue;
    if ((a.vertexCount - b.vertexCount).abs() > 2) continue;
    return true;
  }
  return false;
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

  test('超过 maxCandidates 时按整对截断，保留 4 块', () {
    const w = 640, h = 480;
    final regions =
        colorBlobRegions(_sixBlobs(w: w, h: h), w, h, k: 8);
    // maxCandidates=5 向下取偶数得到有效上限 4，只保留两对较大的块。
    expect(regions.length, 4);
    for (var i = 1; i < regions.length; i++) {
      expect(regions[i - 1].area, greaterThanOrEqualTo(regions[i].area));
    }
    expect(regions.where((r) => r.area <= 4000), isEmpty);
  });

  test('截断后每个候选仍保留自己的配对块', () {
    const w = 640, h = 480;
    final regions = colorBlobRegions(_sixBlobs(w: w, h: h), w, h,
        k: 8, maxCandidates: 5);
    expect(regions.length, 4);
    for (final r in regions) {
      expect(_hasPartnerIn(regions, r), isTrue,
          reason: 'area=${r.area} cluster=${r.colorCluster} 的块在截断后失去了配对块');
    }
  });

  test('被大块包含的小块在成对过滤前被剔除', () {
    const w = 640, h = 480;
    final regions = colorBlobRegions(_containedBlobPair(w: w, h: h), w, h,
        k: 8, maxCandidates: 4);
    // 左侧大块内部的一对小块质心落在左侧大块多边形内，应被剔除；
    // 只剩左右两个大块。
    expect(regions.length, 2);
    expect(regions.every((r) => r.area > 10000), isTrue);
  });

  test('孤立块（手指）被剔除，只留成对的两块', () {
    const w = 640, h = 480;
    final regions = colorBlobRegions(_withIsolatedBlob(w: w, h: h), w, h);
    expect(regions.length, 2);
  });

  test('面积比>1.3 的两块不配对 -> 空', () {
    const w = 640, h = 480;
    final regions = colorBlobRegions(_twoDifferentArea(w: w, h: h), w, h);
    expect(regions, isEmpty);
  });

  test('间距 50px 的两块不配对 -> 空', () {
    const w = 640, h = 480;
    final rgba = _twoBlobs(w: w, h: h);
    // 把右块整体右移 50px（先清空再重绘）
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = (y * w + x) * 4;
        if (x > 320 && y >= 150 && y <= 330) {
          rgba[o] = 120;
          rgba[o + 1] = 120;
          rgba[o + 2] = 120;
        }
        if (y >= 150 && y <= 330 && x >= 371 && x <= 611) {
          rgba[o] = 110;
          rgba[o + 1] = 60;
          rgba[o + 2] = 200;
        }
      }
    }
    final regions = colorBlobRegions(rgba, w, h);
    expect(regions, isEmpty);
  });

  test('链式合并后三块共享同一 colorCluster', () {
    const w = 640, h = 480;
    final regions = colorBlobRegions(_chainedBlobs(w: w, h: h), w, h,
        k: 8, maxCandidates: 6);
    expect(regions.length, 6);
    // 上方三块来自链式合并的同一颜色簇；下方三块为各自不同色的配对块。
    final chain = regions.where((r) => r.minY < 240).toList();
    expect(chain.length, 3);
    expect(chain.map((r) => r.colorCluster).toSet().length, 1);
  });
}
