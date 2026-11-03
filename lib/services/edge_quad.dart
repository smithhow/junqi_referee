import 'dart:math' as math;
import 'dart:typed_data';

const int kEdgeWorkingLongSide = 480;

class GradMag {
  final Float32List mag, gx, gy;
  final int w, h;
  final double max;
  GradMag(this.mag, this.gx, this.gy, this.w, this.h, this.max);
}

GradMag colorSobel(Uint8List rgba, int w, int h) {
  final mag = Float32List(w * h);
  final gx = Float32List(w * h);
  final gy = Float32List(w * h);
  var m = 0.0;
  int px(int x, int y, int c) => rgba[(y * w + x) * 4 + c];
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      var best = 0.0, bgx = 0.0, bgy = 0.0;
      for (var c = 0; c < 3; c++) {
        final sx = (px(x + 1, y - 1, c) +
                2 * px(x + 1, y, c) +
                px(x + 1, y + 1, c)) -
            (px(x - 1, y - 1, c) +
                2 * px(x - 1, y, c) +
                px(x - 1, y + 1, c));
        final sy = (px(x - 1, y + 1, c) +
                2 * px(x, y + 1, c) +
                px(x + 1, y + 1, c)) -
            (px(x - 1, y - 1, c) +
                2 * px(x, y - 1, c) +
                px(x + 1, y - 1, c));
        final g = math.sqrt((sx * sx + sy * sy).toDouble());
        if (g > best) {
          best = g;
          bgx = sx.toDouble();
          bgy = sy.toDouble();
        }
      }
      final i = y * w + x;
      mag[i] = best;
      gx[i] = bgx;
      gy[i] = bgy;
      if (best > m) m = best;
    }
  }
  return GradMag(mag, gx, gy, w, h, m);
}

class EdgeChain {
  final List<int> px;
  EdgeChain(this.px);
}

class LineSeg {
  final double ax, ay, bx, by;
  const LineSeg(this.ax, this.ay, this.bx, this.by);
  double get len => math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
  double get angle => math.atan2(by - ay, bx - ax);
}

double _ptLineDist(
    double px, double py, double ax, double ay, double bx, double by) {
  final dx = bx - ax, dy = by - ay;
  final l2 = dx * dx + dy * dy;
  if (l2 == 0) {
    return math.sqrt((px - ax) * (px - ax) + (py - ay) * (py - ay));
  }
  final t = ((px - ax) * dx + (py - ay) * dy) / l2;
  final cx = ax + t * dx, cy = ay + t * dy;
  return math.sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));
}

List<LineSeg> fitSegments(EdgeChain chain, int w,
    {double maxErr = 3.0, int minSeg = 12}) {
  final pts = chain.px;
  double px(int i) => (pts[i] % w).toDouble();
  double py(int i) => (pts[i] ~/ w).toDouble();
  final segs = <LineSeg>[];
  void dp(int a, int b) {
    var maxD = 0.0;
    var idx = -1;
    for (var i = a + 1; i < b; i++) {
      final d = _ptLineDist(px(i), py(i), px(a), py(a), px(b), py(b));
      if (d > maxD) {
        maxD = d;
        idx = i;
      }
    }
    if (maxD > maxErr && idx > 0) {
      dp(a, idx);
      dp(idx, b);
      return;
    }
    final seg = LineSeg(px(a), py(a), px(b), py(b));
    if (seg.len >= minSeg) segs.add(seg);
  }

  if (pts.length >= 2) dp(0, pts.length - 1);
  return segs;
}

List<EdgeChain> traceChains(Uint8List edge, int w, int h, {int minLen = 24}) {
  final visited = Uint8List(w * h);
  int deg(int i) {
    final x = i % w, y = i ~/ w;
    var d = 0;
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        if (dx == 0 && dy == 0) continue;
        final xx = x + dx, yy = y + dy;
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        if (edge[yy * w + xx] != 0) d++;
      }
    }
    return d;
  }

  final starts = <int>[];
  for (var i = 0; i < w * h; i++) {
    if (edge[i] != 0 && deg(i) <= 1) starts.add(i);
  }
  int pickNext(int cur, int prev, Uint8List vis) {
    final x = cur % w, y = cur ~/ w;
    final hx = prev < 0 ? 0 : x - prev % w;
    final hy = prev < 0 ? 0 : y - prev ~/ w;
    var best = -1;
    var bestCos = -2.0;
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        if (dx == 0 && dy == 0) continue;
        final xx = x + dx, yy = y + dy;
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        final n = yy * w + xx;
        if (edge[n] == 0 || vis[n] != 0) continue;
        if (prev < 0) return n;
        final cos = (hx * dx + hy * dy) /
            math.sqrt((dx * dx + dy * dy).toDouble());
        if (cos > bestCos) {
          bestCos = cos;
          best = n;
        }
      }
    }
    if (best < 0) return -1;
    // 仅剩反向折返时结束，避免链在分叉处原地回折
    if (bestCos < 0) return -1;
    return best;
  }

  final out = <EdgeChain>[];
  void walk(int start) {
    if (visited[start] != 0) return;
    final chain = <int>[start];
    visited[start] = 1;
    var cur = start;
    var prev = -1;
    while (true) {
      final n = pickNext(cur, prev, visited);
      if (n < 0) break;
      chain.add(n);
      visited[n] = 1;
      prev = cur;
      cur = n;
    }
    if (chain.length >= minLen) out.add(EdgeChain(chain));
  }

  for (final s in starts) {
    walk(s);
  }
  // 无端点闭合环：任取未访问边像素起链
  for (var i = 0; i < w * h; i++) {
    if (edge[i] != 0 && visited[i] == 0) walk(i);
  }
  return out;
}

class Quad {
  final List<(double, double)> corners;
  Quad(this.corners);
}

(double, double)? _intersect(LineSeg s1, LineSeg s2) {
  final d1x = s1.bx - s1.ax, d1y = s1.by - s1.ay;
  final d2x = s2.bx - s2.ax, d2y = s2.by - s2.ay;
  final den = d1x * d2y - d1y * d2x;
  if (den.abs() < 1e-6) return null;
  final t = ((s2.ax - s1.ax) * d2y - (s2.ay - s1.ay) * d2x) / den;
  return (s1.ax + t * d1x, s1.ay + t * d1y);
}

double _normDeg(double d) {
  var r = d % 180;
  if (r < 0) r += 180;
  return r;
}

List<Quad> quadsFromSegments(List<LineSeg> segs, int w, int h,
    {double maxAngleDeg = 20, double minSide = 60, double maxSide = 900}) {
  double angDiff(double a, double b) {
    final d = _normDeg((a - b) * 180 / math.pi);
    return d > 90 ? 180 - d : d;
  }

  final out = <Quad>[];
  final n = segs.length;
  for (var i = 0; i < n; i++) {
    for (var j = i + 1; j < n; j++) {
      if (angDiff(segs[i].angle, segs[j].angle) > maxAngleDeg) continue;
      for (var k = 0; k < n; k++) {
        if (k == i || k == j) continue;
        if ((angDiff(segs[i].angle, segs[k].angle) - 90).abs() > maxAngleDeg) {
          continue;
        }
        for (var l = k + 1; l < n; l++) {
          if (l == i || l == j) continue;
          if ((angDiff(segs[i].angle, segs[l].angle) - 90).abs() >
              maxAngleDeg) {
            continue;
          }
          if (angDiff(segs[k].angle, segs[l].angle) > maxAngleDeg) continue;
          final p1 = _intersect(segs[i], segs[k]);
          final p2 = _intersect(segs[i], segs[l]);
          final p3 = _intersect(segs[j], segs[l]);
          final p4 = _intersect(segs[j], segs[k]);
          if (p1 == null || p2 == null || p3 == null || p4 == null) continue;
          final corners = [p1, p2, p3, p4];
          var ok = true;
          // 内角检查：四角均须落在 90°±maxAngleDeg（默认 70°–110°），同时保证凸性。
          for (var s = 0; s < 4; s++) {
            final ang = _cornerAngleDeg(corners[(s + 3) % 4], corners[s],
                corners[(s + 1) % 4]);
            if ((ang - 90).abs() > maxAngleDeg) {
              ok = false;
              break;
            }
          }
          if (!ok) continue;
          for (var s = 0; s < 4; s++) {
            final a = corners[s], b = corners[(s + 1) % 4];
            final len = math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) +
                (a.$2 - b.$2) * (a.$2 - b.$2));
            if (len < minSide || len > maxSide) {
              ok = false;
              break;
            }
          }
          if (!ok) continue;
          if (!_nearSpan(p1, segs[i], segs[k]) ||
              !_nearSpan(p2, segs[i], segs[l]) ||
              !_nearSpan(p3, segs[j], segs[l]) ||
              !_nearSpan(p4, segs[j], segs[k])) {
            continue;
          }
          final area = _polyArea(corners);
          if (area < w * h * 0.008 || area > w * h * 0.6) continue;
          out.add(Quad(corners));
        }
      }
    }
  }
  return _dropContained(_dedupeQuads(out));
}

double _cornerAngleDeg(
    (double, double) prev, (double, double) c, (double, double) next) {
  final v1x = prev.$1 - c.$1, v1y = prev.$2 - c.$2;
  final v2x = next.$1 - c.$1, v2y = next.$2 - c.$2;
  final l1 = math.sqrt(v1x * v1x + v1y * v1y);
  final l2 = math.sqrt(v2x * v2x + v2y * v2y);
  if (l1 == 0 || l2 == 0) return 0;
  var cos = (v1x * v2x + v1y * v2y) / (l1 * l2);
  if (cos < -1) cos = -1;
  if (cos > 1) cos = 1;
  return math.acos(cos) * 180 / math.pi;
}

bool _pointInPoly((double, double) p, List<(double, double)> c) {
  for (var i = 0; i < c.length; i++) {
    final a = c[i], b = c[(i + 1) % c.length];
    final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
    final l2 = dx * dx + dy * dy;
    if (l2 == 0) continue;
    final t = ((p.$1 - a.$1) * dx + (p.$2 - a.$2) * dy) / l2;
    if (t < -1e-9 || t > 1 + 1e-9) continue;
    final cx = a.$1 + t * dx, cy = a.$2 + t * dy;
    final ex = p.$1 - cx, ey = p.$2 - cy;
    if (ex * ex + ey * ey < 1e-6) return true; // 边界视为包含
  }
  var inside = false;
  for (var i = 0, j = c.length - 1; i < c.length; j = i++) {
    final xi = c[i].$1, yi = c[i].$2;
    final xj = c[j].$1, yj = c[j].$2;
    if ((yi > p.$2) != (yj > p.$2) &&
        p.$1 < (xj - xi) * (p.$2 - yi) / (yj - yi) + xi) {
      inside = !inside;
    }
  }
  return inside;
}

List<Quad> _dropContained(List<Quad> qs) {
  final kept = <Quad>[];
  for (final q in qs) {
    final a = _polyArea(q.corners);
    var contained = false;
    for (final o in qs) {
      if (o == q) continue;
      if (_polyArea(o.corners) <= a) continue;
      if (q.corners.every((p) => _pointInPoly(p, o.corners))) {
        contained = true;
        break;
      }
    }
    if (!contained) kept.add(q);
  }
  return kept;
}

bool _nearSpan((double, double) p, LineSeg a, LineSeg b, {double tol = 25}) {
  double d((double, double) q, LineSeg s) {
    final dx = s.bx - s.ax, dy = s.by - s.ay;
    final l2 = dx * dx + dy * dy;
    if (l2 == 0) return 1e9;
    final t = ((q.$1 - s.ax) * dx + (q.$2 - s.ay) * dy) / l2;
    if (t < -tol / math.sqrt(l2) || t > 1 + tol / math.sqrt(l2)) return 1e9;
    return 0;
  }

  return d(p, a) == 0 && d(p, b) == 0;
}

double _polyArea(List<(double, double)> c) {
  var s = 0.0;
  for (var i = 0; i < c.length; i++) {
    final a = c[i], b = c[(i + 1) % c.length];
    s += a.$1 * b.$2 - b.$1 * a.$2;
  }
  return s.abs() / 2;
}

(double, double) _centroidQ(Quad q) {
  var x = 0.0, y = 0.0;
  for (final p in q.corners) {
    x += p.$1;
    y += p.$2;
  }
  return (x / q.corners.length, y / q.corners.length);
}

List<Quad> _dedupeQuads(List<Quad> qs) {
  final kept = <Quad>[];
  for (final q in qs) {
    final c = _centroidQ(q);
    final a = _polyArea(q.corners);
    var dup = false;
    for (final o in kept) {
      final oc = _centroidQ(o);
      final od = math.sqrt(
          (c.$1 - oc.$1) * (c.$1 - oc.$1) + (c.$2 - oc.$2) * (c.$2 - oc.$2));
      final oa = _polyArea(o.corners);
      if (od < 20 && (a > oa ? a / oa : oa / a) < 1.3) {
        dup = true;
        break;
      }
    }
    if (!dup) kept.add(q);
  }
  return kept;
}

Uint8List nonMaxSuppress(GradMag g, {double minFrac = 0.85}) {
  final w = g.w, h = g.h;
  final out = Uint8List(w * h);
  final thr = g.max * minFrac;
  if (thr <= 0) return out;
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      final m = g.mag[i];
      if (m < thr) continue;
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

List<Quad> detectQuads(Uint8List rgba, int w, int h,
    {double minFrac = 0.85, int minChain = 24, double maxErr = 3.0}) {
  final g = colorSobel(rgba, w, h);
  final edge = nonMaxSuppress(g, minFrac: minFrac);
  final chains = traceChains(edge, w, h, minLen: minChain);
  final segs = <LineSeg>[];
  for (final c in chains) {
    segs.addAll(fitSegments(c, w, maxErr: maxErr));
  }
  return quadsFromSegments(segs, w, h);
}
