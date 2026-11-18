import 'dart:math' as math;
import 'dart:typed_data';

import 'edge_quad.dart';
import 'region_quad.dart';
import 'side_color_segmenter.dart';





/// Straight-line (Hough) rectangle fit. Each piece is assembled from four
/// independently detected lines; corners come from intersections, so missing
/// corner pixels do not break the fit and the two pieces may be staggered.
List<RegionQuad> fitEdgeHoughQuads(
  Uint8List rgba,
  int w,
  int h, {
  double? absThreshold,
  double minAreaFrac = 0.025,
  double maxAreaFrac = 0.20,
  double maxAspect = 2.2,
  double minCoverage = 0.25,
}) {
  final g = colorSobel(rgba, w, h);
  final thr = absThreshold ?? otsuGradThreshold(g);
  if (thr <= 0) return const [];
  final wall = nonMaxSuppressAbs(g, thr);
  final pts = <(int, int)>[];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (wall[y * w + x] != 0) pts.add((x, y));
    }
  }
  if (pts.length < 30) return const [];

  const tSteps = 90; // 2-degree normal bins
  final diag = math.sqrt(w * w + h * h);
  final rMax = (diag / 2).ceil() + 2;
  final rhoBins = rMax * 2 + 1;
  final acc = List<int>.filled(tSteps * rhoBins, 0);
  final cosT = List<double>.generate(tSteps, (i) => math.cos(i * math.pi / 90));
  final sinT = List<double>.generate(tSteps, (i) => math.sin(i * math.pi / 90));
  for (final p in pts) {
    final idx = p.$2 * w + p.$1;
    final ang = math.atan2(g.gy[idx], g.gx[idx]);
    var a = ang % math.pi;
    if (a < 0) a += math.pi;
    final t = (a * 90 / math.pi).round() % tSteps;
    final r = (p.$1 * cosT[t] + p.$2 * sinT[t] + rMax).round();
    if (r < 0 || r >= rhoBins) continue;
    acc[t * rhoBins + r]++;
  }

  final raw = <_HLine>[];
  for (var t = 0; t < tSteps; t++) {
    for (var r = 1; r < rhoBins - 1; r++) {
      final v = acc[t * rhoBins + r];
      if (v < 6) continue;
      var isMax = true;
      for (var dt = -2; dt <= 2 && isMax; dt++) {
        final tt = (t + dt + tSteps) % tSteps;
        for (var dr = -2; dr <= 2; dr++) {
          final rr = r + dr;
          if (rr < 0 || rr >= rhoBins) continue;
          if (dt == 0 && dr == 0) continue;
          if (acc[tt * rhoBins + rr] > v) {
            isMax = false;
            break;
          }
        }
      }
      if (!isMax) continue;
      raw.add(_HLine(t * 180.0 / tSteps, r - rMax.toDouble(), v));
    }
  }
  raw.sort((a, b) => b.support.compareTo(a.support));
  final lines = <_HLine>[];
  for (final l in raw) {
    var dup = false;
    for (final k in lines) {
      var da = (l.theta - k.theta).abs();
      da = math.min(da, 180 - da);
      if (da <= 2 && (l.rho - k.rho).abs() <= 3) {
        dup = true;
        break;
      }
    }
    if (dup) continue;
    final seg = _lineSegment(l, pts, w, h);
    if (seg == null) continue;
    if (seg.length < math.min(w, h) * 0.07) continue;
    lines.add(l..seg = seg);
    if (lines.length >= 70) break;
  }
  if (lines.length < 4) return const [];

  final n = w * h;
  final minArea = n * minAreaFrac;
  final maxArea = n * maxAreaFrac;
  final cands = _rectanglesFromLines(lines, wall, w, h, minArea, maxArea,
      maxAspect, minCoverage);
  if (cands.length < 2) return const [];
  cands.sort((a, b) => b.score.compareTo(a.score));
  final top = cands.take(50).toList();
  _HPair? best;
  for (var i = 0; i < top.length; i++) {
    for (var j = i + 1; j < top.length; j++) {
      final pair = _pair(top[i], top[j]);
      if (pair == null) continue;
      if (best == null || pair.score > best.score) best = pair;
    }
  }
  if (best == null) return const [];
  return [best.a.quad, best.b.quad];
}

/// Contour-chain fit: trace the NMS wall into polylines, simplify each chain
/// into straight segments, then assemble each piece from four independent
/// segments. Junctions/corners only split chains; they are never required to
/// be continuous, so rounded or broken corners do not matter.
List<RegionQuad> fitEdgeContourQuads(
  Uint8List rgba,
  int w,
  int h, {
  double? absThreshold,
  double minAreaFrac = 0.025,
  double maxAreaFrac = 0.20,
  double maxAspect = 2.2,
  double minCoverage = 0.25,
  double minSegmentFrac = 0.10,
}) {
  final g = colorSobel(rgba, w, h);
  final thr = absThreshold ?? otsuGradThreshold(g);
  if (thr <= 0) return const [];
  final wall = nonMaxSuppressAbs(g, thr);
  final chains = _traceChains(wall, w, h);
  final segs = <_HSeg>[];
  for (final chain in chains) {
    if (chain.length < 3) continue;
    final simp = _rdp(chain, 2.5);
    for (var i = 0; i + 1 < simp.length; i++) {
      final a = simp[i], b = simp[i + 1];
      final len = _dist(a, b);
      if (len < math.min(w, h) * minSegmentFrac) continue;
      segs.add(_HSeg(a.$1, a.$2, b.$1, b.$2, len));
    }
  }
  if (segs.length < 4) return const [];

  final lines = <_HLine>[];
  for (final s in segs) {
    final dx = s.x1 - s.x0, dy = s.y1 - s.y0;
    var theta = math.atan2(-dx, -dy); // normal of the segment
    var deg = theta * 180 / math.pi;
    deg %= 180;
    if (deg < 0) deg += 180;
    final rad = deg * math.pi / 180;
    final rho = s.x0 * math.cos(rad) + s.y0 * math.sin(rad);
    final l = _HLine(deg, rho, s.length.round());
    l.seg = s;
    var dup = false;
    for (final k in lines) {
      var da = (l.theta - k.theta).abs();
      da = math.min(da, 180 - da);
      if (da <= 2 && (l.rho - k.rho).abs() <= 3) {
        if (l.support > k.support) k.seg = s;
        dup = true;
        break;
      }
    }
    if (!dup) lines.add(l);
  }
  if (lines.length < 4) return const [];
  lines.sort((a, b) => b.support.compareTo(a.support));
  final keptLines = lines.take(80).toList();

  final n = w * h;
  final minArea = n * minAreaFrac;
  final maxArea = n * maxAreaFrac;
  final cands = _rectanglesFromLines(keptLines, wall, w, h, minArea, maxArea,
      maxAspect, minCoverage);
  if (cands.length < 2) return const [];
  cands.sort((a, b) => b.score.compareTo(a.score));
  final top = cands.take(50).toList();
  _HPair? best;
  for (var i = 0; i < top.length; i++) {
    for (var j = i + 1; j < top.length; j++) {
      final pair = _pair(top[i], top[j]);
      if (pair == null) continue;
      if (best == null || pair.score > best.score) best = pair;
    }
  }
  if (best == null) return const [];
  return [best.a.quad, best.b.quad];
}

List<List<(double, double)>> _traceChains(
    Uint8List wall, int w, int h) {
  final n = w * h;
  final visited = Uint8List(n);
  final degree = Uint8List(n);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (wall[y * w + x] == 0) continue;
      var d = 0;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          if (wall[yy * w + xx] != 0) d++;
        }
      }
      degree[y * w + x] = d > 255 ? 255 : d;
    }
  }
  final chains = <List<(double, double)>>[];
  void trace(int sx, int sy, int px, int py) {
    var x = sx, y = sy;
    var lx = px, ly = py;
    final chain = <(double, double)>[];
    while (true) {
      final idx = y * w + x;
      if (visited[idx] != 0) break;
      visited[idx] = 1;
      chain.add((x.toDouble(), y.toDouble()));
      var bestX = -1, bestY = -1;
      var bestDot = -2.0;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          final ni = yy * w + xx;
          if (wall[ni] == 0 || visited[ni] != 0) continue;
          final vx = xx - x, vy = yy - y;
          final wx = x - lx, wy = y - ly;
          final vn = math.sqrt(vx * vx + vy * vy);
          final wn = math.sqrt(wx * wx + wy * wy);
          final dot = wn == 0 ? 0.0 : (vx * wx + vy * wy) / (vn * wn);
          if (dot > bestDot) {
            bestDot = dot;
            bestX = xx;
            bestY = yy;
          }
        }
      }
      if (bestX < 0) break;
      lx = x;
      ly = y;
      x = bestX;
      y = bestY;
    }
    if (chain.length >= 3) chains.add(chain);
  }

  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final idx = y * w + x;
      if (wall[idx] == 0 || visited[idx] != 0) continue;
      final d = degree[idx];
      if (d == 1 || d >= 3) trace(x, y, x, y);
    }
  }
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final idx = y * w + x;
      if (wall[idx] == 0 || visited[idx] != 0) continue;
      trace(x, y, x, y);
    }
  }
  return chains;
}

List<(double, double)> _rdp(List<(double, double)> pts, double eps) {
  if (pts.length <= 2) return pts;
  final a = pts.first, b = pts.last;
  var maxD = 0.0, idx = 0;
  final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
  final len = math.sqrt(dx * dx + dy * dy);
  for (var i = 1; i + 1 < pts.length; i++) {
    final p = pts[i];
    double d;
    if (len < 1e-9) {
      d = _dist(p, a);
    } else {
      d = ((p.$1 - a.$1) * dy - (p.$2 - a.$2) * dx).abs() / len;
    }
    if (d > maxD) {
      maxD = d;
      idx = i;
    }
  }
  if (maxD <= eps) return [a, b];
  final left = _rdp(pts.sublist(0, idx + 1), eps);
  final right = _rdp(pts.sublist(idx), eps);
  return [...left.sublist(0, left.length - 1), ...right];
}
/// RANSAC line -> orthogonal pair -> quadrilateral. The magenta wall is a
/// sparse set of 1-px edge points, so there is no need to scan an angle: fit
/// the dominant straight lines directly, remove their inliers, and assemble
/// each piece from four independently fitted sides.
List<RegionQuad> fitEdgeRansacQuads(
  Uint8List rgba,
  int w,
  int h, {
  double? absThreshold,
  double minAreaFrac = 0.025,
  double maxAreaFrac = 0.20,
  double maxAspect = 2.2,
  double minCoverage = 0.30,
  int maxLines = 16,
  bool debug = false,
}) {
  if (absThreshold != null) {
    return _fitEdgeRansacQuadsAt(
      rgba,
      w,
      h,
      absThreshold,
      minAreaFrac: minAreaFrac,
      maxAreaFrac: maxAreaFrac,
      maxAspect: maxAspect,
      minCoverage: minCoverage,
      maxLines: maxLines,
      debug: debug,
    );
  }
  final g = colorSobel(rgba, w, h);
  final base = otsuGradThreshold(g);
  if (base <= 0) return const [];
  for (final coeff in const [0.45, 1.0]) {
    final q = _fitEdgeRansacQuadsAt(
      rgba,
      w,
      h,
      base * coeff,
      minAreaFrac: minAreaFrac,
      maxAreaFrac: maxAreaFrac,
      maxAspect: maxAspect,
      minCoverage: minCoverage,
      maxLines: maxLines,
      debug: debug,
    );
    if (q.length == 2) return q;
  }
  return const [];
}

List<RegionQuad> _fitEdgeRansacQuadsAt(
  Uint8List rgba,
  int w,
  int h,
  double thr, {
  double minAreaFrac = 0.025,
  double maxAreaFrac = 0.20,
  double maxAspect = 2.2,
  double minCoverage = 0.30,
  int maxLines = 16,
  bool debug = false,
}) {
  final g = colorSobel(rgba, w, h);
  if (thr <= 0) return const [];
  final wall = nonMaxSuppressAbs(g, thr);
  final pts = <(double, double)>[];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (wall[y * w + x] != 0) pts.add((x.toDouble(), y.toDouble()));
    }
  }
  if (pts.length < 40) return const [];
  final minLen = math.min(w, h) * 0.035;
  final comps = _wallComponents(wall, w, h);
  if (debug) {
    final sizes = comps.map((e) => e.length).where((e) => e >= 10).toList()
      ..sort((a, b) => b.compareTo(a));
    // ignore: avoid_print
    print('COMP n=${comps.length} sizes=${sizes.take(12).toList()}');
  }
  final lines = <_HLine>[];
  var seed = 7;
  var compIdx = 0;
  for (final comp in comps) {
    if (comp.length < 10) continue;
    final ci = compIdx++;
    final cp = <(double, double)>[];
    for (final idx in comp) {
      cp.add(((idx % w).toDouble(), (idx ~/ w).toDouble()));
    }
    final active = List<bool>.filled(cp.length, true);
    final rnd = math.Random(seed++);
    var found = 0;
    while (found < 10) {
      final avail = <int>[];
      for (var i = 0; i < cp.length; i++) {
        if (active[i]) avail.add(i);
      }
      if (avail.length < 10) break;
      List<int>? best;
      var bestN = 0;
      for (var it = 0; it < 200; it++) {
        final ia = avail[rnd.nextInt(avail.length)];
        final ib = avail[rnd.nextInt(avail.length)];
        final a = cp[ia], b = cp[ib];
        if (_dist(a, b) < minLen * 0.5) continue;
        final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
        final len = math.sqrt(dx * dx + dy * dy);
        if (len < 1) continue;
        final inl = <int>[];
        for (final i in avail) {
          final p = cp[i];
          final d = ((p.$1 - a.$1) * dy - (p.$2 - a.$2) * dx).abs() / len;
          if (d <= 1.8) inl.add(i);
        }
        if (inl.length > bestN) {
          bestN = inl.length;
          best = inl;
        }
      }
      if (best == null || bestN < 8) break;
      final line = _fitPcaLine(cp, best);
      if (line == null || line.seg!.length < minLen) {
        for (final i in best) {
          active[i] = false;
        }
        continue;
      }
      lines.add(line);
      found++;
      final rad = line.theta * math.pi / 180;
      for (var i = 0; i < cp.length; i++) {
        if (!active[i]) continue;
        final p = cp[i];
        final d =
            (p.$1 * math.cos(rad) + p.$2 * math.sin(rad) - line.rho).abs();
        if (d <= 2.2) active[i] = false;
      }
    }
    if (debug) {
      var bx0 = 1 << 30, bx1 = -1, by0 = 1 << 30, by1 = -1;
      for (final idx in comp) {
        final x = idx % w, y = idx ~/ w;
        if (x < bx0) bx0 = x;
        if (x > bx1) bx1 = x;
        if (y < by0) by0 = y;
        if (y > by1) by1 = y;
      }
      // ignore: avoid_print
      print('C$ci size=${comp.length} bbox=($bx0,$by0)-($bx1,$by1) '
          'lines=$found');
    }
  }
  if (lines.length < 4) return const [];
  if (debug) {
    // ignore: avoid_print
    print('RAW lines=${lines.length}');
  }
  // High-glare borders break into several short collinear pieces. Join them
  // before judging density, so a partially occluded side can still be used.
  final merged =
      _mergeCollinear(lines, math.min(w, h) * 0.12);
  // Drop long, sparse fits: a real border segment is densely covered by wall
  // pixels, while a hand/background chord crossing a piece is not.
  merged.removeWhere((l) {
    final s = l.seg;
    return s == null || s.length < 2 || l.support / s.length < 0.30;
  });
  // Side-color segment filter: keep only segments with different sides
  merged.removeWhere((l) {
    final s = l.seg;
    if (s == null) return true;
    return !_segmentSideColorsDifferent(rgba, w, h, s.x0, s.y0, s.x1, s.y1);
  });
  if (merged.length < 4) return const [];
  merged.sort((a, b) => b.support.compareTo(a.support));
  final capped = merged.take(maxLines < 32 ? 32 : maxLines).toList();
  if (debug) {
    for (var li = 0; li < capped.length; li++) {
      final s = capped[li].seg;
      // ignore: avoid_print
      print('L$li th=${capped[li].theta.toStringAsFixed(1)} '
          'rho=${capped[li].rho.toStringAsFixed(1)} '
          'sup=${capped[li].support} '
          'seg=${s == null ? "-" : "(${s.x0.toStringAsFixed(0)},${s.y0.toStringAsFixed(0)})-"
              "(${s.x1.toStringAsFixed(0)},${s.y1.toStringAsFixed(0)}) len=${s.length.toStringAsFixed(0)}"}');
    }
  }

  final n = w * h;
  final minArea = n * minAreaFrac, maxArea = n * maxAreaFrac;
  final cands = <_HQuad>[];
  final candLines = <RegionQuad, List<int>>{};
  final candScores = <RegionQuad, List<double>>{};
  final candWall = <RegionQuad, List<double>>{};
  final candSide = <RegionQuad, List<double>>{};
  for (var i = 0; i < capped.length; i++) {
    for (var j = i + 1; j < capped.length; j++) {
      if (!_parallel(capped[i], capped[j])) continue;
      for (var k = 0; k < capped.length; k++) {
        if (!_perp(capped[i], capped[k])) continue;
        for (var l = k + 1; l < capped.length; l++) {
          if (!_parallel(capped[k], capped[l])) continue;
          if (!_perp(capped[i], capped[l]) || !_perp(capped[j], capped[l])) {
            continue;
          }
          final p00 = _intersect(capped[i], capped[k]);
          final p10 = _intersect(capped[j], capped[k]);
          final p11 = _intersect(capped[j], capped[l]);
          final p01 = _intersect(capped[i], capped[l]);
          if (p00.$1.isNaN || p10.$1.isNaN || p11.$1.isNaN || p01.$1.isNaN) {
            continue;
          }
          final q = [p00, p10, p11, p01];
          final area = _polyArea(q);
          if (area < minArea || area > maxArea) continue;
          final s01 = _dist(p00, p10), s12 = _dist(p10, p11);
          final s23 = _dist(p11, p01), s30 = _dist(p01, p00);
          final minSide = [s01, s12, s23, s30].reduce(math.min);
          final maxSide = [s01, s12, s23, s30].reduce(math.max);
          if (minSide < math.min(w, h) * 0.08) continue;
          final aspect = maxSide / minSide;
          if (aspect > maxAspect) continue;
          if (area / (minSide * maxSide) < 0.75) continue;
          final sideCovs = [
            _lineSegCov(p00, p10, capped[k]),
            _lineSegCov(p10, p11, capped[j]),
            _lineSegCov(p11, p01, capped[l]),
            _lineSegCov(p01, p00, capped[i]),
          ];
          final minSideCov = sideCovs.reduce(math.min);
          if (minSideCov < 0.40) continue;
          final faceBorders = [
            _sideFaceBorderCov(p00, p10, rgba, w, h),
            _sideFaceBorderCov(p10, p11, rgba, w, h),
            _sideFaceBorderCov(p11, p01, rgba, w, h),
            _sideFaceBorderCov(p01, p00, rgba, w, h),
          ];
          if (faceBorders.reduce(math.min) < 0.55) continue;
          final qc = _center(q);
          final insets = [
            _sideInsetCov(p00, p10, qc, rgba, w, h),
            _sideInsetCov(p10, p11, qc, rgba, w, h),
            _sideInsetCov(p11, p01, qc, rgba, w, h),
            _sideInsetCov(p01, p00, qc, rgba, w, h),
          ];
          if (insets.reduce(math.min) < 0.55) continue;
          final span = sideCovs.reduce((x, y) => x + y) / 4;
          final wallCovs = [
            _segCov(p00, p10, wall, w, h),
            _segCov(p10, p11, wall, w, h),
            _segCov(p11, p01, wall, w, h),
            _segCov(p01, p00, wall, w, h),
          ];
          final minWall = wallCovs.reduce(math.min);
          if (minWall < minCoverage) continue;
          final wallCov = wallCovs.reduce((x, y) => x + y) / 4;
          final areaScore = math.min(1.0, area / (n * 0.05));
          final score = span * 0.35 + wallCov * 0.3 +
              (1 / (1 + (aspect - 1).abs())) * 0.15 + areaScore * 0.2;
          final minX = q.map((e) => e.$1).reduce(math.min).round();
          final maxX = q.map((e) => e.$1).reduce(math.max).round();
          final minY = q.map((e) => e.$2).reduce(math.min).round();
          final maxY = q.map((e) => e.$2).reduce(math.max).round();
          final rq =
              RegionQuad(q, area.round(), aspect, minX, minY, maxX, maxY);
          cands.add(_HQuad(rq, area, aspect, wallCov, score, minSide));
          if (debug) {
            candLines[rq] = [i, j, k, l];
            candScores[rq] = [aspect, wallCov, span];
            candWall[rq] = wallCovs;
            candSide[rq] = sideCovs;
          }
        }
      }
    }
  }
  if (cands.isEmpty) return const [];
  cands.sort((a, b) => b.score.compareTo(a.score));
  if (debug) {
    for (final c in cands.take(30)) {
      final ids = candLines[c.quad];
      final q = c.quad.quad
          .map((e) => '(${e.$1.toStringAsFixed(0)},${e.$2.toStringAsFixed(0)})')
          .join(' ');
      // ignore: avoid_print
      print('CAND ids=$ids score=${c.score.toStringAsFixed(2)} '
          'area=${c.area.toStringAsFixed(0)} '
          'aspect=${c.aspect.toStringAsFixed(2)} '
          'wall=${candWall[c.quad]?.map((e) => e.toStringAsFixed(2)).toList()} '
          'side=${candSide[c.quad]?.map((e) => e.toStringAsFixed(2)).toList()} '
          'q=$q');
    }
  }
  final kept = <_HQuad>[];
  for (final q in cands) {
    var dup = false;
    for (final k in kept) {
      final iou = _quadAabbIoU(q.quad, k.quad);
      final ar = math.min(q.area, k.area) / math.max(q.area, k.area);
      if (iou > 0.80 || (iou > 0.55 && ar > 0.80)) {
        dup = true;
        break;
      }
    }
    if (!dup) kept.add(q);
    if (kept.length >= 50) break;
  }
  final faces = _faceQuads(rgba, w, h, capped, wall, minArea, maxArea,
      debug: debug);
  var best = _bestPair(kept);
  if (best == null) {
    // Face colour only localises a missing piece; its sides are still snapped
    // to wall lines.
    for (final q in faces) {
      var dup = false;
      for (final k in kept) {
        if (_quadAabbIoU(q.quad, k.quad) > 0.70) {
          dup = true;
          break;
        }
      }
      if (!dup) kept.add(q);
    }
    best = _bestPair(kept);
  }
  if (best == null) return const [];
  var qa = best.a.quad;
  var qb = best.b.quad;
  final ca = _faceCoverage(qa, rgba, w, h);
  final cb = _faceCoverage(qb, rgba, w, h);
  if (ca < 0.68 || cb < 0.68) {
    _HQuad? fa, fb;
    for (final f in faces) {
      final iouA = _quadAabbIoU(f.quad, qa);
      final iouB = _quadAabbIoU(f.quad, qb);
      if (iouA > 0.25 && iouA > (_quadAabbIoU(fa?.quad ?? qa, qa))) {
        fa = f;
      }
      if (iouB > 0.25 && iouB > (_quadAabbIoU(fb?.quad ?? qb, qb))) {
        fb = f;
      }
    }
    if (ca < 0.68 && fa != null && _faceCoverage(fa.quad, rgba, w, h) > ca) {
      qa = fa.quad;
    }
    if (cb < 0.68 && fb != null && _faceCoverage(fb.quad, rgba, w, h) > cb) {
      qb = fb.quad;
    }
  }
  if (debug) {
    // ignore: avoid_print
    print('PICK A ids=${candLines[best.a.quad]} '
        'q=${best.a.quad.quad.map((e) => "(${e.$1.toStringAsFixed(0)},${e.$2.toStringAsFixed(0)})").join(" ")}');
    // ignore: avoid_print
    print('PICK B ids=${candLines[best.b.quad]} '
        'q=${best.b.quad.quad.map((e) => "(${e.$1.toStringAsFixed(0)},${e.$2.toStringAsFixed(0)})").join(" ")}');
  }
  return [qa, qb];
}

List<RegionPolygon> fitEdgePolygons(
  Uint8List rgba,
  int w,
  int h, {
  bool debug = false,
}) {
  final seeds = fitEdgeRansacQuads(rgba, w, h, debug: debug);
  if (seeds.length != 2) return const [];
  return fitEdgePolygonsForSeeds(
      rgba, w, h, [for (final s in seeds) s.quad],
      debug: debug);
}

List<RegionPolygon> fitEdgePolygonsForSeeds(
  Uint8List rgba,
  int w,
  int h,
  List<List<(double, double)>> seeds, {
  bool debug = false,
}) {
  if (seeds.isEmpty) return const [];
  final g = colorSobel(rgba, w, h);
  final base = otsuGradThreshold(g);
  if (base <= 0) return const [];
  final wall = nonMaxSuppressAbs(g, base * 0.45);
  final polys = <List<(double, double)>>[
    for (final s in seeds) _wallPolygon(s, wall, w, h),
  ];
  _snapSharedBoundary(polys, 3.0);
  if (debug) {
    for (var i = 0; i < polys.length; i++) {
      // ignore: avoid_print
      print('POLY$i n=${polys[i].length} area=${RegionPolygon(polys[i]).area.toStringAsFixed(0)}');
    }
  }
  return [for (final p in polys) RegionPolygon(p)];
}

List<(double, double)> _wallPolygon(
  List<(double, double)> seed,
  Uint8List wall,
  int w,
  int h,
) {
  var cx = 0.0, cy = 0.0;
  for (final p in seed) {
    cx += p.$1;
    cy += p.$2;
  }
  cx /= seed.length;
  cy /= seed.length;

  double seedRadius(double dx, double dy) {
    var best = double.infinity;
    for (var i = 0; i < seed.length; i++) {
      final a = seed[i], b = seed[(i + 1) % seed.length];
      final ex = b.$1 - a.$1, ey = b.$2 - a.$2;
      final den = dx * ey - dy * ex;
      if (den.abs() < 1e-9) continue;
      final ax = a.$1 - cx, ay = a.$2 - cy;
      final t = (ax * ey - ay * ex) / den;
      final s = (ax * dy - ay * dx) / den;
      if (t > 1e-6 && s >= -0.05 && s <= 1.05 && t < best) best = t;
    }
    return best.isFinite ? best : 0.0;
  }

  const stepDeg = 2;
  final n = 360 ~/ stepDeg;
  final found = List<(double, double)?>.filled(n, null);
  final radii = List<double>.filled(n, -1);
  for (var k = 0; k < n; k++) {
    final ang = k * stepDeg * math.pi / 180;
    final dx = math.cos(ang), dy = math.sin(ang);
    final r0 = seedRadius(dx, dy);
    if (r0 <= 0) continue;
    final lo = math.max(5.0, r0 * 0.60);
    final hi = math.min(math.max(w, h).toDouble(), r0 * 1.65);
    final dev = math.max(5.0, r0 * 0.20);
    var bestD = double.infinity;
    (double, double)? hit;
    var hitR = 0.0;
    for (var t = lo; t <= hi; t += 1.0) {
      if ((t - r0).abs() > dev) continue;
      final x = (cx + dx * t).round();
      final y = (cy + dy * t).round();
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      if (wall[y * w + x] == 0) continue;
      final d = (t - r0).abs();
      if (d < bestD) {
        bestD = d;
        hit = (x.toDouble(), y.toDouble());
        hitR = t;
      }
    }
    if (hit != null) {
      found[k] = hit;
      radii[k] = hitR;
    }
  }

  var have = 0;
  for (final e in found) {
    if (e != null) have++;
  }
  if (have < 6) return List<(double, double)>.from(seed);

  List<int> nearest(int k, int dir) {
    for (var s = 1; s <= n; s++) {
      final i = (k + dir * s) % n;
      if (found[i] != null) return [i, s];
    }
    return [k, n];
  }

  final pts = <(double, double)>[];
  for (var k = 0; k < n; k++) {
    final ang = k * stepDeg * math.pi / 180;
    final dx = math.cos(ang), dy = math.sin(ang);
    final hit = found[k];
    if (hit != null) {
      pts.add(hit);
      continue;
    }
    final a = nearest(k, -1), b = nearest(k, 1);
    final ia = a[0], ib = b[0];
    final ra = radii[ia], rb = radii[ib];
    if (ra < 0 || rb < 0) continue;
    final t = (ra * b[1] + rb * a[1]) / (a[1] + b[1]);
    pts.add((cx + dx * t, cy + dy * t));
  }
  final out = <(double, double)>[];
  for (final p in pts) {
    if (out.isEmpty || _dist(out.last, p) > 0.7) out.add(p);
  }
  if (out.length > 2 && _dist(out.first, out.last) <= 0.7) out.removeLast();
  return out.length >= 8 ? out : List<(double, double)>.from(seed);
}

void _snapSharedBoundary(
  List<List<(double, double)>> polys,
  double tol,
) {
  if (polys.length != 2) return;
  final a = polys[0], b = polys[1];
  for (var i = 0; i < a.length; i++) {
    var best = double.infinity;
    var bj = -1;
    for (var j = 0; j < b.length; j++) {
      final d = _dist(a[i], b[j]);
      if (d < best) {
        best = d;
        bj = j;
      }
    }
    if (best <= tol) {
      final m = ((a[i].$1 + b[bj].$1) / 2, (a[i].$2 + b[bj].$2) / 2);
      a[i] = m;
      b[bj] = m;
    }
  }
}

// ignore: unused_element
RegionQuad _regionQuadFrom(
    List<(double, double)> q, RegionQuad src) {
  final minX = q.map((e) => e.$1).reduce(math.min).round();
  final maxX = q.map((e) => e.$1).reduce(math.max).round();
  final minY = q.map((e) => e.$2).reduce(math.min).round();
  final maxY = q.map((e) => e.$2).reduce(math.max).round();
  return RegionQuad(q, _polyArea(q).round(), src.aspect, minX, minY, maxX, maxY);
}

// ignore: unused_element
List<(double, double)> _refineQuadToFace(
  List<(double, double)> q,
  Uint8List rgba,
  int w,
  int h,
  List<_HLine> lines,
) {
  final center = _center(q);
  final bboxW = q.map((e) => e.$1).reduce(math.max) -
      q.map((e) => e.$1).reduce(math.min);
  final bboxH = q.map((e) => e.$2).reduce(math.max) -
      q.map((e) => e.$2).reduce(math.min);
  final rs = <int>[], gs = <int>[], bs = <int>[];
  for (var y = (center.$2 - bboxH * 0.22).round();
      y <= (center.$2 + bboxH * 0.22).round();
      y += 2) {
    for (var x = (center.$1 - bboxW * 0.22).round();
        x <= (center.$1 + bboxW * 0.22).round();
        x += 2) {
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      final p = (x.toDouble(), y.toDouble());
      if (!_insideQuad(p, q)) continue;
      final i = (y * w + x) * 4;
      rs.add(rgba[i]);
      gs.add(rgba[i + 1]);
      bs.add(rgba[i + 2]);
    }
  }
  if (rs.length < 12) return q;
  rs.sort();
  gs.sort();
  bs.sort();
  final fr = rs[rs.length ~/ 2], fg = gs[gs.length ~/ 2],
      fb = bs[bs.length ~/ 2];
  final fhsv = _hsvOf(fr, fg, fb);
  bool sameFace(int i) {
    final hsv = _hsvOf(rgba[i], rgba[i + 1], rgba[i + 2]);
    if (fhsv.$2 < 0.18) {
      return hsv.$2 < 0.24 && hsv.$3 > fhsv.$3 * 0.40;
    }
    return _hueGap(hsv.$1, fhsv.$1) < 20 &&
        hsv.$2 > 0.20 &&
        hsv.$3 > fhsv.$3 * 0.35;
  }

  final out = <_HLine>[];
  for (var s = 0; s < 4; s++) {
    final a = q[s], b = q[(s + 1) % 4];
    final mid = ((a.$1 + b.$1) / 2, (a.$2 + b.$2) / 2);
    var nx = mid.$1 - center.$1, ny = mid.$2 - center.$2;
    final nl = math.sqrt(nx * nx + ny * ny);
    if (nl < 1) {
      out.add(_lineFromPoints(a, b));
      continue;
    }
    nx /= nl;
    ny /= nl;
    final curD = nl;
    final hits = <double>[];
    for (final u in [-0.30, -0.15, 0.0, 0.15, 0.30]) {
      final sp = (a.$1 + (b.$1 - a.$1) * u, a.$2 + (b.$2 - a.$2) * u);
      var dx = sp.$1 - center.$1, dy = sp.$2 - center.$2;
      final dl = math.sqrt(dx * dx + dy * dy);
      if (dl < 2) continue;
      dx /= dl;
      dy /= dl;
      final maxT = dl * 1.35;
      var lastFace = 0.0, bad = 0;
      for (var t = 2.0; t <= maxT; t += 1.0) {
        final x = (center.$1 + dx * t).round();
        final y = (center.$2 + dy * t).round();
        if (x < 0 || y < 0 || x >= w || y >= h) break;
        final idx = (y * w + x) * 4;
        if (sameFace(idx)) {
          lastFace = t;
          bad = 0;
        } else {
          bad++;
          if (bad >= 6) break;
        }
      }
      if (lastFace > curD * 0.55 && lastFace < curD * 1.35) {
        final px = center.$1 + dx * lastFace;
        final py = center.$2 + dy * lastFace;
        hits.add((px - center.$1) * nx + (py - center.$2) * ny);
      }
    }
    if (hits.isEmpty) {
      out.add(_lineFromPoints(a, b));
      continue;
    }
    hits.sort();
    final td = hits[hits.length ~/ 2];
    final line0 = _lineFromPoints(a, b);
    final rad = line0.theta * math.pi / 180;
    final lx = math.cos(rad), ly = math.sin(rad);
    final px = center.$1 + nx * td, py = center.$2 + ny * td;
    var bestLine = _HLine(line0.theta, px * lx + py * ly, line0.support);
    bestLine.seg = line0.seg;
    var bestOff = 4.0;
    for (final l in lines) {
      if (_lineAngleGap(line0, l) > 12) continue;
      final lr = l.theta * math.pi / 180;
      final off =
          (px * math.cos(lr) + py * math.sin(lr) - l.rho).abs();
      if (off < bestOff && _lineSegCov(a, b, l) >= 0.25) {
        bestOff = off;
        bestLine = l;
      }
    }
    out.add(bestLine);
  }
  final refined = <(double, double)>[];
  for (var i = 0; i < 4; i++) {
    final p = _intersect(out[(i + 3) % 4], out[i]);
    if (p.$1.isNaN || p.$2.isNaN) return q;
    refined.add(p);
  }
  final area = _polyArea(refined);
  final oldArea = _polyArea(q);
  if (area < oldArea * 0.45 || area > oldArea * 1.9) return q;
  return refined;
}

bool _insideQuad((double, double) p, List<(double, double)> q) {
  var sign = 0.0;
  for (var i = 0; i < q.length; i++) {
    final a = q[i], b = q[(i + 1) % q.length];
    final cr = (b.$1 - a.$1) * (p.$2 - a.$2) -
        (b.$2 - a.$2) * (p.$1 - a.$1);
    if (cr.abs() < 1e-9) continue;
    if (sign == 0) {
      sign = cr;
    } else if (cr * sign < 0) {
      return false;
    }
  }
  return true;
}

bool _segmentSideColorsDifferent(Uint8List rgba, int w, int h, double x0, double y0, double x1, double y1) {
  final mx = (x0 + x1) / 2, my = (y0 + y1) / 2;
  final dx = x1 - x0, dy = y1 - y0;
  final len = math.sqrt(dx*dx + dy*dy);
  if (len < 1) return false;
  final nx = -dy/len, ny = dx/len;
  final sideColors = <List<int>>[];
  for (final sign in [1.0, -1.0]) {
    final rs = <int>[], gs = <int>[], bs = <int>[];
    for (final along in const [-4.0, 0.0, 4.0]) {
      for (final off in const [7.0, 10.0]) {
        final px = (mx + dx*along/len*4 + nx*sign*off).round();
        final py = (my + dy*along/len*4 + ny*sign*off).round();
        if (px < 0 || py < 0 || px >= w || py >= h) continue;
        final i = (py*w + px)*4;
        rs.add(rgba[i]); gs.add(rgba[i+1]); bs.add(rgba[i+2]);
      }
    }
    if (rs.isEmpty) continue;
    rs.sort(); gs.sort(); bs.sort();
    sideColors.add([rs[rs.length~/2], gs[gs.length~/2], bs[bs.length~/2]]);
  }
  if (sideColors.length < 2) return false;
  final c0 = sideColors[0], c1 = sideColors[1];
  final dist = math.sqrt(
    math.pow(c0[0]-c1[0],2) + math.pow(c0[1]-c1[1],2) + math.pow(c0[2]-c1[2],2)
  );
  return dist > 40;
}

(double, double, double) _hsvOf(int r, int g, int b) {
  final rf = r / 255.0, gf = g / 255.0, bf = b / 255.0;
  final mx = math.max(rf, math.max(gf, bf));
  final mn = math.min(rf, math.min(gf, bf));
  final v = mx;
  final s = mx <= 1e-6 ? 0.0 : (mx - mn) / mx;
  if (s < 1e-6) return (0, s, v);
  final d = mx - mn;
  double h;
  if (mx == rf) {
    h = 60 * ((gf - bf) / d);
  } else if (mx == gf) {
    h = 60 * (2 + (bf - rf) / d);
  } else {
    h = 60 * (4 + (rf - gf) / d);
  }
  if (h < 0) h += 360;
  return (h, s, v);
}

double _hueGap(double a, double b) {
  final d = (a - b).abs();
  return math.min(d, 360 - d);
}

void _bridgeWallGaps(Uint8List wall, int w, int h, int maxGap) {
  final ends = <int>[];
  final tx = <double>[], ty = <double>[];
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      if (wall[i] == 0) continue;
      int nb = 0, px = 0, py = 0;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          if (wall[(y + dy) * w + x + dx] != 0) {
            nb++;
            px = x + dx;
            py = y + dy;
          }
        }
      }
      if (nb != 1) continue;
      ends.add(i);
      final vx = x - px, vy = y - py;
      final l = math.sqrt((vx * vx + vy * vy).toDouble());
      tx.add(vx / l);
      ty.add(vy / l);
    }
  }
  final used = List<bool>.filled(ends.length, false);
  for (var a = 0; a < ends.length; a++) {
    if (used[a]) continue;
    final ax = ends[a] % w, ay = ends[a] ~/ w;
    var best = -1;
    var bestD = maxGap + 1.0;
    for (var b = 0; b < ends.length; b++) {
      if (a == b || used[b]) continue;
      final bx = ends[b] % w, by = ends[b] ~/ w;
      final dx = bx - ax, dy = by - ay;
      final d = math.sqrt((dx * dx + dy * dy).toDouble());
      if (d < 2 || d > maxGap) continue;
      final ux = dx / d, uy = dy / d;
      if (tx[a] * ux + ty[a] * uy < 0.2) continue;
      if (tx[b] * -ux + ty[b] * -uy < 0.2) continue;
      if (d < bestD) {
        bestD = d;
        best = b;
      }
    }
    if (best < 0) continue;
    used[a] = true;
    used[best] = true;
    final bx = ends[best] % w, by = ends[best] ~/ w;
    final n = math.max((bestD).ceil(), 1);
    for (var s = 0; s <= n; s++) {
      final x = (ax + (bx - ax) * s / n).round();
      final y = (ay + (by - ay) * s / n).round();
      wall[y * w + x] = 1;
    }
  }
}

/// Contour-first fit: the wall already forms closed piece outlines, so find
/// enclosed wall holes directly. No line is fitted or invented here.
List<RegionQuad> fitEdgeHoleQuads(
  Uint8List rgba,
  int w,
  int h, {
  double? absThreshold,
  bool debug = false,
}) {
  final g = colorSobel(rgba, w, h);
  final base = otsuGradThreshold(g);
  final thr = absThreshold ?? base * 0.65;
  if (thr <= 0) return const [];
  final wall = nonMaxSuppressAbs(g, thr);
  final n = w * h;
  _bridgeWallGaps(wall, w, h, 30);
  // Close 1-2 px breaks left by NMS before region filling.
  final closed = Uint8List(n);
  const r = 1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (wall[y * w + x] == 0) continue;
      for (var dy = -r; dy <= r; dy++) {
        for (var dx = -r; dx <= r; dx++) {
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          closed[yy * w + xx] = 1;
        }
      }
    }
  }
  final outside = Uint8List(n);
  final queue = Int32List(n);
  var qh = 0, qt = 0;
  void seed(int i) {
    if (closed[i] == 0 && outside[i] == 0) {
      outside[i] = 1;
      queue[qt++] = i;
    }
  }

  for (var x = 0; x < w; x++) {
    seed(x);
    seed((h - 1) * w + x);
  }
  for (var y = 0; y < h; y++) {
    seed(y * w);
    seed(y * w + w - 1);
  }
  while (qh < qt) {
    final i = queue[qh++];
    final x = i % w, y = i ~/ w;
    if (x > 0) seed(i - 1);
    if (x + 1 < w) seed(i + 1);
    if (y > 0) seed(i - w);
    if (y + 1 < h) seed(i + w);
  }

  final seen = Uint8List(n);
  final cands = <_HQuad>[];
  final minArea = n * 0.012, maxArea = n * 0.16;
  for (var start = 0; start < n; start++) {
    if (closed[start] != 0 || outside[start] != 0 || seen[start] != 0) {
      continue;
    }
    var hh = 0, ht = 0;
    queue[ht++] = start;
    seen[start] = 1;
    final pix = <int>[];
    while (hh < ht) {
      final i = queue[hh++];
      pix.add(i);
      final x = i % w, y = i ~/ w;
      if (x > 0) {
        final j = i - 1;
        if (closed[j] == 0 && outside[j] == 0 && seen[j] == 0) {
          seen[j] = 1;
          queue[ht++] = j;
        }
      }
      if (x + 1 < w) {
        final j = i + 1;
        if (closed[j] == 0 && outside[j] == 0 && seen[j] == 0) {
          seen[j] = 1;
          queue[ht++] = j;
        }
      }
      if (y > 0) {
        final j = i - w;
        if (closed[j] == 0 && outside[j] == 0 && seen[j] == 0) {
          seen[j] = 1;
          queue[ht++] = j;
        }
      }
      if (y + 1 < h) {
        final j = i + w;
        if (closed[j] == 0 && outside[j] == 0 && seen[j] == 0) {
          seen[j] = 1;
          queue[ht++] = j;
        }
      }
    }
    if (debug) {
      // ignore: avoid_print
      print('HOLE size=${pix.length} min=${minArea.round()}');
    }
    if (pix.length < minArea || pix.length > maxArea) continue;
    var cx = 0.0, cy = 0.0;
    for (final i in pix) {
      cx += i % w;
      cy += i ~/ w;
    }
    cx /= pix.length;
    cy /= pix.length;
    var cxx = 0.0, cxy = 0.0, cyy = 0.0;
    for (final i in pix) {
      final dx = i % w - cx, dy = i ~/ w - cy;
      cxx += dx * dx;
      cxy += dx * dy;
      cyy += dy * dy;
    }
    final theta = 0.5 * math.atan2(2 * cxy, cxx - cyy);
    final dx = math.cos(theta), dy = math.sin(theta);
    final nx = -dy, ny = dx;
    var tmin = double.infinity, tmax = -double.infinity;
    var smin = double.infinity, smax = -double.infinity;
    for (final i in pix) {
      final px = i % w - cx, py = i ~/ w - cy;
      final t = px * dx + py * dy;
      final s = px * nx + py * ny;
      if (t < tmin) tmin = t;
      if (t > tmax) tmax = t;
      if (s < smin) smin = s;
      if (s > smax) smax = s;
    }
    const grow = 3.0;
    tmin -= grow;
    tmax += grow;
    smin -= grow;
    smax += grow;
    final q = [
      (cx + dx * tmin + nx * smin, cy + dy * tmin + ny * smin),
      (cx + dx * tmax + nx * smin, cy + dy * tmax + ny * smin),
      (cx + dx * tmax + nx * smax, cy + dy * tmax + ny * smax),
      (cx + dx * tmin + nx * smax, cy + dy * tmin + ny * smax),
    ];
    final area = _polyArea(q);
    final s0 = _dist(q[0], q[1]), s1 = _dist(q[1], q[2]);
    final s2 = _dist(q[2], q[3]), s3 = _dist(q[3], q[0]);
    final minSide = [s0, s1, s2, s3].reduce(math.min);
    final maxSide = [s0, s1, s2, s3].reduce(math.max);
    if (minSide < math.min(w, h) * 0.08) continue;
    final aspect = maxSide / minSide;
    if (aspect < 1.10 || aspect > 2.25) continue;
    final counts = List<int>.filled(5, 0);
    for (final i in pix) {
      counts[_faceLabelAt(rgba, i * 4)]++;
    }
    var dom = 0;
    for (var c = 1; c < 5; c++) {
      if (counts[c] > dom) dom = counts[c];
    }
    final faceFrac = pix.isEmpty ? 0.0 : dom / pix.length;
    if (dom == 0 || faceFrac < 0.52) continue;
    final fill = pix.length / area;
    if (debug) {
      // ignore: avoid_print
      print('HOLEQ area=${area.toStringAsFixed(0)} aspect=${aspect.toStringAsFixed(2)} fill=${fill.toStringAsFixed(2)} q=$q');
    }
    if (fill < 0.38) continue;
    final minX = q.map((e) => e.$1).reduce(math.min).round();
    final maxX = q.map((e) => e.$1).reduce(math.max).round();
    final minY = q.map((e) => e.$2).reduce(math.min).round();
    final maxY = q.map((e) => e.$2).reduce(math.max).round();
    final score = math.min(1.0, fill) * 0.45 +
        (1 / (1 + (aspect - 1.55).abs())) * 0.35 +
        math.min(1.0, area / (n * 0.04)) * 0.20;
    cands.add(_HQuad(
        RegionQuad(q, area.round(), aspect, minX, minY, maxX, maxY),
        area,
        aspect,
        fill,
        score,
        minSide));
  }
  if (cands.isEmpty) return const [];
  cands.sort((a, b) => b.score.compareTo(a.score));
  final kept = <_HQuad>[];
  for (final q in cands) {
    var dup = false;
    for (final k in kept) {
      if (_quadAabbIoU(q.quad, k.quad) > 0.70) {
        dup = true;
        break;
      }
    }
    if (!dup) kept.add(q);
  }
  _HQuad? ba, bb;
  var bestScore = -1.0;
  for (var i = 0; i < kept.length; i++) {
    for (var j = i + 1; j < kept.length; j++) {
      final a = kept[i], b = kept[j];
      final ar = math.min(a.area, b.area) / math.max(a.area, b.area);
      if (ar < 0.70 || (a.aspect - b.aspect).abs() > 0.45) continue;
      final cd = _dist(_center(a.quad.quad), _center(b.quad.quad));
      if (cd < math.sqrt(math.max(a.area, b.area)) * 0.30) continue;
      final sc = a.score + b.score + ar;
      if (sc > bestScore) {
        bestScore = sc;
        ba = a;
        bb = b;
      }
    }
  }
  if (ba == null || bb == null) return const [];
  return [ba.quad, bb.quad];
}

/// Low-threshold wall + closed-quad shape filter. Unlike the production path
/// this never seeds from face colour: a piece must be explained by four wall
/// lines whose opposite sides are similar and whose corners close.
List<RegionQuad> fitEdgeLoopQuads(
  Uint8List rgba,
  int w,
  int h, {
  double? absThreshold,
}) {
  final g = colorSobel(rgba, w, h);
  final base = otsuGradThreshold(g);
  final thr = absThreshold ?? base * 0.65;
  if (thr <= 0) return const [];
  final wall = nonMaxSuppressAbs(g, thr);
  final comps = _wallComponents(wall, w, h);
  final minLen = math.min(w, h) * 0.035;
  final lines = <_HLine>[];
  var seed = 17;
  for (final comp in comps) {
    if (comp.length < 10) continue;
    final cp = <(double, double)>[
      for (final idx in comp) ((idx % w).toDouble(), (idx ~/ w).toDouble()),
    ];
    final active = List<bool>.filled(cp.length, true);
    final rnd = math.Random(seed++);
    var found = 0;
    while (found < 10) {
      final avail = <int>[];
      for (var i = 0; i < cp.length; i++) {
        if (active[i]) avail.add(i);
      }
      if (avail.length < 10) break;
      List<int>? best;
      var bestN = 0;
      for (var it = 0; it < 180; it++) {
        final a = cp[avail[rnd.nextInt(avail.length)]];
        final b = cp[avail[rnd.nextInt(avail.length)]];
        if (_dist(a, b) < minLen * 0.5) continue;
        final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
        final len = math.sqrt(dx * dx + dy * dy);
        if (len < 1) continue;
        final inl = <int>[];
        for (final i in avail) {
          final p = cp[i];
          final d = ((p.$1 - a.$1) * dy - (p.$2 - a.$2) * dx).abs() / len;
          if (d <= 1.8) inl.add(i);
        }
        if (inl.length > bestN) {
          bestN = inl.length;
          best = inl;
        }
      }
      if (best == null || bestN < 8) break;
      final line = _fitPcaLine(cp, best);
      if (line == null || line.seg!.length < minLen) {
        for (final i in best) {
          active[i] = false;
        }
        continue;
      }
      lines.add(line);
      found++;
      final rad = line.theta * math.pi / 180;
      for (var i = 0; i < cp.length; i++) {
        if (!active[i]) continue;
        final p = cp[i];
        final d = (p.$1 * math.cos(rad) + p.$2 * math.sin(rad) - line.rho).abs();
        if (d <= 2.2) active[i] = false;
      }
    }
  }
  var merged = _mergeCollinear(lines, math.min(w, h) * 0.14);
  merged.removeWhere((l) {
    final s = l.seg;
    return s == null || s.length < 2 || l.support / s.length < 0.28;
  });
  merged.sort((a, b) => b.support.compareTo(a.support));
  final capped = merged.take(40).toList();
  if (capped.length < 4) return const [];

  final n = w * h;
  final minArea = n * 0.018, maxArea = n * 0.20;
  final cands = <_HQuad>[];
  for (var i = 0; i < capped.length; i++) {
    for (var j = i + 1; j < capped.length; j++) {
      if (!_parallel(capped[i], capped[j])) continue;
      for (var k = 0; k < capped.length; k++) {
        if (!_perp(capped[i], capped[k])) continue;
        for (var l = k + 1; l < capped.length; l++) {
          if (!_parallel(capped[k], capped[l])) continue;
          if (!_perp(capped[i], capped[l]) || !_perp(capped[j], capped[l])) {
            continue;
          }
          final p00 = _intersect(capped[i], capped[k]);
          final p10 = _intersect(capped[j], capped[k]);
          final p11 = _intersect(capped[j], capped[l]);
          final p01 = _intersect(capped[i], capped[l]);
          if (p00.$1.isNaN || p10.$1.isNaN || p11.$1.isNaN || p01.$1.isNaN) {
            continue;
          }
          final quad = [p00, p10, p11, p01];
          final area = _polyArea(quad);
          if (area < minArea || area > maxArea) continue;
          final s0 = _dist(p00, p10), s1 = _dist(p10, p11);
          final s2 = _dist(p11, p01), s3 = _dist(p01, p00);
          final minSide = [s0, s1, s2, s3].reduce(math.min);
          final maxSide = [s0, s1, s2, s3].reduce(math.max);
          if (minSide < math.min(w, h) * 0.08) continue;
          final aspect = maxSide / minSide;
          if (aspect > 2.05) continue;
          if (area / (minSide * maxSide) < 0.76) continue;
          final opp0 = math.min(s0, s2) / math.max(s0, s2);
          final opp1 = math.min(s1, s3) / math.max(s1, s3);
          if (opp0 < 0.72 || opp1 < 0.72) continue;
          final sideCovs = [
            _lineSegCov(p00, p10, capped[k]),
            _lineSegCov(p10, p11, capped[j]),
            _lineSegCov(p11, p01, capped[l]),
            _lineSegCov(p01, p00, capped[i]),
          ];
          final minCov = sideCovs.reduce(math.min);
          if (minCov < 0.50) continue;
          final wallCovs = [
            _segCov(p00, p10, wall, w, h),
            _segCov(p10, p11, wall, w, h),
            _segCov(p11, p01, wall, w, h),
            _segCov(p01, p00, wall, w, h),
          ];
          if (wallCovs.reduce(math.min) < 0.22) continue;
          final wallCov = wallCovs.reduce((a, b) => a + b) / 4;
          final span = sideCovs.reduce((a, b) => a + b) / 4;
          final shape = (opp0 + opp1) / 2;
          final score = span * 0.35 +
              wallCov * 0.20 +
              shape * 0.25 +
              (1 / (1 + (aspect - 1.55).abs())) * 0.20;
          final minX = quad.map((e) => e.$1).reduce(math.min).round();
          final maxX = quad.map((e) => e.$1).reduce(math.max).round();
          final minY = quad.map((e) => e.$2).reduce(math.min).round();
          final maxY = quad.map((e) => e.$2).reduce(math.max).round();
          cands.add(_HQuad(
              RegionQuad(quad, area.round(), aspect, minX, minY, maxX, maxY),
              area,
              aspect,
              wallCov,
              score,
              minSide));
        }
      }
    }
  }
  if (cands.isEmpty) return const [];
  cands.sort((a, b) => b.score.compareTo(a.score));
  final kept = <_HQuad>[];
  for (final q in cands) {
    var dup = false;
    for (final k in kept) {
      final iou = _quadAabbIoU(q.quad, k.quad);
      final ar = math.min(q.area, k.area) / math.max(q.area, k.area);
      if (iou > 0.80 || (iou > 0.55 && ar > 0.80)) {
        dup = true;
        break;
      }
    }
    if (!dup) kept.add(q);
    if (kept.length >= 40) break;
  }
  final best = _bestPair(kept);
  if (best == null) return const [];
  return [best.a.quad, best.b.quad];
}

_HLine? _fitPcaLine(List<(double, double)> pts, List<int> inl) {
  if (inl.length < 3) return null;
  var mx = 0.0, my = 0.0;
  for (final i in inl) {
    mx += pts[i].$1;
    my += pts[i].$2;
  }
  mx /= inl.length;
  my /= inl.length;
  var cxx = 0.0, cxy = 0.0, cyy = 0.0;
  for (final i in inl) {
    final dx = pts[i].$1 - mx, dy = pts[i].$2 - my;
    cxx += dx * dx;
    cxy += dx * dy;
    cyy += dy * dy;
  }
  final theta = 0.5 * math.atan2(2 * cxy, cxx - cyy);
  final dx = math.cos(theta), dy = math.sin(theta);
  final nx = -dy, ny = dx;
  final rho = mx * nx + my * ny;
  var minP = double.infinity, maxP = -double.infinity;
  for (final i in inl) {
    final t = pts[i].$1 * dx + pts[i].$2 * dy;
    if (t < minP) minP = t;
    if (t > maxP) maxP = t;
  }
  final x0 = mx + dx * (minP - mx * dx - my * dy);
  final y0 = my + dy * (minP - mx * dx - my * dy);
  final x1 = mx + dx * (maxP - mx * dx - my * dy);
  final y1 = my + dy * (maxP - mx * dx - my * dy);
  var nd = math.atan2(ny, nx) * 180 / math.pi;
  nd %= 180;
  if (nd < 0) nd += 180;
  final line = _HLine(nd, rho, inl.length);
  line.seg = _HSeg(x0, y0, x1, y1, maxP - minP);
  return line;
}

bool _parallel(_HLine a, _HLine b) {
  var d = (a.theta - b.theta).abs();
  d = math.min(d, 180 - d);
  return d <= 12;
}

bool _perp(_HLine a, _HLine b) {
  var d = (a.theta - b.theta).abs();
  d = math.min(d, 180 - d);
  return (d - 90).abs() <= 12;
}

double _lineSegCov((double, double) a, (double, double) b, _HLine line) {
  final seg = line.seg;
  if (seg == null) return 0;
  final sl = math.sqrt((seg.x1 - seg.x0) * (seg.x1 - seg.x0) +
      (seg.y1 - seg.y0) * (seg.y1 - seg.y0));
  if (sl < 2) return 0;
  final ux = (seg.x1 - seg.x0) / sl, uy = (seg.y1 - seg.y0) / sl;
  final ta = (a.$1 - seg.x0) * ux + (a.$2 - seg.y0) * uy;
  final tb = (b.$1 - seg.x0) * ux + (b.$2 - seg.y0) * uy;
  final lo = math.min(ta, tb), hi = math.max(ta, tb);
  final sideLen = hi - lo;
  if (sideLen < 2) return 0;
  final overlap = math.max(0.0, math.min(hi, sl) - math.max(lo, 0.0));
  return overlap / sideLen;
}
double _lineAngleGap(_HLine a, _HLine b) {
  final d = (a.theta - b.theta).abs();
  return math.min(d, 180 - d);
}

double _lineOffset(_HLine a, _HLine b) {
  final ta = a.theta * math.pi / 180, tb = b.theta * math.pi / 180;
  final dot = math.cos(ta) * math.cos(tb) + math.sin(ta) * math.sin(tb);
  return (a.rho - (dot >= 0 ? b.rho : -b.rho)).abs();
}

List<_HLine> _mergeCollinear(List<_HLine> input, double maxGap) {
  final groups = <List<_HLine>>[];
  (double, double) tRange(_HLine base, _HLine l) {
    final seg = l.seg;
    if (seg == null) return (double.infinity, -double.infinity);
    final rad = base.theta * math.pi / 180;
    final dx = -math.sin(rad), dy = math.cos(rad);
    final t0 = seg.x0 * dx + seg.y0 * dy;
    final t1 = seg.x1 * dx + seg.y1 * dy;
    return (math.min(t0, t1), math.max(t0, t1));
  }

  for (final l in input) {
    List<_HLine>? hit;
    for (final g in groups) {
      if (_lineAngleGap(l, g.first) > 5 ||
          _lineOffset(l, g.first) > 3.5) {
        continue;
      }
      var tmin = double.infinity, tmax = -double.infinity;
      for (final m in g) {
        final r = tRange(g.first, m);
        if (r.$1 < tmin) tmin = r.$1;
        if (r.$2 > tmax) tmax = r.$2;
      }
      final r = tRange(g.first, l);
      final gap = math.max(0.0, math.max(tmin - r.$2, r.$1 - tmax));
      if (gap <= maxGap) {
        hit = g;
        break;
      }
    }
    if (hit == null) {
      groups.add([l]);
    } else {
      hit.add(l);
    }
  }
  final out = <_HLine>[];
  for (final g in groups) {
    if (g.length == 1) {
      out.add(g.first);
      continue;
    }
    final base = g.first;
    final rad = base.theta * math.pi / 180;
    final nx = math.cos(rad), ny = math.sin(rad);
    final dx = -ny, dy = nx;
    var supSum = 0;
    var tmin = double.infinity, tmax = -double.infinity;
    for (final l in g) {
      final seg = l.seg;
      if (seg == null) continue;
      supSum += l.support;
      for (final p in [
        (seg.x0, seg.y0),
        (seg.x1, seg.y1),
      ]) {
        final t = p.$1 * dx + p.$2 * dy;
        if (t < tmin) tmin = t;
        if (t > tmax) tmax = t;
      }
    }
    if (supSum <= 0 || tmin.isInfinite || tmax - tmin < 2) {
      out.add(base);
      continue;
    }
    // Keep the strongest fragment's offset: averaging parallel fragments can
    // move the infinite line off the 1-px wall.
    final rho = base.rho;
    final ox = rho * nx, oy = rho * ny;
    final line = _HLine(base.theta, rho, supSum);
    line.seg = _HSeg(ox + dx * tmin, oy + dy * tmin, ox + dx * tmax,
        oy + dy * tmax, tmax - tmin);
    out.add(line);
  }
  return out;
}

int _faceLabelAt(Uint8List rgba, int i) {
  final r = rgba[i] / 255.0, g = rgba[i + 1] / 255.0,
      b = rgba[i + 2] / 255.0;
  final mx = math.max(r, math.max(g, b));
  final mn = math.min(r, math.min(g, b));
  final v = mx;
  if (v < 0.22) return 0;
  final s = mx <= 1e-6 ? 0.0 : (mx - mn) / mx;
  if (s < 0.16) return v > 0.58 ? 4 : 0;
  final d = mx - mn;
  var hue = 0.0;
  if (mx == r) {
    hue = 60 * ((g - b) / d);
  } else if (mx == g) {
    hue = 60 * (2 + (b - r) / d);
  } else {
    hue = 60 * (4 + (r - g) / d);
  }
  if (hue < 0) hue += 360;
  if (hue >= 35 && hue < 75 && s > 0.38) return 1;
  if (hue >= 75 && hue < 170 && s > 0.30) return 2;
  if (hue >= 170 && hue < 265 && s > 0.30) return 3;
  return 0;
}

double _faceCoverage(RegionQuad q, Uint8List rgba, int w, int h) {
  final counts = List<int>.filled(5, 0);
  var tot = 0;
  for (var y = q.minY; y <= q.maxY; y += 2) {
    for (var x = q.minX; x <= q.maxX; x += 2) {
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      if (!_insideQuad((x.toDouble(), y.toDouble()), q.quad)) continue;
      final l = _faceLabelAt(rgba, (y * w + x) * 4);
      counts[l]++;
      tot++;
    }
  }
  if (tot == 0) return 0;
  var mx = 0;
  for (var i = 1; i < 5; i++) {
    if (counts[i] > mx) mx = counts[i];
  }
  return mx / tot;
}

double _sideInsetCov((double, double) a, (double, double) b,
    (double, double) center, Uint8List rgba, int w, int h) {
  final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 4) return 0;
  final ux = dx / len, uy = dy / len;
  var nx = -uy, ny = ux;
  final mx = (a.$1 + b.$1) / 2, my = (a.$2 + b.$2) / 2;
  if ((center.$1 - mx) * nx + (center.$2 - my) * ny < 0) {
    nx = -nx;
    ny = -ny;
  }
  final n = math.max(12, (len / 2).round());
  var hit = 0, tot = 0;
  for (var i = 0; i <= n; i++) {
    final t = 0.15 + 0.70 * i / n;
    final px = a.$1 + dx * t, py = a.$2 + dy * t;
    var ok = false;
    for (final d in [5.0, 9.0, 13.0]) {
      final x = (px + nx * d).round(), y = (py + ny * d).round();
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      if (_faceLabelAt(rgba, (y * w + x) * 4) > 0) {
        ok = true;
        break;
      }
    }
    tot++;
    if (ok) hit++;
  }
  return tot == 0 ? 0 : hit / tot;
}

double _sideFaceBorderCov(
    (double, double) a, (double, double) b, Uint8List rgba, int w, int h) {
  final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 4) return 0;
  final ux = dx / len, uy = dy / len;
  final nx = -uy, ny = ux;
  final n = math.max(12, (len / 2).round());
  var hit = 0, tot = 0;
  for (var i = 0; i <= n; i++) {
    final t = 0.15 + 0.70 * i / n;
    final px = a.$1 + dx * t, py = a.$2 + dy * t;
    var ok = false;
    for (final d in [6.0, 10.0, 14.0]) {
      final x1 = (px + nx * d).round(), y1 = (py + ny * d).round();
      final x2 = (px - nx * d).round(), y2 = (py - ny * d).round();
      if (x1 < 0 || y1 < 0 || x1 >= w || y1 >= h) continue;
      if (x2 < 0 || y2 < 0 || x2 >= w || y2 >= h) continue;
      final i1 = (y1 * w + x1) * 4, i2 = (y2 * w + x2) * 4;
      final l1 = _faceLabelAt(rgba, i1), l2 = _faceLabelAt(rgba, i2);
      if (l1 == 0 && l2 == 0) continue;
      final diff = (rgba[i1] - rgba[i2]).abs() +
          (rgba[i1 + 1] - rgba[i2 + 1]).abs() +
          (rgba[i1 + 2] - rgba[i2 + 2]).abs();
      if (diff > 40 && (l1 > 0 || l2 > 0)) {
        ok = true;
        break;
      }
    }
    tot++;
    if (ok) hit++;
  }
  return tot == 0 ? 0 : hit / tot;
}

List<List<int>> _wallComponents(Uint8List wall, int w, int h) {
  final n = w * h;
  final seen = Uint8List(n);
  final out = <List<int>>[];
  final queue = Int32List(n);
  for (var start = 0; start < n; start++) {
    if (wall[start] == 0 || seen[start] != 0) continue;
    var qh = 0, qt = 0;
    queue[qt++] = start;
    seen[start] = 1;
    final comp = <int>[];
    while (qh < qt) {
      final idx = queue[qh++];
      comp.add(idx);
      final x = idx % w, y = idx ~/ w;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          final ni = yy * w + xx;
          if (wall[ni] != 0 && seen[ni] == 0) {
            seen[ni] = 1;
            queue[qt++] = ni;
          }
        }
      }
    }
    out.add(comp);
  }
  return out;
}
class _HLine {
  final double theta;
  final double rho;
  final int support;
  _HSeg? seg;
  _HLine(this.theta, this.rho, this.support);
}

class _HSeg {
  final double x0, y0, x1, y1, length;
  _HSeg(this.x0, this.y0, this.x1, this.y1, this.length);
}

class _HQuad {
  final RegionQuad quad;
  final double area, aspect, cov, score, side;
  _HQuad(this.quad, this.area, this.aspect, this.cov, this.score, this.side);
}

class _HPair {
  final _HQuad a, b;
  final double score;
  _HPair(this.a, this.b, this.score);
}

double _sideSegCov((double, double) a, (double, double) b, List<_HLine> lines) {
  final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 2) return 0;
  final ux = dx / len, uy = dy / len;
  final n = math.max(8, (len / 2).round());
  var hit = 0, tot = 0;
  for (var i = 0; i <= n; i++) {
    final t = 0.08 + 0.84 * i / n;
    final px = a.$1 + dx * t, py = a.$2 + dy * t;
    tot++;
    var ok = false;
    for (final l in lines) {
      final s = l.seg;
      if (s == null) continue;
      final sx = s.x1 - s.x0, sy = s.y1 - s.y0;
      final sl = math.sqrt(sx * sx + sy * sy);
      if (sl < 8) continue;
      final dot = ((sx * ux + sy * uy) / sl).abs();
      if (dot < 0.96) continue;
      final d = ((px - s.x0) * sy - (py - s.y0) * sx).abs() / sl;
      if (d > 3.0) continue;
      final along = (px - s.x0) * sx / sl + (py - s.y0) * sy / sl;
      if (along < -2 || along > sl + 2) continue;
      ok = true;
      break;
    }
    if (ok) hit++;
  }
  return tot == 0 ? 0 : hit / tot;
}

_HSeg? _lineSegment(_HLine l, List<(int, int)> pts, int w, int h) {
  final rad = l.theta * math.pi / 180;
  final nx = math.cos(rad), ny = math.sin(rad);
  final dx = -ny, dy = nx;
  double? minP, maxP;
  for (final p in pts) {
    final d = (p.$1 * nx + p.$2 * ny - l.rho).abs();
    if (d > 1.8) continue;
    final t = p.$1 * dx + p.$2 * dy;
    if (minP == null || t < minP) minP = t;
    if (maxP == null || t > maxP) maxP = t;
  }
  if (minP == null || maxP == null || maxP - minP < 4) return null;
  return _HSeg(minP * dx + l.rho * nx, minP * dy + l.rho * ny,
      maxP * dx + l.rho * nx, maxP * dy + l.rho * ny, maxP - minP);
}

List<_HQuad> _rectanglesFromLines(
    List<_HLine> lines,
    Uint8List wall,
    int w,
    int h,
    double minArea,
    double maxArea,
    double maxAspect,
    double minCoverage) {
  final groups = <List<_HLine>>[];
  for (final l in lines) {
    var placed = false;
    for (final g in groups) {
      var da = (l.theta - g.first.theta).abs();
      da = math.min(da, 180 - da);
      if (da <= 6) {
        g.add(l);
        placed = true;
        break;
      }
    }
    if (!placed) groups.add([l]);
  }
  final out = <_HQuad>[];
  for (var i = 0; i < groups.length; i++) {
    for (var j = i + 1; j < groups.length; j++) {
      var da = (groups[i].first.theta - groups[j].first.theta).abs();
      da = math.min(da, 180 - da);
      if (da < 76 || da > 104) continue;
      final ga = groups[i].take(8).toList();
      final gb = groups[j].take(8).toList();
      for (var a = 0; a < ga.length - 1; a++) {
        for (var b = a + 1; b < ga.length; b++) {
          for (var c = 0; c < gb.length - 1; c++) {
            for (var d = c + 1; d < gb.length; d++) {
              final p00 = _intersect(ga[a], gb[c]);
              final p10 = _intersect(ga[b], gb[c]);
              final p11 = _intersect(ga[b], gb[d]);
              final p01 = _intersect(ga[a], gb[d]);
              if (p00.$1.isNaN || p10.$1.isNaN || p11.$1.isNaN || p01.$1.isNaN) {
                continue;
              }
              final q = [p00, p10, p11, p01];
              final area = _polyArea(q);
              if (area < minArea || area > maxArea) continue;
              final s01 = _dist(p00, p10), s12 = _dist(p10, p11);
              final s23 = _dist(p11, p01), s30 = _dist(p01, p00);
              final minSide = [s01, s12, s23, s30].reduce(math.min);
              final maxSide = [s01, s12, s23, s30].reduce(math.max);
              if (minSide < math.min(w, h) * 0.08) continue;
              final aspect = maxSide / minSide;
              if (aspect > maxAspect || area / (minSide * maxSide) < 0.75) {
                continue;
              }
              final covs = [
                _segCov(p00, p10, wall, w, h),
                _segCov(p10, p11, wall, w, h),
                _segCov(p11, p01, wall, w, h),
                _segCov(p01, p00, wall, w, h),
              ];
              final minCov = covs.reduce(math.min);
              if (minCov < minCoverage) continue;
              final segCovs = [
                _sideSegCov(p00, p10, lines),
                _sideSegCov(p10, p11, lines),
                _sideSegCov(p11, p01, lines),
                _sideSegCov(p01, p00, lines),
              ];
              final minSegCov = segCovs.reduce(math.min);
              if (minSegCov < 0.30) continue;
              final cov = (covs.reduce((x, y) => x + y) / 4) * 0.6 +
                  (segCovs.reduce((x, y) => x + y) / 4) * 0.4;
              final score = cov * 0.45 +
                  (1 / (1 + (aspect - 1).abs())) * 0.10 +
                  math.min(1.0, minSide / (math.min(w, h) * 0.22)) * 0.45;
              final xs = q.map((p) => p.$1).toList();
              final ys = q.map((p) => p.$2).toList();
              final minX = xs.reduce(math.min).round();
              final maxX = xs.reduce(math.max).round();
              final minY = ys.reduce(math.min).round();
              final maxY = ys.reduce(math.max).round();
              out.add(_HQuad(
                  RegionQuad(q, area.round(), aspect, minX, minY, maxX, maxY),
                  area, aspect, cov, score, minSide));
            }
          }
        }
      }
    }
  }
  out.sort((a, b) => b.score.compareTo(a.score));
  final kept = <_HQuad>[];
  for (final q in out) {
    var dup = false;
    for (final k in kept) {
      final iou = _quadAabbIoU(q.quad, k.quad);
      final ar = math.min(q.area, k.area) / math.max(q.area, k.area);
      if (iou > 0.80 || (iou > 0.55 && ar > 0.80)) {
        dup = true;
        break;
      }
    }
    if (!dup) kept.add(q);
    if (kept.length >= 100) break;
  }
  return kept;
}

_HPair? _bestPair(List<_HQuad> kept) {
  _HPair? best;
  var bestScore = -double.infinity;
  for (var i = 0; i < kept.length; i++) {
    for (var j = i + 1; j < kept.length; j++) {
      final pair = _pair(kept[i], kept[j]);
      if (pair != null && pair.score > bestScore) {
        best = pair;
        bestScore = pair.score;
      }
    }
  }
  return best;
}

List<_HQuad> _faceQuads(
  Uint8List rgba,
  int w,
  int h,
  List<_HLine> lines,
  Uint8List wall,
  double minArea,
  double maxArea, {
  bool debug = false,
}) {
  final n = w * h;
  final label = Uint8List(n);
  for (var i = 0; i < n; i++) {
    final j = i * 4;
    final r = rgba[j] / 255.0;
    final g = rgba[j + 1] / 255.0;
    final b = rgba[j + 2] / 255.0;
    final mx = math.max(r, math.max(g, b));
    final mn = math.min(r, math.min(g, b));
    final v = mx;
    if (v < 0.22) continue;
    final s = mx <= 1e-6 ? 0.0 : (mx - mn) / mx;
    if (s < 0.16) {
      if (v > 0.58) label[i] = 4;
      continue;
    }
    final d = mx - mn;
    var hue = 0.0;
    if (mx == r) {
      hue = 60 * ((g - b) / d);
    } else if (mx == g) {
      hue = 60 * (2 + (b - r) / d);
    } else {
      hue = 60 * (4 + (r - g) / d);
    }
    if (hue < 0) hue += 360;
    if (hue >= 35 && hue < 75 && s > 0.38) {
      label[i] = 1;
    } else if (hue >= 75 && hue < 170 && s > 0.30) {
      label[i] = 2;
    } else if (hue >= 170 && hue < 265 && s > 0.30) {
      label[i] = 3;
    }
  }

  final seen = Uint8List(n);
  final queue = Int32List(n);
  final out = <_HQuad>[];
  for (var start = 0; start < n; start++) {
    if (label[start] == 0 || seen[start] != 0) continue;
    final lab = label[start];
    var qh = 0, qt = 0;
    queue[qt++] = start;
    seen[start] = 1;
    final pix = <int>[];
    while (qh < qt) {
      final idx = queue[qh++];
      pix.add(idx);
      final x = idx % w, y = idx ~/ w;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          final ni = yy * w + xx;
          if (label[ni] == lab && seen[ni] == 0) {
            seen[ni] = 1;
            queue[qt++] = ni;
          }
        }
      }
    }
    if (debug) {
      // ignore: avoid_print
      print('FACE lab=$lab size=${pix.length}');
    }
    if (pix.length < minArea * 0.45 || pix.length > maxArea * 1.25) continue;
    var cx = 0.0, cy = 0.0;
    for (final idx in pix) {
      cx += idx % w;
      cy += idx ~/ w;
    }
    cx /= pix.length;
    cy /= pix.length;
    var cxx = 0.0, cxy = 0.0, cyy = 0.0;
    for (final idx in pix) {
      final px = idx % w - cx, py = idx ~/ w - cy;
      cxx += px * px;
      cxy += px * py;
      cyy += py * py;
    }
    final theta = 0.5 * math.atan2(2 * cxy, cxx - cyy);
    final dx = math.cos(theta), dy = math.sin(theta);
    final nx = -dy, ny = dx;
    var tmin = double.infinity, tmax = -double.infinity;
    var smin = double.infinity, smax = -double.infinity;
    for (final idx in pix) {
      final px = idx % w - cx, py = idx ~/ w - cy;
      final t = px * dx + py * dy;
      final s = px * nx + py * ny;
      if (t < tmin) tmin = t;
      if (t > tmax) tmax = t;
      if (s < smin) smin = s;
      if (s > smax) smax = s;
    }
    final corners = [
      (cx + dx * tmin + nx * smin, cy + dy * tmin + ny * smin),
      (cx + dx * tmax + nx * smin, cy + dy * tmax + ny * smin),
      (cx + dx * tmax + nx * smax, cy + dy * tmax + ny * smax),
      (cx + dx * tmin + nx * smax, cy + dy * tmin + ny * smax),
    ];
    final sideLines = <_HLine>[];
    for (var i = 0; i < 4; i++) {
      sideLines.add(_lineFromPoints(corners[i], corners[(i + 1) % 4]));
    }
    for (var i = 0; i < 4; i++) {
      final a = corners[i], b = corners[(i + 1) % 4];
      final len = _dist(a, b);
      if (len < 2) continue;
      final mid = ((a.$1 + b.$1) / 2, (a.$2 + b.$2) / 2);
      _HLine? best;
      var bestScore = 0.0;
      for (final l in lines) {
        if (_lineAngleGap(sideLines[i], l) > 12) continue;
        final rad = l.theta * math.pi / 180;
        final nx = math.cos(rad), ny = math.sin(rad);
        final dc = (cx * nx + cy * ny - l.rho).abs();
        final dm = (cx * nx + cy * ny - (mid.$1 * nx + mid.$2 * ny)).abs();
        if (dc < dm - 2) continue;
        if ((dc - dm).abs() > len * 0.22) continue;
        final cov = _lineSegCov(a, b, l);
        if (cov < 0.25) continue;
        final score = cov * 80 + math.min(20.0, l.support / 5) -
            (dc - dm).abs();
        if (score > bestScore) {
          bestScore = score;
          best = l;
        }
      }
      if (best != null) sideLines[i] = best;
    }
    final q = <(double, double)>[];
    var ok = true;
    for (var i = 0; i < 4; i++) {
      final p = _intersect(sideLines[(i + 3) % 4], sideLines[i]);
      if (p.$1.isNaN || p.$2.isNaN) {
        ok = false;
        break;
      }
      q.add(p);
    }
    if (!ok) continue;
    final area = _polyArea(q);
    if (area < minArea || area > maxArea) continue;
    final s0 = _dist(q[0], q[1]), s1 = _dist(q[1], q[2]);
    final s2 = _dist(q[2], q[3]), s3 = _dist(q[3], q[0]);
    final minSide = [s0, s1, s2, s3].reduce(math.min);
    final maxSide = [s0, s1, s2, s3].reduce(math.max);
    if (minSide < math.min(w, h) * 0.10) continue;
    final aspect = maxSide / minSide;
    if (aspect > 2.2) continue;
    if (area / (minSide * maxSide) < 0.70) continue;
    final wallCovs = [
      _segCov(q[0], q[1], wall, w, h),
      _segCov(q[1], q[2], wall, w, h),
      _segCov(q[2], q[3], wall, w, h),
      _segCov(q[3], q[0], wall, w, h),
    ];
    final wallCov = wallCovs.reduce((a, b) => a + b) / 4;
    final minX = q.map((e) => e.$1).reduce(math.min).round();
    final maxX = q.map((e) => e.$1).reduce(math.max).round();
    final minY = q.map((e) => e.$2).reduce(math.min).round();
    final maxY = q.map((e) => e.$2).reduce(math.max).round();
    final score = 0.93 + math.min(0.05, wallCov * 0.05) +
        math.min(0.02, (pix.length / area) * 0.02);
    if (debug) {
      // ignore: avoid_print
      print('FACEQ lab=$lab area=${area.toStringAsFixed(0)} wall='
          '${wallCov.toStringAsFixed(2)} q=${q.map((e) => "(${e.$1.toStringAsFixed(0)},${e.$2.toStringAsFixed(0)})").join(" ")}');
    }
    out.add(_HQuad(
        RegionQuad(q, area.round(), aspect, minX, minY, maxX, maxY),
        area,
        aspect,
        wallCov,
        score,
        minSide));
  }
  return out;
}

_HLine _lineFromPoints((double, double) a, (double, double) b) {
  final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
  final len = math.sqrt(dx * dx + dy * dy);
  var nd = math.atan2(dy, dx) * 180 / math.pi + 90;
  nd %= 180;
  if (nd < 0) nd += 180;
  final rad = nd * math.pi / 180;
  final rho = a.$1 * math.cos(rad) + a.$2 * math.sin(rad);
  final line = _HLine(nd, rho, (len / 2).round());
  line.seg = _HSeg(a.$1, a.$2, b.$1, b.$2, len);
  return line;
}

_HPair? _pair(_HQuad a, _HQuad b) {
  final amin = math.min(a.area, b.area), amax = math.max(a.area, b.area);
  if (amin / amax < 1 / 1.3) return null;
  final aspectDiff = (a.aspect - b.aspect).abs();
  if (aspectDiff > 0.4) return null;
  if (_quadOverlapRatio(a.quad, b.quad) > 0.10) return null;
  final ac = _center(a.quad.quad), bc = _center(b.quad.quad);
  final cd = _dist(ac, bc);
  final side = math.sqrt(amax);
  if (cd < side * 0.45 || cd > side * 2.8) return null;
  final gap = _aabbGap(a.quad, b.quad);
  if (gap > side * 0.5) return null;
  final sim = 1 - amin / amax;
  final score = (a.score + b.score) * 0.5 + sim * 0.5 +
      (1 - cd / (side * 2.8)) * 0.25 + (1 - gap / (side * 0.5)) * 0.25;
  return _HPair(a, b, score);
}

(double, double) _intersect(_HLine a, _HLine b) {
  final t1 = a.theta * math.pi / 180, t2 = b.theta * math.pi / 180;
  final n1x = math.cos(t1), n1y = math.sin(t1);
  final n2x = math.cos(t2), n2y = math.sin(t2);
  final det = n1x * n2y - n1y * n2x;
  if (det.abs() < 1e-9) return (double.nan, double.nan);
  final x = (a.rho * n2y - b.rho * n1y) / det;
  final y = (n1x * b.rho - n2x * a.rho) / det;
  return (x, y);
}

double _segCov((double, double) a, (double, double) b, Uint8List wall,
    int w, int h) {
  final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 1) return 0;
  final n = math.max(8, (len / 2).round());
  var hit = 0, tot = 0;
  for (var i = 0; i <= n; i++) {
    final t = 0.08 + 0.84 * i / n;
    final x = (a.$1 + dx * t).round(), y = (a.$2 + dy * t).round();
    if (x < 0 || y < 0 || x >= w || y >= h) continue;
    tot++;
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
  return tot == 0 ? 0 : hit / tot;
}

// ignore: unused_element
(int, int, int)? _quadFaceRgb(
  List<(double, double)> q,
  Uint8List rgba,
  int w,
  int h,
) {
  final xs = q.map((p) => p.$1);
  final ys = q.map((p) => p.$2);
  final x0 = xs.reduce(math.min).round(), x1 = xs.reduce(math.max).round();
  final y0 = ys.reduce(math.min).round(), y1 = ys.reduce(math.max).round();
  final rs = <int>[], gs = <int>[], bs = <int>[];
  for (var y = y0; y <= y1; y += 3) {
    for (var x = x0; x <= x1; x += 3) {
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      if (!_pointInPoly((x.toDouble(), y.toDouble()), q)) continue;
      final i = (y * w + x) * 4;
      rs.add(rgba[i]);
      gs.add(rgba[i + 1]);
      bs.add(rgba[i + 2]);
    }
  }
  if (rs.length < 20) return null;
  rs.sort();
  gs.sort();
  bs.sort();
  return (rs[rs.length ~/ 2], gs[gs.length ~/ 2], bs[bs.length ~/ 2]);
}

// ignore: unused_element
bool _sideSeparatesFace(
  (double, double) a,
  (double, double) b,
  (double, double) center,
  (int, int, int) face,
  Uint8List rgba,
  int w,
  int h,
) {
  final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 4) return false;
  var nx = -dy / len, ny = dx / len;
  final mx = (a.$1 + b.$1) / 2, my = (a.$2 + b.$2) / 2;
  if ((center.$1 - mx) * nx + (center.$2 - my) * ny < 0) {
    nx = -nx;
    ny = -ny;
  }
  var total = 0, ok = 0;
  for (final f in const [0.2, 0.35, 0.5, 0.65, 0.8]) {
    final px = a.$1 + dx * f, py = a.$2 + dy * f;
    for (final off in const [4.0, 8.0]) {
      final ix = (px + nx * off).round(), iy = (py + ny * off).round();
      final ox = (px - nx * off).round(), oy = (py - ny * off).round();
      if (ix < 0 || iy < 0 || ix >= w || iy >= h) continue;
      if (ox < 0 || oy < 0 || ox >= w || oy >= h) continue;
      final ii = (iy * w + ix) * 4, oi = (oy * w + ox) * 4;
      final inD = _rgbDist(
          rgba[ii], rgba[ii + 1], rgba[ii + 2], face.$1, face.$2, face.$3);
      final outD = _rgbDist(
          rgba[oi], rgba[oi + 1], rgba[oi + 2], face.$1, face.$2, face.$3);
      total++;
      if (inD < 85 && outD > 25) ok++;
    }
  }
  return total >= 4 && ok * 2 >= total;
}

double _rgbDist(int r, int g, int b, int r2, int g2, int b2) {
  final dr = (r - r2).toDouble(), dg = (g - g2).toDouble();
  final db = (b - b2).toDouble();
  return math.sqrt(dr * dr + dg * dg + db * db);
}

bool _pointInPoly((double, double) p, List<(double, double)> q) {
  var inside = false;
  for (var i = 0, j = q.length - 1; i < q.length; j = i++) {
    final a = q[i], b = q[j];
    if ((a.$2 > p.$2) != (b.$2 > p.$2)) {
      final x = (b.$1 - a.$1) * (p.$2 - a.$2) / (b.$2 - a.$2) + a.$1;
      if (p.$1 < x) inside = !inside;
    }
  }
  return inside;
}

double _polyArea(List<(double, double)> q) {
  var a = 0.0;
  for (var i = 0; i < q.length; i++) {
    final j = (i + 1) % q.length;
    a += q[i].$1 * q[j].$2 - q[j].$1 * q[i].$2;
  }
  return a.abs() / 2;
}

double _dist((double, double) a, (double, double) b) =>
    math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) +
        (a.$2 - b.$2) * (a.$2 - b.$2));

(double, double) _center(List<(double, double)> q) {
  var x = 0.0, y = 0.0;
  for (final p in q) {
    x += p.$1;
    y += p.$2;
  }
  return (x / q.length, y / q.length);
}

double _quadAabbIoU(RegionQuad a, RegionQuad b) {
  final ix = math.max(
      0.0, math.min(a.maxX, b.maxX) - math.max(a.minX, b.minX));
  final iy = math.max(
      0.0, math.min(a.maxY, b.maxY) - math.max(a.minY, b.minY));
  final inter = ix * iy;
  final ua = (a.maxX - a.minX) * (a.maxY - a.minY) +
      (b.maxX - b.minX) * (b.maxY - b.minY) - inter;
  return ua <= 0 ? 0 : inter / ua;
}

double _quadOverlapRatio(RegionQuad a, RegionQuad b) {
  final ix = math.max(
      0.0, math.min(a.maxX, b.maxX) - math.max(a.minX, b.minX));
  final iy = math.max(
      0.0, math.min(a.maxY, b.maxY) - math.max(a.minY, b.minY));
  if (ix <= 0 || iy <= 0) return 0;
  final inter = _convexOverlapArea(a.quad, b.quad);
  final amin = math.min(a.area, b.area);
  return amin <= 0 ? 0 : inter / amin;
}

double _polySignedArea(List<(double, double)> q) {
  var a = 0.0;
  for (var i = 0; i < q.length; i++) {
    final j = (i + 1) % q.length;
    a += q[i].$1 * q[j].$2 - q[j].$1 * q[i].$2;
  }
  return a / 2;
}

double _convexOverlapArea(
    List<(double, double)> a, List<(double, double)> b) {
  final clip = _polySignedArea(b) < 0 ? b.reversed.toList() : b;
  var poly = _polySignedArea(a) < 0 ? a.reversed.toList() : a;
  for (var i = 0; i < clip.length && poly.isNotEmpty; i++) {
    final c1 = clip[i], c2 = clip[(i + 1) % clip.length];
    final input = poly;
    poly = <(double, double)>[];
    var s = input.last;
    bool inside((double, double) p) =>
        (c2.$1 - c1.$1) * (p.$2 - c1.$2) -
            (c2.$2 - c1.$2) * (p.$1 - c1.$1) >=
        -1e-9;
    (double, double) cut((double, double) p, (double, double) e) {
      final ex = e.$1 - p.$1, ey = e.$2 - p.$2;
      final cx = c2.$1 - c1.$1, cy = c2.$2 - c1.$2;
      final den = ex * cy - ey * cx;
      if (den.abs() < 1e-12) return e;
      final t = ((c1.$1 - p.$1) * cy - (c1.$2 - p.$2) * cx) / den;
      return (p.$1 + ex * t, p.$2 + ey * t);
    }

    for (final e in input) {
      final inE = inside(e), inS = inside(s);
      if (inE) {
        if (!inS) poly.add(cut(s, e));
        poly.add(e);
      } else if (inS) {
        poly.add(cut(s, e));
      }
      s = e;
    }
  }
  return poly.length < 3 ? 0 : _polyArea(poly);
}

double _aabbGap(RegionQuad a, RegionQuad b) {
  final dx = math.max(0.0, math.max(a.minX - b.maxX, b.minX - a.maxX));
  final dy = math.max(0.0, math.max(a.minY - b.maxY, b.minY - a.maxY));
  return math.sqrt(dx * dx + dy * dy);
}
































