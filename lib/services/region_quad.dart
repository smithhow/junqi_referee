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

List<RegionQuad> edgeRegions(
  Uint8List rgba,
  int w,
  int h, {
  double minFrac = 0.5,
  int dilate = 1,
  double minAreaFrac = 0.008,
  double maxAreaFrac = 0.20,
  double maxAspect = 2.6,
}) {
  final n = w * h;
  final g = colorSobel(rgba, w, h);
  var wall = nonMaxSuppress(g, minFrac: minFrac);
  for (var d = 0; d < dilate; d++) {
    wall = _dilate(wall, w, h);
  }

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
    var touchBorder = false;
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
      if (x == 0 || y == 0 || x == w - 1 || y == h - 1) touchBorder = true;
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
    final quad = touchBorder
        ? rect
        : _simplifyClosed(hull, 0.04 * _perimeter(hull));
    if (quad.length < 3) continue;
    out.add(RegionQuad(
        quad, compSize, mx / mn, minX, minY, maxX, maxY));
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

double _perimeter(List<(double, double)> pts) {
  var s = 0.0;
  for (var i = 0; i < pts.length; i++) {
    s += math.sqrt(_d2(pts[i], pts[(i + 1) % pts.length]));
  }
  return s;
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

List<(double, double)> _simplifyClosed(List<(double, double)> pts, double eps) {
  if (pts.length <= 4) return pts;
  var i0 = 0, i1 = 0;
  var best = -1.0;
  for (var i = 0; i < pts.length; i++) {
    for (var j = i + 1; j < pts.length; j++) {
      final d = _d2(pts[i], pts[j]);
      if (d > best) {
        best = d;
        i0 = i;
        i1 = j;
      }
    }
  }
  final a = <(double, double)>[];
  for (var i = i0; i <= i1; i++) {
    a.add(pts[i]);
  }
  final b = <(double, double)>[];
  for (var i = i1; i < pts.length; i++) {
    b.add(pts[i]);
  }
  for (var i = 0; i <= i0; i++) {
    b.add(pts[i]);
  }
  final ra = _dp(a, eps);
  final rb = _dp(b, eps);
  final out = <(double, double)>[...ra];
  for (var i = 1; i < rb.length - 1; i++) {
    out.add(rb[i]);
  }
  return out;
}

List<(double, double)> _dp(List<(double, double)> pts, double eps) {
  if (pts.length < 3) return pts;
  final keep = List<bool>.filled(pts.length, false);
  keep[0] = true;
  keep[pts.length - 1] = true;
  _dpRec(pts, 0, pts.length - 1, eps, keep);
  return [
    for (var i = 0; i < pts.length; i++)
      if (keep[i]) pts[i]
  ];
}

void _dpRec(
    List<(double, double)> pts, int i, int j, double eps, List<bool> keep) {
  if (j <= i + 1) return;
  final a = pts[i], b = pts[j];
  final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
  final len2 = dx * dx + dy * dy;
  var maxD = -1.0;
  var idx = -1;
  for (var k = i + 1; k < j; k++) {
    final p = pts[k];
    double d;
    if (len2 < 1e-9) {
      d = math.sqrt(_d2(p, a));
    } else {
      final t = ((p.$1 - a.$1) * dx + (p.$2 - a.$2) * dy) / len2;
      final tc = t.clamp(0.0, 1.0);
      final projx = a.$1 + tc * dx, projy = a.$2 + tc * dy;
      d = math.sqrt((p.$1 - projx) * (p.$1 - projx) +
          (p.$2 - projy) * (p.$2 - projy));
    }
    if (d > maxD) {
      maxD = d;
      idx = k;
    }
  }
  if (maxD > eps) {
    keep[idx] = true;
    _dpRec(pts, i, idx, eps, keep);
    _dpRec(pts, idx, j, eps, keep);
  }
}
