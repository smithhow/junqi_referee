import 'dart:math' as math;
import 'dart:typed_data';

import 'edge_quad.dart';

class RegionQuad {
  final List<(double, double)> quad;
  final int area;
  final double aspect;
  final int minX, minY, maxX, maxY;

  RegionQuad(this.quad, this.area, this.aspect, this.minX, this.minY,
      this.maxX, this.maxY);
}

double otsuGradThreshold(GradMag g) {
  final maxBin = g.max.ceil();
  if (maxBin <= 0) return 0;
  final bins = Int32List(maxBin + 1);
  var total = 0;
  for (var y = 1; y < g.h - 1; y++) {
    for (var x = 1; x < g.w - 1; x++) {
      final v = g.mag[y * g.w + x].round().clamp(0, maxBin);
      bins[v]++;
      total++;
    }
  }
  if (total == 0) return 0;
  var sum = 0.0;
  for (var i = 0; i <= maxBin; i++) {
    sum += i * bins[i];
  }
  var sumB = 0.0, wB = 0;
  var best = -1.0, thr = 0;
  for (var t = 0; t <= maxBin; t++) {
    wB += bins[t];
    if (wB == 0) continue;
    final wF = total - wB;
    if (wF == 0) break;
    sumB += t * bins[t];
    final mB = sumB / wB;
    final mF = (sum - sumB) / wF;
    final between = wB * wF * (mB - mF) * (mB - mF);
    if (between > best) {
      best = between;
      thr = t;
    }
  }
  return thr.toDouble();
}

Uint8List nonMaxSuppressAbs(GradMag g, double absThreshold) {
  final w = g.w, h = g.h;
  final out = Uint8List(w * h);
  if (absThreshold <= 0) return out;
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      final m = g.mag[i];
      if (m < absThreshold) continue;
      final ax = g.gx[i].abs(), ay = g.gy[i].abs();
      int nx, ny;
      if (ax >= ay * 2) {
        nx = 1;
        ny = 0;
      } else if (ay >= ax * 2) {
        nx = 0;
        ny = 1;
      } else {
        nx = g.gx[i] >= 0 ? 1 : -1;
        ny = g.gy[i] >= 0 ? 1 : -1;
      }
      final m1 = g.mag[(y - ny) * w + (x - nx)];
      final m2 = g.mag[(y + ny) * w + (x + nx)];
      if (m >= m1 && m > m2) out[i] = 1;
    }
  }
  return out;
}

/// 判定“边缘量偏少”的比例：主阈值边缘像素 < 该比例 × 总像素 时走兜底。
const double _kLowEdgeFrac = 0.005;

/// 稀疏边缘场景沿用旧的相对阈值兜底（相对 [GradMag.max]）。
const double _kSparseFallbackFrac = 0.25;

/// 主阈值不足两块时，放宽最小面积后按阈值升序尝试的相对阈值阶梯。
const List<double> _kRelaxedThresholdFracs = [
  0.04,
  0.06,
  0.08,
  0.10,
  0.12,
  0.15,
  0.18,
  0.20,
  0.25,
  0.30,
];

/// 放宽后的最小面积比例（与调用方的 [minAreaFrac] 取较小者）。
const double _kRelaxedMinAreaFrac = 0.002;

List<RegionQuad> edgeRegions(
  Uint8List rgba,
  int w,
  int h, {
  double minFrac = 0.5,
  int dilate = 1,
  double minAreaFrac = 0.008,
  double maxAreaFrac = 0.20,
  double maxAspect = 2.6,
  double? absThreshold,
}) {
  final n = w * h;
  final g = colorSobel(rgba, w, h);

  Uint8List wallFor(double thr) {
    var wall = nonMaxSuppressAbs(g, thr);
    for (var d = 0; d < dilate; d++) {
      wall = _dilate(wall, w, h);
    }
    return wall;
  }

  List<RegionQuad> regionsFor(double thr) => _regionsFromWall(
      wallFor(thr), w, h, minAreaFrac, maxAreaFrac, maxAspect);

  final primary = absThreshold ?? otsuGradThreshold(g);
  final primaryWall = nonMaxSuppressAbs(g, primary);
  var edgeCount = 0;
  for (final v in primaryWall) {
    if (v != 0) edgeCount++;
  }
  final lowEdges = edgeCount < (n * _kLowEdgeFrac).round();

  final regions = _regionsFromWall(
      wallFor(primary), w, h, minAreaFrac, maxAreaFrac, maxAspect);

  final relaxedMinArea = math.min(minAreaFrac, _kRelaxedMinAreaFrac);
  List<RegionQuad> relaxedFor(double thr) => _regionsFromWall(
      wallFor(thr), w, h, relaxedMinArea, maxAreaFrac, maxAspect);

  // 显式阈值契约：不更换阈值，只允许“放宽最小面积”重试一次；且必须对区域数
  // 单调不降——只有候选更多时才替换主结果，保证主结果 >=2 时不会被降级。
  if (absThreshold != null) {
    final relaxed = relaxedFor(primary);
    return relaxed.length > regions.length ? relaxed : regions;
  }

  // 主阈值边缘量充足且已给出至少两块区域：保持原有行为直接返回。
  if (regions.length >= 2 && !lowEdges) return regions;

  // 以下兜底共用“最大有效区域数”规则：只接受比当前更多的候选；平局保留更早
  // 的候选（主阈值优先）。因此主结果 >=2 时绝不会被 0/1 块的兜底替换。
  var best = regions;
  void consider(List<RegionQuad> candidate) {
    if (candidate.length > best.length) best = candidate;
  }

  // 边缘量偏少但主阈值已给出至少两块区域：沿用旧的相对阈值兜底，但仍走
  // 最大计数规则（旧实现无条件返回该兜底，可能把 >=2 降级成 0/1）。
  if (lowEdges) {
    consider(regionsFor(_kSparseFallbackFrac * g.max));
    consider(regionsFor(minFrac * g.max));
  }

  // 主阈值不足两块：放宽最小面积后按“阈值升序”逐级尝试。升序（低阈值→高阈值）
  // 让我们先看到边缘更多的候选；最终仍取最大计数，故顺序只影响平局归属。
  // 阈值集合会去重，并显式包含主阈值与 minFrac*g.max。
  if (regions.length < 2) {
    final thresholds = <double>{
      primary,
      for (final f in _kRelaxedThresholdFracs) f * g.max,
      minFrac * g.max,
    }.where((t) => t > 0).toList()
      ..sort();
    for (final thr in thresholds) {
      consider(relaxedFor(thr));
    }
  }
  return best;
}

List<RegionQuad> _regionsFromWall(
  Uint8List wall,
  int w,
  int h,
  double minAreaFrac,
  double maxAreaFrac,
  double maxAspect,
) {
  final n = w * h;
  final minArea = (n * minAreaFrac).round();
  final maxArea = (n * maxAreaFrac).round();
  final visited = Uint8List(n);
  final queue = Int32List(n);
  final out = <RegionQuad>[];

  for (var start = 0; start < n; start++) {
    if (wall[start] != 0 || visited[start] != 0) continue;
    visited[start] = 1;
    var qh = 0, qt = 0;
    queue[qt++] = start;
    final pts = <(double, double)>[];
    var compSize = 0;
    var tooBig = false;
    var minX = w, minY = h, maxX = -1, maxY = -1;
    while (qh < qt) {
      final idx = queue[qh++];
      compSize++;
      final x = idx % w, y = idx ~/ w;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
      if (compSize > maxArea) tooBig = true;
      var isBoundary = (x == 0 || y == 0 || x == w - 1 || y == h - 1);
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) {
            isBoundary = true;
            continue;
          }
          final ni = yy * w + xx;
          if (wall[ni] != 0) {
            isBoundary = true;
          } else if (visited[ni] == 0) {
            visited[ni] = 1;
            queue[qt++] = ni;
          }
        }
      }
      if (isBoundary && !tooBig) {
        pts.add((x.toDouble(), y.toDouble()));
      }
    }
    if (tooBig || compSize < minArea) continue;
    final hull = _convexHull(pts);
    if (hull.length < 3) continue;
    final rect = _minAreaRect(hull);
    if (rect.length != 4) continue;
    final sides = <double>[
      for (var i = 0; i < 4; i++)
        math.sqrt(_d2(rect[i], rect[(i + 1) % 4])),
    ];
    final mn = sides.reduce(math.min);
    final mx = sides.reduce(math.max);
    if (mn <= 0 || mx / mn > maxAspect) continue;
    out.add(RegionQuad(
        rect, compSize, mx / mn, minX, minY, maxX, maxY));
  }

  out.sort((a, b) => b.area.compareTo(a.area));
  final kept = <RegionQuad>[];
  for (final r in out) {
    final c = _centroid(r.quad);
    final contained = out.any((o) =>
        !identical(o, r) &&
        o.area > r.area &&
        o.quad.length >= 3 &&
        _pointInPoly(c, o.quad));
    if (!contained) kept.add(r);
  }
  return kept;
}

Uint8List _dilate(Uint8List src, int w, int h) {
  final dst = Uint8List.fromList(src);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (src[y * w + x] == 0) continue;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          dst[yy * w + xx] = 1;
        }
      }
    }
  }
  return dst;
}

List<(double, double)> _convexHull(List<(double, double)> pts) {
  final p = [...pts]
    ..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  if (p.length < 3) return p;
  double cross((double, double) o, (double, double) a, (double, double) b) =>
      (a.$1 - o.$1) * (b.$2 - o.$2) - (a.$2 - o.$2) * (b.$1 - o.$1);
  final lower = <(double, double)>[];
  for (final q in p) {
    while (lower.length >= 2 &&
        cross(lower[lower.length - 2], lower.last, q) <= 0) {
      lower.removeLast();
    }
    lower.add(q);
  }
  final upper = <(double, double)>[];
  for (final q in p.reversed) {
    while (upper.length >= 2 &&
        cross(upper[upper.length - 2], upper.last, q) <= 0) {
      upper.removeLast();
    }
    upper.add(q);
  }
  lower.removeLast();
  upper.removeLast();
  return [...lower, ...upper];
}

List<(double, double)> _minAreaRect(List<(double, double)> hull) {
  if (hull.length < 3) return hull;
  var bestArea = double.infinity;
  var best = <(double, double)>[];
  for (var i = 0; i < hull.length; i++) {
    final a = hull[i], b = hull[(i + 1) % hull.length];
    final ang = math.atan2(b.$2 - a.$2, b.$1 - a.$1);
    final ca = math.cos(ang), sa = math.sin(ang);
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (final p in hull) {
      final x = p.$1 * ca + p.$2 * sa;
      final y = -p.$1 * sa + p.$2 * ca;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
    final ar = (maxX - minX) * (maxY - minY);
    if (ar < bestArea) {
      bestArea = ar;
      (double, double) back(double x, double y) =>
          (x * ca - y * sa, x * sa + y * ca);
      best = [
        back(minX, minY),
        back(maxX, minY),
        back(maxX, maxY),
        back(minX, maxY),
      ];
    }
  }
  return best;
}

double _d2((double, double) a, (double, double) b) {
  final dx = a.$1 - b.$1, dy = a.$2 - b.$2;
  return dx * dx + dy * dy;
}

(double, double) _centroid(List<(double, double)> q) {
  var x = 0.0, y = 0.0;
  for (final p in q) {
    x += p.$1;
    y += p.$2;
  }
  return (x / q.length, y / q.length);
}

bool _pointInPoly((double, double) p, List<(double, double)> poly) {
  var inside = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final xi = poly[i].$1, yi = poly[i].$2;
    final xj = poly[j].$1, yj = poly[j].$2;
    if (((yi > p.$2) != (yj > p.$2)) &&
        (p.$1 < (xj - xi) * (p.$2 - yi) / (yj - yi) + xi)) {
      inside = !inside;
    }
  }
  return inside;
}

