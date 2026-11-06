import 'dart:math' as math;
import 'dart:typed_data';

import 'edge_quad.dart';
import 'region_quad.dart';

/// 强边墙：颜色梯度 → Otsu → NMS → 1px 膨胀。
Uint8List strongEdgeWall(Uint8List rgba, int w, int h) {
  final g = colorSobel(rgba, w, h);
  final thr = otsuGradThreshold(g);
  if (thr <= 0) return Uint8List(w * h);
  final nms = nonMaxSuppressAbs(g, thr);
  final out = Uint8List.fromList(nms);
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      if (nms[y * w + x] == 0) continue;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          out[(y + dy) * w + (x + dx)] = 1;
        }
      }
    }
  }
  return out;
}

/// 一条边是否有连续像素基础。
///
/// 沿边每 1px 采样，检查 3×3 邻域内是否有强边；最长连续段
/// ≥ max(6px, 边长×[minRunFrac]) 视为这条边有支撑。
bool sideSupported(
  (double, double) a,
  (double, double) b,
  Uint8List wall,
  int w,
  int h, {
  double minRunFrac = 0.5,
}) {
  final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 2) return false;
  final steps = math.max(1, len.round());
  var run = 0, best = 0;
  for (var s = 0; s <= steps; s++) {
    final t = s / steps;
    final x = (a.$1 + dx * t).round();
    final y = (a.$2 + dy * t).round();
    var ok = false;
    for (var yy = y - 1; yy <= y + 1 && !ok; yy++) {
      for (var xx = x - 1; xx <= x + 1; xx++) {
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        if (wall[yy * w + xx] != 0) {
          ok = true;
          break;
        }
      }
    }
    if (ok) {
      run++;
      if (run > best) best = run;
    } else {
      run = 0;
    }
  }
  return best >= math.max(6, len * minRunFrac);
}

/// 一个四边形有几条边有连续像素基础；画面边单独计数（出框棋子）。
({int supported, int frame}) sideSupportCount(
  List<(double, double)> quad,
  Uint8List wall,
  int w,
  int h, {
  double minRunFrac = 0.5,
}) {
  var supported = 0, frame = 0;
  bool nearFrame((double, double) p) =>
      p.$1 <= 2.5 || p.$2 <= 2.5 || p.$1 >= w - 3.5 || p.$2 >= h - 3.5;
  for (var i = 0; i < quad.length; i++) {
    final a = quad[i], b = quad[(i + 1) % quad.length];
    if (nearFrame(a) && nearFrame(b)) {
      frame++;
      continue;
    }
    if (sideSupported(a, b, wall, w, h, minRunFrac: minRunFrac)) {
      supported++;
    }
  }
  return (supported: supported, frame: frame);
}

/// 过滤没有足够连续边支撑的区域（默认至少 3 条边，含画面边）。
List<RegionQuad> filterBySideSupport(
  List<RegionQuad> regions,
  Uint8List wall,
  int w,
  int h, {
  int minSides = 3,
  double minRunFrac = 0.5,
}) {
  final kept = <RegionQuad>[];
  for (final r in regions) {
    final c = sideSupportCount(r.quad, wall, w, h, minRunFrac: minRunFrac);
    if (c.supported + c.frame >= minSides && c.supported >= 2) {
      kept.add(r);
    }
  }
  return kept;
}
