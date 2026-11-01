import 'dart:math' as math;
import 'dart:typed_data';

/// 按底色把画面分割成"色块"，取每块的外轮廓（连续像素）→ 凸包 →
/// Douglas-Peucker 简化为四边形。返回的四角是轮廓的近似（圆角处略内收，
/// 利于取色/OCR）。接缝即相邻两色块共享的那条边界。
///
/// 纯像素运算，不依赖 OpenCV。
List<List<(double, double)>> colorBlobQuads(
  Uint8List rgba,
  int w,
  int h, {
  double minAreaFrac = 0.008,
  double maxAreaFrac = 0.20,
  double simplifyFrac = 0.04,
}) {
  final n = w * h;
  final labels = Uint8List(n);
  for (var i = 0; i < n; i++) {
    final o = i * 4;
    labels[i] = _label(rgba[o], rgba[o + 1], rgba[o + 2]);
  }
  final comp = Int32List(n);
  final queue = Int32List(n);
  var nextId = 1;
  final minArea = (n * minAreaFrac).round();
  final maxArea = (n * maxAreaFrac).round();
  final quads = <List<(double, double)>>[];

  for (var start = 0; start < n; start++) {
    final lab = labels[start];
    if (lab == 0 || comp[start] != 0) continue;
    final id = nextId++;
    comp[start] = id;
    var qh = 0, qt = 0;
    queue[qt++] = start;
    // 只收集**边界像素**（连续边缘）；内部像素不参与凸包，避免对巨大色块
    // （背景/天花板）做昂贵运算。面积另用 compSize 统计。
    final pts = <(double, double)>[];
    var touchBorder = false;
    var tooBig = false;
    var compSize = 0;
    while (qh < qt) {
      final idx = queue[qh++];
      compSize++;
      final x = idx % w, y = idx ~/ w;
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
          if (labels[ni] != lab) {
            isBoundary = true;
          } else if (comp[ni] == 0) {
            comp[ni] = id;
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
    if (hull.length < 4) continue;
    // 出框棋子：可见面被画面截断，用最小外接（旋转）矩形近似可见面；
    // 画面内棋子：用连续轮廓多边形化得到贴合边缘的四边形。
    final quad = touchBorder
        ? _minAreaRect(hull)
        : _simplifyClosed(hull, simplifyFrac * _perimeter(hull));
    if (quad.length == 4 && _area(quad) > minArea) {
      // 剔除细长背景条（棋子长宽比通常 1~1.6）
      final sides = <double>[
        for (var i = 0; i < 4; i++)
          math.sqrt(_d2(quad[i], quad[(i + 1) % 4])),
      ];
      final mn = sides.reduce(math.min);
      final mx = sides.reduce(math.max);
      if (mn > 0 && mx / mn <= 2.6) {
        quads.add(quad);
      }
    }
  }
  quads.sort((a, b) => _area(b).compareTo(_area(a)));
  // 去掉"被另一个更大四边形包含"的小框（棋子面上的白字常被当成白块）
  final kept = <List<(double, double)>>[];
  for (final q in quads) {
    final c = _centroid(q);
    final a = _area(q);
    final contained = quads.any((o) =>
        !identical(o, q) && _area(o) > a && _pointInPoly(c, o));
    if (!contained) kept.add(q);
  }
  return kept;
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

/// 底色标签：0=非底色, 1=blue, 2=green, 3=yellow, 4=white。
/// 色相为 OpenCV 口径（0–180）。
int _label(int r, int g, int b) {
  final hsv = _hsv(r, g, b);
  final h = hsv.$1, s = hsv.$2, v = hsv.$3;
  if (s <= 0.10 && v >= 0.51) return 4; // white（严饱和：白面偏暗也整块收，米色墙 s~0.16 被排除）
  if (h >= 95 && h < 140 && s >= 0.31 && v >= 0.25) return 1; // blue
  if (h >= 40 && h < 95 && s >= 0.27 && v >= 0.20) return 2; // green
  if (h >= 18 && h < 40 && s >= 0.55 && v >= 0.35) return 3; // yellow
  return 0;
}

(double, double, double) _hsv(int r, int g, int b) {
  final rd = r / 255.0, gd = g / 255.0, bd = b / 255.0;
  final mx = math.max(rd, math.max(gd, bd));
  final mn = math.min(rd, math.min(gd, bd));
  final d = mx - mn;
  var h = 0.0;
  if (d > 0) {
    if (mx == rd) {
      h = 60 * (((gd - bd) / d) % 6);
    } else if (mx == gd) {
      h = 60 * (((bd - rd) / d) + 2);
    } else {
      h = 60 * (((rd - gd) / d) + 4);
    }
  }
  if (h < 0) h += 360;
  h /= 2.0; // 0-180
  final s = mx == 0 ? 0.0 : d / mx;
  return (h, s, mx);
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

/// 最小面积旋转外接矩形（枚举凸包每条边，取面积最小者）。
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

double _area(List<(double, double)> pts) {
  var s = 0.0;
  for (var i = 0; i < pts.length; i++) {
    final a = pts[i], b = pts[(i + 1) % pts.length];
    s += a.$1 * b.$2 - b.$1 * a.$2;
  }
  return s.abs() / 2;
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
