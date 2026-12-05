import 'dart:math' as math;
import 'dart:typed_data';

import 'edge_quad.dart';
import 'region_quad.dart' show otsuGradThreshold, nonMaxSuppressAbs;

/// A piece bounding box: 4 rect corners plus long/short side lengths.
class WallPieceBox {
  final List<(double, double)> rect;
  final double longSide;
  final double shortSide;

  const WallPieceBox(this.rect, this.longSide, this.shortSide);

  double get aspect => shortSide <= 0 ? 999 : longSide / shortSide;
}

/// Wall-pixel based piece locator (validated: CAP51 51/51, REAL18 18/18).
///
/// Pipeline:
/// 1. Graded wall = colorSobel -> Otsu threshold -> NMS, at wall coefficient.
/// 2. Morphological closing (fill small breakpoints / gaps).
/// 3. Non-wall 4-connected components with piece-sized area are piece faces
///    (both enclosed and frame-clipped "missing corner" ones are included;
///    only the huge background is excluded by the area cap).
/// 4. Pair two piece-sized faces by long/short ratio + proximity.
/// 5. If only one face is found, translate it along a long-edge normal by its
///    short-side width (SAME orientation, NOT mirror) and pick the side whose
///    perimeter best rides on wall pixels as the second piece.
class WallPieceLocator {
  static const double wallCoeff = 0.6;
  static const double wallCoeffFallback = 0.5;

  // 尺寸闸以「归一化工作帧长边 ref=max(w,h)」为基准表达，而非绝对像素预设：
  // 任何分辨率先归一到同一长边，棋子长宽随 ref 等比缩放，故面积按 ref^2、
  // 边长/间距按 ref 缩放。基准值取自 ref=480 时的实测：面积 1500–12000、
  // 最短边 20、成对间距 45。
  static const double _refAt = 480.0;
  static const double pieceAreaMinFrac = 1500.0 / (_refAt * _refAt);
  static const double pieceAreaMaxFrac = 12000.0 / (_refAt * _refAt);
  static const double minSideFrac = 20.0 / _refAt;
  static const double maxGapFrac = 45.0 / _refAt;
  static const double sliverGapFrac = 6.0 / _refAt; // 细长条两半的最大接缝间距
  static const double matchTol = 0.78; // 两枚长/短比（无量纲）
  static const double translateMinCov = 0.5; // 平移枚周长贴墙覆盖率（无量纲）

  /// Returns 0, 1 or 2 piece boxes. When two are returned they are the pair.
  static List<WallPieceBox> locate(Uint8List rgba, int w, int h) {
    final g = colorSobel(rgba, w, h);
    final thr = otsuGradThreshold(g);
    if (thr <= 0) return const [];
    final ref = (w > h ? w : h).toDouble();
    final minArea = (pieceAreaMinFrac * ref * ref).round();
    final maxArea = (pieceAreaMaxFrac * ref * ref).round();
    final minSide = minSideFrac * ref;
    final maxGap = maxGapFrac * ref;
    List<WallPieceBox> single = const [];
    for (final coef in [wallCoeff, wallCoeffFallback]) {
      final base = nonMaxSuppressAbs(g, thr * coef);
      for (var r = 1; r <= 2; r++) {
        final wall = _close(base, w, h, r);
        final res = _solve(wall, base, w, h,
            minArea: minArea, maxArea: maxArea, minSide: minSide, maxGap: maxGap);
        if (res.length == 2) return res;
        if (res.length == 1 && single.isEmpty) single = res;
      }
    }
    return single;
  }

  static List<WallPieceBox> _solve(
    Uint8List wall,
    Uint8List base,
    int w,
    int h, {
    required int minArea,
    required int maxArea,
    required double minSide,
    required double maxGap,
  }) {
    final ref = (w > h ? w : h).toDouble();
    final faces = _pieceFaces(wall, w, h,
        minArea: minArea, maxArea: maxArea, minSide: minSide);
    // independent pair
    for (var i = 0; i < faces.length; i++) {
      for (var j = i + 1; j < faces.length; j++) {
        final a = faces[i], b = faces[j];
        final lr = math.min(a.longSide, b.longSide) / math.max(a.longSide, b.longSide);
        final sr = math.min(a.shortSide, b.shortSide) / math.max(a.shortSide, b.shortSide);
        if (lr < matchTol || sr < matchTol) continue;
        if (_bboxGap(a.rect, b.rect) > maxGap) continue;
        if (_halvesOfOnePiece(a, b, ref)) continue;
        return [a, b];
      }
    }
    if (faces.isEmpty) return const [];
    // translation fallback from the largest face
    final f = faces.first;
    final lens = _sideLens(f.rect);
    final shortLen = lens.reduce(math.min);
    final longSides = (lens[0] + lens[2]) >= (lens[1] + lens[3]) ? [0, 2] : [1, 3];
    double bestCov = -1;
    List<(double, double)>? bestRect;
    for (final si in longSides) {
      final a = f.rect[si], b = f.rect[(si + 1) % 4];
      final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
      final len = math.sqrt(dx * dx + dy * dy);
      if (len < 1e-6) continue;
      final nx = -dy / len, ny = dx / len;
      for (final sgn in [1.0, -1.0]) {
        final tx = nx * sgn * shortLen, ty = ny * sgn * shortLen;
        final tr = [for (final p in f.rect) (p.$1 + tx, p.$2 + ty)];
        final cov = _perimeterCov(tr, base, w, h);
        if (cov > bestCov) {
          bestCov = cov;
          bestRect = tr;
        }
      }
    }
    if (bestRect != null && bestCov >= translateMinCov) {
      final translated = WallPieceBox(bestRect, f.longSide, f.shortSide);
      if (_halvesOfOnePiece(f, translated, ref)) return [f];
      return [f, translated];
    }
    return [f];
  }

  static List<WallPieceBox> _pieceFaces(
    Uint8List wall,
    int w,
    int h, {
    required int minArea,
    required int maxArea,
    required double minSide,
  }) {
    final n = w * h;
    final label = Int32List(n)..fillRange(0, n, -1);
    final out = <WallPieceBox>[];
    const d4 = [(-1, 0), (1, 0), (0, -1), (0, 1)];
    for (var s = 0; s < n; s++) {
      if (wall[s] != 0 || label[s] != -1) continue;
      final q = <int>[s];
      label[s] = s;
      final cells = <int>[];
      var qh = 0;
      while (qh < q.length) {
        final idx = q[qh++];
        cells.add(idx);
        final x = idx % w, y = idx ~/ w;
        for (final d in d4) {
          final xx = x + d.$1, yy = y + d.$2;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          final ni = yy * w + xx;
          if (wall[ni] == 0 && label[ni] == -1) {
            label[ni] = s;
            q.add(ni);
          }
        }
      }
      if (cells.length < minArea || cells.length > maxArea) continue;
      final pts = <(double, double)>[
        for (final i in cells) ((i % w).toDouble(), (i ~/ w).toDouble()),
      ];
      final rect = _minAreaRect(_convexHull(pts));
      if (rect.length != 4) continue;
      final lens = _sideLens(rect);
      final lo = lens.reduce(math.min), hi = lens.reduce(math.max);
      if (lo < minSide) continue;
      out.add(WallPieceBox(rect, hi, lo));
    }
    out.sort((a, b) => (b.longSide * b.shortSide).compareTo(a.longSide * a.shortSide));
    return out;
  }

  static List<double> _sideLens(List<(double, double)> rect) {
    final ls = <double>[];
    for (var i = 0; i < 4; i++) {
      final a = rect[i], b = rect[(i + 1) % 4];
      ls.add(math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2)));
    }
    return ls;
  }

  static double _bboxGap(List<(double, double)> a, List<(double, double)> b) {
    double amin(Iterable<(double, double)> pts) => pts.map((p) => p.$1).reduce(math.min);
    double amax(Iterable<(double, double)> pts) => pts.map((p) => p.$1).reduce(math.max);
    double bmin(Iterable<(double, double)> pts) => pts.map((p) => p.$2).reduce(math.min);
    double bmax(Iterable<(double, double)> pts) => pts.map((p) => p.$2).reduce(math.max);
    final ax0 = amin(a), ax1 = amax(a), ay0 = bmin(a), ay1 = bmax(a);
    final bx0 = amin(b), bx1 = amax(b), by0 = bmin(b), by1 = bmax(b);
    final dx = math.max(0.0, math.max(ax0 - bx1, bx0 - ax1));
    final dy = math.max(0.0, math.max(ay0 - by1, by0 - ay1));
    return math.sqrt(dx * dx + dy * dy);
  }

  // 两框若是"同一枚棋子被切成两半"：它们的并集最小外接矩形≈单枚长宽比(1.1..1.9)
  // 且两框密铺该并集(fill>=0.75)、并彼此相邻/相接(gap 很小)。真两枚并排时并集
  // 长宽比≈0.7 或≈2.8（不落入该区间），据此区分。
  // 保守判据：先要求两枚都是细长条（sliver）。真棋子自身长宽比~1.4，
  // 短边并排的两枚真棋子并集 max/min 长宽比≈2/1.4≈1.43 会落入 1.1..1.9，
  // 单靠并集几何无法与"半枚"区分，故加 sliver 前置闸。
  // 已知残留（有意不覆盖）：一枚被切成两半但两半都不是细长条的情形
  // （如上下两字之间的横向缝），本保守复核不会拦截——当前数据未观察到。
  static bool _halvesOfOnePiece(WallPieceBox a, WallPieceBox b, double ref) {
    // 只有"两枚都是细长条"才可能是同一枚被切成两半；真棋子长宽比~1.4，不会触发。
    if (a.aspect < 2.2 || b.aspect < 2.2) return false;
    final unionPts = <(double, double)>[...a.rect, ...b.rect];
    final uRect = _minAreaRect(_convexHull(unionPts));
    if (uRect.length != 4) return false;
    final uLens = _sideLens(uRect);
    final uLong = uLens.reduce(math.max), uShort = uLens.reduce(math.min);
    if (uShort <= 0) return false;
    final uAspect = uLong / uShort;
    final uArea = uLong * uShort;
    final fill = uArea <= 0 ? 0.0 : (a.longSide * a.shortSide + b.longSide * b.shortSide) / uArea;
    final gap = _bboxGap(a.rect, b.rect);
    return uAspect >= 1.1 && uAspect <= 1.9 && fill >= 0.75 && gap <= sliverGapFrac * ref;
  }

  static double _perimeterCov(List<(double, double)> rect, Uint8List wall, int w, int h) {
    var hit = 0, tot = 0;
    for (var e = 0; e < 4; e++) {
      final a = rect[e], b = rect[(e + 1) % 4];
      final sl = math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2));
      final steps = math.max(2, (sl / 2).round());
      for (var s = 0; s <= steps; s++) {
        final t = s / steps;
        final px = a.$1 + (b.$1 - a.$1) * t, py = a.$2 + (b.$2 - a.$2) * t;
        tot++;
        var ok = false;
        for (var dy = -2; dy <= 2 && !ok; dy++) {
          for (var dx = -2; dx <= 2; dx++) {
            final xx = (px + dx).round(), yy = (py + dy).round();
            if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
            if (wall[yy * w + xx] != 0) { ok = true; break; }
          }
        }
        if (ok) hit++;
      }
    }
    return tot == 0 ? 0 : hit / tot;
  }

  static Uint8List _close(Uint8List src, int w, int h, int r) {
    var out = src;
    for (var it = 0; it < r; it++) {
      final dst = Uint8List.fromList(out);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          if (out[y * w + x] == 0) continue;
          for (var dy = -1; dy <= 1; dy++) {
            for (var dx = -1; dx <= 1; dx++) {
              final xx = x + dx, yy = y + dy;
              if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
              dst[yy * w + xx] = 1;
            }
          }
        }
      }
      out = dst;
    }
    for (var it = 0; it < r; it++) {
      final dst = Uint8List.fromList(out);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          if (out[y * w + x] == 0) continue;
          var keep = true;
          for (var dy = -1; dy <= 1 && keep; dy++) {
            for (var dx = -1; dx <= 1; dx++) {
              final xx = x + dx, yy = y + dy;
              if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
              if (out[yy * w + xx] == 0) { keep = false; break; }
            }
          }
          dst[y * w + x] = keep ? 1 : 0;
        }
      }
      out = dst;
    }
    return out;
  }

  static List<(double, double)> _convexHull(List<(double, double)> pts) {
    final p = [...pts]..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
    if (p.length < 3) return p;
    double cross((double, double) o, (double, double) a, (double, double) b) =>
        (a.$1 - o.$1) * (b.$2 - o.$2) - (a.$2 - o.$2) * (b.$1 - o.$1);
    final lo = <(double, double)>[];
    for (final q in p) {
      while (lo.length >= 2 && cross(lo[lo.length - 2], lo.last, q) <= 0) { lo.removeLast(); }
      lo.add(q);
    }
    final hi = <(double, double)>[];
    for (final q in p.reversed) {
      while (hi.length >= 2 && cross(hi[hi.length - 2], hi.last, q) <= 0) { hi.removeLast(); }
      hi.add(q);
    }
    lo.removeLast();
    hi.removeLast();
    return [...lo, ...hi];
  }

  static List<(double, double)> _minAreaRect(List<(double, double)> hull) {
    if (hull.length < 3) return hull;
    var bestArea = double.infinity;
    var best = <(double, double)>[];
    for (var i = 0; i < hull.length; i++) {
      final a = hull[i], b = hull[(i + 1) % hull.length];
      final ang = math.atan2(b.$2 - a.$2, b.$1 - a.$1);
      final ca = math.cos(ang), sa = math.sin(ang);
      var minX = double.infinity, minY = double.infinity, maxX = -double.infinity, maxY = -double.infinity;
      for (final p in hull) {
        final x = p.$1 * ca + p.$2 * sa, y = -p.$1 * sa + p.$2 * ca;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
      final ar = (maxX - minX) * (maxY - minY);
      if (ar < bestArea) {
        bestArea = ar;
        (double, double) back(double x, double y) => (x * ca - y * sa, x * sa + y * ca);
        best = [back(minX, minY), back(maxX, minY), back(maxX, maxY), back(minX, maxY)];
      }
    }
    return best;
  }
}
