import 'dart:math' as math;
import 'dart:typed_data';

import 'edge_quad.dart';
import 'region_quad.dart';

/// 在品红 NMS 边点上拟合“日”字网格：一个方向 3 条线，另一个方向 2 条线。
/// 两颗相邻棋子就是两个共享接缝的格子。
///
/// 闪光灯下，圆角棱会在轮廓内产生一条与真实边缘平行的亮线。这里不按边线
/// 强度选线，而是只接受能形成两个宽度接近的格子的线组；内棱线只会形成细条
/// 格，因此会被淘汰。
List<RegionQuad> fitEdgeGridQuads(
  Uint8List rgba,
  int w,
  int h, {
  double? absThreshold,
  double minAreaFrac = 0.008,
  double maxAreaFrac = 0.20,
  double maxAspect = 2.2,
  double minCoverage = 0.55,
}) {
  final g = colorSobel(rgba, w, h);
  final thr = absThreshold ?? otsuGradThreshold(g);
  if (thr <= 0) return const [];
  final wall = nonMaxSuppressAbs(g, thr);

  final xs = <double>[];
  final ys = <double>[];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (wall[y * w + x] != 0) {
        xs.add(x.toDouble());
        ys.add(y.toDouble());
      }
    }
  }
  if (xs.length < 20) return const [];

  final n = w * h;
  final minArea = n * minAreaFrac;
  final maxArea = n * maxAreaFrac;
  _GridBest? best;
  _GridBest? fallback;

  for (var deg = 0; deg < 180; deg += 2) {
    final rad = deg * math.pi / 180;
    final ux = math.cos(rad), uy = math.sin(rad);
    final vx = -uy, vy = ux;

    var minU = double.infinity, maxU = -double.infinity;
    var minV = double.infinity, maxV = -double.infinity;
    final us = List<double>.filled(xs.length, 0);
    final vs = List<double>.filled(xs.length, 0);
    for (var i = 0; i < xs.length; i++) {
      final u = xs[i] * ux + ys[i] * uy;
      final v = xs[i] * vx + ys[i] * vy;
      us[i] = u;
      vs[i] = v;
      if (u < minU) minU = u;
      if (u > maxU) maxU = u;
      if (v < minV) minV = v;
      if (v > maxV) maxV = v;
    }

    const bin = 2.0;
    final uHist = List<int>.filled(((maxU - minU) / bin).ceil() + 2, 0);
    final vHist = List<int>.filled(((maxV - minV) / bin).ceil() + 2, 0);
    for (var i = 0; i < xs.length; i++) {
      uHist[((us[i] - minU) / bin).round()]++;
      vHist[((vs[i] - minV) / bin).round()]++;
    }
    final uPeaks = _topPeaks(uHist, minU, bin, 8);
    final vPeaks = _topPeaks(vHist, minV, bin, 8);
    if (uPeaks.length < 2 || vPeaks.length < 2) continue;

    for (var swapped = 0; swapped < 2; swapped++) {
      final three = swapped == 0 ? uPeaks : vPeaks;
      final two = swapped == 0 ? vPeaks : uPeaks;
      if (three.length < 3 || two.length < 2) continue;
      for (var i = 0; i < three.length - 2; i++) {
        for (var j = i + 1; j < three.length - 1; j++) {
          for (var k = j + 1; k < three.length; k++) {
            final ps = [three[i].pos, three[j].pos, three[k].pos]..sort();
            final a = ps[0], b = ps[1], c = ps[2];
            final minPeak = [three[i].score, three[j].score, three[k].score]
                .reduce(math.min);
            final outsideThree =
                _outsideStrong(three, a, c, minPeak * 0.5);
            final w1 = b - a, w2 = c - b;
            if (w1 <= 0 || w2 <= 0) continue;
            if (math.min(w1, w2) / math.max(w1, w2) < 1 / 1.3) continue;
            if (math.min(w1, w2) < (c - a) * 0.2) continue;
            for (var m = 0; m < two.length - 1; m++) {
              for (var q = m + 1; q < two.length; q++) {
                final ds = [two[m].pos, two[q].pos]..sort();
                final d = ds[0], e = ds[1];
                if (e - d <= 0) continue;
                final minTwo = math.min(two[m].score, two[q].score);
                final outsideTwo = _outsideStrong(two, d, e, minTwo * 0.5);
                final pair = swapped == 0
                    ? _validateGrid(a, b, c, d, e, null, true, wall, w, h,
                        ux, uy, vx, vy,
                        minArea: minArea,
                        maxArea: maxArea,
                        maxAspect: maxAspect,
                        minCoverage: minCoverage)
                    : _validateGrid(d, e, e, a, b, c, false, wall, w, h,
                        ux, uy, vx, vy,
                        minArea: minArea,
                        maxArea: maxArea,
                        maxAspect: maxAspect,
                        minCoverage: minCoverage);
                if (pair == null) continue;
                if (outsideThree || outsideTwo) {
                  if (fallback == null || pair.score > fallback.score) {
                    fallback = _GridBest(pair.a, pair.b, pair.score);
                  }
                } else if (best == null || pair.score > best.score) {
                  best = _GridBest(pair.a, pair.b, pair.score);
                }
              }
            }
          }
        }
      }
    }
  }
  final chosen = best ?? fallback;
  if (chosen == null) return const [];
  return [chosen.a, chosen.b];
}

class _RectCand {
  final double u0, u1, v0, v1;
  final RegionQuad quad;
  final double area, aspect, cov, score;
  _RectCand(this.u0, this.u1, this.v0, this.v1, this.quad, this.area,
      this.aspect, this.cov, this.score);
}

class _RectBest {
  final _RectCand a, b;
  final double score;
  _RectBest(this.a, this.b, this.score);
}

/// Line-based fit for two independently placed pieces. Unlike the shared-seam
/// grid this accepts staggered neighbours and builds each quad from its own
/// four lines.
List<RegionQuad> fitEdgeLineQuads(
  Uint8List rgba,
  int w,
  int h, {
  double? absThreshold,
  double minAreaFrac = 0.008,
  double maxAreaFrac = 0.20,
  double maxAspect = 2.2,
  double minCoverage = 0.50,
}) {
  final g = colorSobel(rgba, w, h);
  final thr = absThreshold ?? otsuGradThreshold(g);
  if (thr <= 0) return const [];
  final wall = nonMaxSuppressAbs(g, thr);
  final xs = <double>[];
  final ys = <double>[];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (wall[y * w + x] != 0) {
        xs.add(x.toDouble());
        ys.add(y.toDouble());
      }
    }
  }
  if (xs.length < 20) return const [];
  final n = w * h;
  final minArea = n * minAreaFrac;
  final maxArea = n * maxAreaFrac;
  _RectBest? best;

  for (var deg = 0; deg < 180; deg += 3) {
    final rad = deg * math.pi / 180;
    final ux = math.cos(rad), uy = math.sin(rad);
    final vx = -uy, vy = ux;
    var minU = double.infinity, maxU = -double.infinity;
    var minV = double.infinity, maxV = -double.infinity;
    final us = List<double>.filled(xs.length, 0);
    final vs = List<double>.filled(xs.length, 0);
    for (var i = 0; i < xs.length; i++) {
      final u = xs[i] * ux + ys[i] * uy;
      final v = xs[i] * vx + ys[i] * vy;
      us[i] = u;
      vs[i] = v;
      if (u < minU) minU = u;
      if (u > maxU) maxU = u;
      if (v < minV) minV = v;
      if (v > maxV) maxV = v;
    }
    const bin = 2.0;
    final uHist = List<int>.filled(((maxU - minU) / bin).ceil() + 2, 0);
    final vHist = List<int>.filled(((maxV - minV) / bin).ceil() + 2, 0);
    for (var i = 0; i < xs.length; i++) {
      uHist[((us[i] - minU) / bin).round()]++;
      vHist[((vs[i] - minV) / bin).round()]++;
    }
    final uPeaks = _topPeaks(uHist, minU, bin, 10);
    final vPeaks = _topPeaks(vHist, minV, bin, 10);
    if (uPeaks.length < 2 || vPeaks.length < 2) continue;
    final rects = _rectCandidates(uPeaks, vPeaks, wall, w, h, ux, uy, vx, vy,
        minArea, maxArea, maxAspect, minCoverage);
    if (rects.length < 2) continue;
    rects.sort((a, b) => b.score.compareTo(a.score));
    final limit = math.min(rects.length, 36);
    for (var i = 0; i < limit; i++) {
      for (var j = i + 1; j < limit; j++) {
        final pair = _pairRectCandidates(rects[i], rects[j]);
        if (pair == null) continue;
        if (best == null || pair.score > best.score) best = pair;
      }
    }
  }
  if (best == null) return const [];
  return [best.a.quad, best.b.quad];
}

List<_RectCand> _rectCandidates(
    List<_Peak> us,
    List<_Peak> vs,
    Uint8List wall,
    int w,
    int h,
    double ux,
    double uy,
    double vx,
    double vy,
    double minArea,
    double maxArea,
    double maxAspect,
    double minCoverage) {
  final out = <_RectCand>[];
  for (var a = 0; a < us.length - 1; a++) {
    for (var b = a + 1; b < us.length; b++) {
      final u0 = math.min(us[a].pos, us[b].pos);
      final u1 = math.max(us[a].pos, us[b].pos);
      if (u1 - u0 <= 0) continue;
      for (var c = 0; c < vs.length - 1; c++) {
        for (var d = c + 1; d < vs.length; d++) {
          final v0 = math.min(vs[c].pos, vs[d].pos);
          final v1 = math.max(vs[c].pos, vs[d].pos);
          if (v1 - v0 <= 0) continue;
          final area = (u1 - u0) * (v1 - v0);
          if (area < minArea || area > maxArea) continue;
          final aspect = math.max(u1 - u0, v1 - v0) /
              math.min(u1 - u0, v1 - v0);
          if (aspect > maxAspect) continue;
          final covs = <double>[
            _lineCov(u0, v0, v1, true, wall, w, h, ux, uy, vx, vy),
            _lineCov(u1, v0, v1, true, wall, w, h, ux, uy, vx, vy),
            _lineCov(v0, u0, u1, false, wall, w, h, ux, uy, vx, vy),
            _lineCov(v1, u0, u1, false, wall, w, h, ux, uy, vx, vy),
          ];
          final minCov = covs.reduce(math.min);
          if (minCov < minCoverage) continue;
          final cov = covs.reduce((x, y) => x + y) / 4;
          final sizeBonus = math.min(1.0, area / (minArea * 5));
          final score = cov + sizeBonus * 0.25 +
              (1 / (1 + (aspect - 1).abs())) * 0.10;
          final q = _quad(u0, u1, v0, v1, ux, uy, vx, vy);
          out.add(_RectCand(u0, u1, v0, v1,
              _region(q, w, h, area, aspect), area, aspect, cov, score));
        }
      }
    }
  }
  out.sort((a, b) => b.score.compareTo(a.score));
  final kept = <_RectCand>[];
  for (final r in out) {
    var dup = false;
    for (final k in kept) {
      final iou = _quadIoU(r.quad.quad, k.quad.quad);
      if (iou > 0.55) {
        dup = true;
        break;
      }
    }
    if (!dup) kept.add(r);
    if (kept.length >= 80) break;
  }
  return kept;
}

_RectBest? _pairRectCandidates(_RectCand a, _RectCand b) {
  final amin = math.min(a.area, b.area);
  final amax = math.max(a.area, b.area);
  if (amin / amax < 1 / 1.3) return null;
  if ((a.aspect - b.aspect).abs() > 0.4) return null;
  final iou = _quadIoU(a.quad.quad, b.quad.quad);
  if (iou > 0.25) return null;
  final ca = a.quad.quad;
  final cb = b.quad.quad;
  var ax = 0.0, ay = 0.0, bx = 0.0, by = 0.0;
  for (final p in ca) { ax += p.$1; ay += p.$2; }
  for (final p in cb) { bx += p.$1; by += p.$2; }
  ax /= 4; ay /= 4; bx /= 4; by /= 4;
  final centerDist = math.sqrt((ax - bx) * (ax - bx) + (ay - by) * (ay - by));
  final side = math.sqrt(amax);
  if (centerDist < side * 0.45) return null;
  if (centerDist > side * 2.6) return null;
  final gap = _quadGap(a.quad.quad, b.quad.quad);
  if (gap > side * 0.45) return null;
  final sim = 1 - (amin / amax);
  final close = 1 - (centerDist / (side * 2.6));
  final gapScore = 1 - (gap / (side * 0.45));
  final score = (a.score + b.score) * 0.5 + sim * 0.5 +
      close * 0.25 + gapScore * 0.25;
  return _RectBest(a, b, score);
}

double _quadIoU(List<(double, double)> a, List<(double, double)> b) {
  final ba = _bboxOf(a);
  final bb = _bboxOf(b);
  final ix = math.max(0.0, math.min(ba[2], bb[2]) - math.max(ba[0], bb[0]));
  final iy = math.max(0.0, math.min(ba[3], bb[3]) - math.max(ba[1], bb[1]));
  final inter = ix * iy;
  final ua = (ba[2] - ba[0]) * (ba[3] - ba[1]) +
      (bb[2] - bb[0]) * (bb[3] - bb[1]) - inter;
  return ua <= 0 ? 0 : inter / ua;
}

double _quadGap(List<(double, double)> a, List<(double, double)> b) {
  final ba = _bboxOf(a);
  final bb = _bboxOf(b);
  final dx = math.max(0.0, math.max(ba[0] - bb[2], bb[0] - ba[2]));
  final dy = math.max(0.0, math.max(ba[1] - bb[3], bb[1] - ba[3]));
  return math.sqrt(dx * dx + dy * dy);
}

List<double> _bboxOf(List<(double, double)> q) {
  var x0 = double.infinity, y0 = double.infinity;
  var x1 = double.negativeInfinity, y1 = double.negativeInfinity;
  for (final p in q) {
    if (p.$1 < x0) x0 = p.$1;
    if (p.$1 > x1) x1 = p.$1;
    if (p.$2 < y0) y0 = p.$2;
    if (p.$2 > y1) y1 = p.$2;
  }
  return [x0, y0, x1, y1];
}
class _Peak {
  final double pos;
  final double score;
  _Peak(this.pos, this.score);
}

List<_Peak> _topPeaks(List<int> hist, double offset, double bin, int count) {
  final smooth = List<double>.filled(hist.length, 0);
  for (var i = 0; i < hist.length; i++) {
    final a = i > 0 ? hist[i - 1] : 0;
    final b = i + 1 < hist.length ? hist[i + 1] : 0;
    smooth[i] = (a + 2.0 * hist[i] + b) / 4;
  }
  final peaks = <_Peak>[];
  for (var i = 1; i < hist.length - 1; i++) {
    if (smooth[i] <= 0) continue;
    if (smooth[i] < smooth[i - 1] || smooth[i] < smooth[i + 1]) continue;
    peaks.add(_Peak(offset + i * bin, smooth[i]));
  }
  peaks.sort((a, b) => b.score.compareTo(a.score));
  final kept = <_Peak>[];
  for (final p in peaks) {
    var close = false;
    for (final k in kept) {
      if ((p.pos - k.pos).abs() < 3) {
        close = true;
        break;
      }
    }
    if (!close) kept.add(p);
    if (kept.length >= count) break;
  }
  return kept;
}

bool _outsideStrong(List<_Peak> peaks, double lo, double hi, double minScore) {
  for (final p in peaks) {
    if (p.pos < lo - 1 || p.pos > hi + 1) {
      if (p.score >= minScore) return true;
    }
  }
  return false;
}

class _FitPair {
  final RegionQuad a, b;
  final double score;
  _FitPair(this.a, this.b, this.score);
}

_FitPair? _validateGrid(
  double u0,
  double u1,
  double u2,
  double v0,
  double v1,
  double? v2,
  bool splitU,
  Uint8List wall,
  int w,
  int h,
  double ux,
  double uy,
  double vx,
  double vy, {
  required double minArea,
  required double maxArea,
  required double maxAspect,
  required double minCoverage,
}) {
  final preW1 = u1 - u0;
  final preW2 = splitU ? u2 - u1 : u1 - u0;
  final preH1 = v1 - v0;
  final preH2 = splitU ? v1 - v0 : (v2 ?? v1) - v1;
  if (preW1 <= 0 || preW2 <= 0 || preH1 <= 0 || preH2 <= 0) return null;
  final preA1 = preW1 * preH1, preA2 = preW2 * preH2;
  if (preA1 < minArea || preA1 > maxArea) return null;
  if (preA2 < minArea || preA2 > maxArea) return null;
  final preAsp1 = math.max(preW1, preH1) / math.min(preW1, preH1);
  final preAsp2 = math.max(preW2, preH2) / math.min(preW2, preH2);
  if (preAsp1 > maxAspect || preAsp2 > maxAspect) return null;
  if (math.min(preA1, preA2) / math.max(preA1, preA2) < 1 / 1.3) return null;
  if ((preAsp1 - preAsp2).abs() > 0.4) return null;

  final vEnd0 = splitU ? v1 : (v2 ?? v1);
  u0 = _snapOuter(u0, v0, vEnd0, true, -1, wall, w, h, ux, uy, vx, vy,
      minCoverage);
  if (splitU) {
    u2 = _snapOuter(u2, v0, v1, true, 1, wall, w, h, ux, uy, vx, vy,
        minCoverage);
    v0 = _snapOuter(v0, u0, u2, false, -1, wall, w, h, ux, uy, vx, vy,
        minCoverage);
    v1 = _snapOuter(v1, u0, u2, false, 1, wall, w, h, ux, uy, vx, vy,
        minCoverage);
  } else {
    u1 = _snapOuter(u1, v0, vEnd0, true, 1, wall, w, h, ux, uy, vx, vy,
        minCoverage);
    v0 = _snapOuter(v0, u0, u1, false, -1, wall, w, h, ux, uy, vx, vy,
        minCoverage);
    v2 = _snapOuter(v2!, u0, u1, false, 1, wall, w, h, ux, uy, vx, vy,
        minCoverage);
  }

  final w1 = u1 - u0;
  final w2 = splitU ? u2 - u1 : u1 - u0;
  final h1 = v1 - v0;
  final h2 = splitU ? v1 - v0 : (v2 ?? v1) - v1;
  if (w1 <= 0 || w2 <= 0 || h1 <= 0 || h2 <= 0) return null;
  final area1 = w1 * h1, area2 = w2 * h2;
  if (area1 < minArea || area1 > maxArea) return null;
  if (area2 < minArea || area2 > maxArea) return null;
  final asp1 = math.max(w1, h1) / math.min(w1, h1);
  final asp2 = math.max(w2, h2) / math.min(w2, h2);
  if (asp1 > maxAspect || asp2 > maxAspect) return null;
  if (math.min(area1, area2) / math.max(area1, area2) < 1 / 1.3) return null;
  if ((asp1 - asp2).abs() > 0.4) return null;

  final vEnd = splitU ? v1 : v2!;
  final uEnd = splitU ? u2 : u1;
  final cov = <double>[
    _lineCov(u0, v0, vEnd, true, wall, w, h, ux, uy, vx, vy),
    _lineCov(u1, v0, vEnd, true, wall, w, h, ux, uy, vx, vy),
    if (splitU)
      _lineCov(u2, v0, v1, true, wall, w, h, ux, uy, vx, vy)
    else
      _lineCov(v2!, u0, u1, false, wall, w, h, ux, uy, vx, vy),
    _lineCov(v0, u0, uEnd, false, wall, w, h, ux, uy, vx, vy),
    _lineCov(v1, u0, uEnd, false, wall, w, h, ux, uy, vx, vy),
  ];
  for (final c in cov) {
    if (c < minCoverage) return null;
  }

  final q1 = _quad(u0, u1, v0, v1, ux, uy, vx, vy);
  final q2 = splitU
      ? _quad(u1, u2, v0, v1, ux, uy, vx, vy)
      : _quad(u0, u1, v1, v2!, ux, uy, vx, vy);
  final r1 = _region(q1, w, h, area1, asp1);
  final r2 = _region(q2, w, h, area2, asp2);
  final ratio = math.min(area1, area2) / math.max(area1, area2);
  final areaScore =
      math.min(1.0, (area1 + area2) / (minArea * 8));
  final score = ratio +
      1 / (1 + (asp1 - asp2).abs()) +
      cov.reduce((x, y) => x + y) / cov.length * 0.2 +
      areaScore * 0.3;
  return _FitPair(r1, r2, score);
}

double _snapOuter(double fixed, double from, double to, bool uLine, int sign,
    Uint8List wall, int w, int h, double ux, double uy, double vx, double vy,
    double minCoverage) {
  var best = fixed;
  for (var d = 1; d <= 20; d++) {
    final p = fixed + sign * d;
    if (_lineCov(p, from, to, uLine, wall, w, h, ux, uy, vx, vy) >=
        minCoverage) {
      best = p;
    }
  }
  return best;
}

double _lineCov(double fixed, double from, double to, bool uLine,
    Uint8List wall, int w, int h, double ux, double uy, double vx, double vy) {
  final span = (to - from).abs();
  final steps = math.max(1, span.round());
  var hit = 0;
  for (var i = 0; i <= steps; i++) {
    final t = from + (to - from) * i / steps;
    final u = uLine ? fixed : t;
    final v = uLine ? t : fixed;
    final x = (u * ux + v * vx).round();
    final y = (u * uy + v * vy).round();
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
    if (ok) hit++;
  }
  return hit / (steps + 1);
}

List<(double, double)> _quad(double u0, double u1, double v0, double v1,
        double ux, double uy, double vx, double vy) =>
    [
      (u0 * ux + v0 * vx, u0 * uy + v0 * vy),
      (u1 * ux + v0 * vx, u1 * uy + v0 * vy),
      (u1 * ux + v1 * vx, u1 * uy + v1 * vy),
      (u0 * ux + v1 * vx, u0 * uy + v1 * vy),
    ];

RegionQuad _region(
    List<(double, double)> q, int w, int h, double area, double aspect) {
  var minX = w, minY = h, maxX = -1, maxY = -1;
  for (final p in q) {
    final x = p.$1.round(), y = p.$2.round();
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }
  return RegionQuad(q, area.round(), aspect, minX, minY, maxX, maxY);
}

class _GridBest {
  final RegionQuad a, b;
  final double score;
  _GridBest(this.a, this.b, this.score);
}





