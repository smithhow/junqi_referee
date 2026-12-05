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

/// Ordered region boundary taken from the wall, not four synthetic corners.
class RegionPolygon {
  final List<(double, double)> points;
  final double area;
  final double aspect;
  final int minX, minY, maxX, maxY;

  RegionPolygon(this.points)
      : area = _polyArea(points),
        aspect = _bboxAspect(points),
        minX = points.map((p) => p.$1).reduce(math.min).round(),
        minY = points.map((p) => p.$2).reduce(math.min).round(),
        maxX = points.map((p) => p.$1).reduce(math.max).round(),
        maxY = points.map((p) => p.$2).reduce(math.max).round();

  static double _polyArea(List<(double, double)> q) {
    var a = 0.0;
    for (var i = 0; i < q.length; i++) {
      final j = (i + 1) % q.length;
      a += q[i].$1 * q[j].$2 - q[j].$1 * q[i].$2;
    }
    return a.abs() / 2;
  }

  static double _bboxAspect(List<(double, double)> q) {
    final xs = q.map((p) => p.$1);
    final ys = q.map((p) => p.$2);
    final w = xs.reduce(math.max) - xs.reduce(math.min);
    final h = ys.reduce(math.max) - ys.reduce(math.min);
    final lo = math.min(w, h), hi = math.max(w, h);
    return lo <= 0 ? 1.0 : hi / lo;
  }
}

/// Long/short sides from the one intact right angle opposite a clipped corner.
class RegionShape {
  final double longSide;
  final double shortSide;

  const RegionShape(this.longSide, this.shortSide);

  static RegionShape? fromQuad(List<(double, double)> q) {
    if (q.length < 4) return null;
    double d((double, double) a, (double, double) b) =>
        math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) +
            (a.$2 - b.$2) * (a.$2 - b.$2));
    final s = [
      for (var i = 0; i < 4; i++) d(q[i], q[(i + 1) % 4]),
    ];
    final pairA = (s[0] + s[2]) / 2;
    final pairB = (s[1] + s[3]) / 2;
    final long = math.max(pairA, pairB);
    final short = math.min(pairA, pairB);
    if (short < 4 || long <= 0) return null;
    return RegionShape(long, short);
  }

  static RegionShape? fromPolygon(List<(double, double)> raw) {
    if (raw.length < 3) return null;
    final hull = _hull(raw);
    final pts = _simplify(hull, 3.0);
    if (pts.length < 3) return null;
    var bestMin = 0.0;
    var bestLong = 0.0;
    var bestShort = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final a = pts[(i - 1 + pts.length) % pts.length];
      final b = pts[i];
      final c = pts[(i + 1) % pts.length];
      final v1x = a.$1 - b.$1, v1y = a.$2 - b.$2;
      final v2x = c.$1 - b.$1, v2y = c.$2 - b.$2;
      final l1 = math.sqrt(v1x * v1x + v1y * v1y);
      final l2 = math.sqrt(v2x * v2x + v2y * v2y);
      if (l1 < 2 || l2 < 2) continue;
      final cos = (v1x * v2x + v1y * v2y) / (l1 * l2);
      if (cos.abs() > 0.28) continue; // ~74-106 degrees
      final m = math.min(l1, l2);
      if (m > bestMin) {
        bestMin = m;
        bestLong = math.max(l1, l2);
        bestShort = math.min(l1, l2);
      }
    }
    if (bestMin <= 0) return null;
    return RegionShape(bestLong, bestShort);
  }

  static List<(double, double)> _hull(List<(double, double)> pts) {
    final p = List<(double, double)>.of(pts)
      ..sort((a, b) => a.$1 == b.$1
          ? a.$2.compareTo(b.$2)
          : a.$1.compareTo(b.$1));
    double cross((double, double) o, (double, double) a, (double, double) b) =>
        (a.$1 - o.$1) * (b.$2 - o.$2) - (a.$2 - o.$2) * (b.$1 - o.$1);
    final lo = <(double, double)>[];
    for (final q in p) {
      while (lo.length >= 2 &&
          cross(lo[lo.length - 2], lo.last, q) <= 0) {
        lo.removeLast();
      }
      lo.add(q);
    }
    final hi = <(double, double)>[];
    for (final q in p.reversed) {
      while (hi.length >= 2 &&
          cross(hi[hi.length - 2], hi.last, q) <= 0) {
        hi.removeLast();
      }
      hi.add(q);
    }
    lo.removeLast();
    hi.removeLast();
    return [...lo, ...hi];
  }

  static List<(double, double)> _simplify(
      List<(double, double)> pts, double eps) {
    if (pts.length <= 3) return pts;
    final out = <(double, double)>[pts.first];
    for (var i = 1; i < pts.length; i++) {
      final p = pts[i];
      if (_d(out.last, p) > 0.5) out.add(p);
    }
    if (out.length > 3 && _d(out.first, out.last) <= 0.5) out.removeLast();
    if (out.length <= 3) return out;
    final keep = <(double, double)>[out.first];
    _rdp(out, 0, out.length - 1, eps, keep);
    if (_d(keep.first, out.last) > eps) keep.add(out.last);
    return keep;
  }

  static void _rdp(List<(double, double)> p, int a, int b, double eps,
      List<(double, double)> keep) {
    if (b <= a + 1) return;
    final pa = p[a], pb = p[b];
    final dx = pb.$1 - pa.$1, dy = pb.$2 - pa.$2;
    final len = math.sqrt(dx * dx + dy * dy);
    var maxD = 0.0, idx = a;
    for (var i = a + 1; i < b; i++) {
      final q = p[i];
      final d = len < 1e-9
          ? _d(q, pa)
          : ((q.$1 - pa.$1) * dy - (q.$2 - pa.$2) * dx).abs() / len;
      if (d > maxD) {
        maxD = d;
        idx = i;
      }
    }
    if (maxD > eps) {
      _rdp(p, a, idx, eps, keep);
      keep.add(p[idx]);
      _rdp(p, idx, b, eps, keep);
    }
  }

  static double _d((double, double) a, (double, double) b) =>
      math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) +
          (a.$2 - b.$2) * (a.$2 - b.$2));
}

bool regionShapesMatch(RegionShape a, RegionShape b, {double tol = 0.25}) {
  if (a.longSide <= 0 || b.longSide <= 0) return false;
  final lr = a.longSide / b.longSide;
  final sr = a.shortSide / b.shortSide;
  return lr >= 1 - tol &&
      lr <= 1 + tol &&
      sr >= 1 - tol &&
      sr <= 1 + tol;
}

/// Long-axis angle (degrees) of an edge-enclosed piece polygon.
///
/// The rank text runs along the long side, so this is the angle that should be
/// removed before OCR.  Result is normalised to (-90, 90].
double quadTiltDegrees(List<(double, double)> q) {
  if (q.length < 2) return 0;
  var bestLen = -1.0;
  var bestAngle = 0.0;
  for (var i = 0; i < q.length; i++) {
    final a = q[i], b = q[(i + 1) % q.length];
    final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len > bestLen) {
      bestLen = len;
      bestAngle = math.atan2(dy, dx) * 180 / math.pi;
    }
  }
  while (bestAngle <= -90) {
    bestAngle += 180;
  }
  while (bestAngle > 90) {
    bestAngle -= 180;
  }
  return bestAngle;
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

/// 鍒ゅ畾鈥滆竟缂橀噺鍋忓皯鈥濈殑姣斾緥锛氫富闃堝€艰竟缂樺儚绱?< 璇ユ瘮渚?脳 鎬诲儚绱?鏃惰蛋鍏滃簳銆?
const double _kLowEdgeFrac = 0.005;

/// 绋€鐤忚竟缂樺満鏅部鐢ㄦ棫鐨勭浉瀵归槇鍊煎厹搴曪紙鐩稿 [GradMag.max]锛夈€?
const double _kSparseFallbackFrac = 0.25;

/// 涓婚槇鍊间笉瓒充袱鍧楁椂锛屾斁瀹芥渶灏忛潰绉悗鎸夐槇鍊煎崌搴忓皾璇曠殑鐩稿闃堝€奸樁姊€?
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

/// 鏀惧鍚庣殑鏈€灏忛潰绉瘮渚嬶紙涓庤皟鐢ㄦ柟鐨?[minAreaFrac] 鍙栬緝灏忚€咃級銆?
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

  Uint8List wallFor(double thr, bool bridgeGaps) {
    var wall = nonMaxSuppressAbs(g, thr);
    if (bridgeGaps) {
      // 琛?NMS 鍦ㄨ鐐?鐭竟澶勭暀涓嬬殑 1~2px 鏂偣锛涘彧鍦ㄦ病鏈夊彲鐢ㄩ厤瀵规椂鍚敤锛?
      // 閬垮厤姝ｅ父鍥剧墖鐨勫尯鍩熻闂繍绠楀悎骞躲€?
      wall = _close(wall, w, h, 2);
    }
    for (var d = 0; d < dilate; d++) {
      wall = _dilate(wall, w, h);
    }
    return wall;
  }

  List<RegionQuad> regionsFor(double thr, bool bridgeGaps) =>
      _regionsFromWall(wallFor(thr, bridgeGaps), w, h, minAreaFrac,
          maxAreaFrac, maxAspect);

  final primary = absThreshold ?? otsuGradThreshold(g);
  final primaryWall = nonMaxSuppressAbs(g, primary);
  var edgeCount = 0;
  for (final v in primaryWall) {
    if (v != 0) edgeCount++;
  }
  final lowEdges = edgeCount < (n * _kLowEdgeFrac).round();

  List<RegionQuad> build(bool bridgeGaps) {
    final regions = _regionsFromWall(
        wallFor(primary, bridgeGaps), w, h, minAreaFrac, maxAreaFrac, maxAspect);

    final relaxedMinArea = math.min(minAreaFrac, _kRelaxedMinAreaFrac);
    List<RegionQuad> relaxedFor(double thr) => _regionsFromWall(
        wallFor(thr, bridgeGaps),
        w,
        h,
        relaxedMinArea,
        maxAreaFrac,
        maxAspect);

    // 鏄惧紡闃堝€煎绾︼細涓嶆洿鎹㈤槇鍊硷紝鍙厑璁糕€滄斁瀹芥渶灏忛潰绉€濋噸璇曚竴娆★紱涓斿繀椤诲鍖哄煙鏁?
    // 鍗曡皟涓嶉檷鈥斺€斿彧鏈夊€欓€夋洿澶氭椂鎵嶆浛鎹富缁撴灉锛屼繚璇佷富缁撴灉 >=2 鏃朵笉浼氳闄嶇骇銆?
    if (absThreshold != null) {
      final relaxed = relaxedFor(primary);
      return relaxed.length > regions.length ? relaxed : regions;
    }

    // 涓婚槇鍊艰竟缂橀噺鍏呰冻涓斿凡缁欏嚭鑷冲皯涓ゅ潡鍖哄煙锛氫繚鎸佸師鏈夎涓虹洿鎺ヨ繑鍥炪€?
    if (regions.length >= 2 && !lowEdges) return regions;

    // 浠ヤ笅鍏滃簳鍏辩敤鈥滄渶澶ф湁鏁堝尯鍩熸暟鈥濊鍒欙細鍙帴鍙楁瘮褰撳墠鏇村鐨勫€欓€夛紱骞冲眬淇濈暀鏇存棭
    // 鐨勫€欓€夛紙涓婚槇鍊间紭鍏堬級銆傚洜姝や富缁撴灉 >=2 鏃剁粷涓嶄細琚?0/1 鍧楃殑鍏滃簳鏇挎崲銆?
    var best = regions;
    void consider(List<RegionQuad> candidate) {
      if (candidate.length > best.length) best = candidate;
    }

    // 杈圭紭閲忓亸灏戜絾涓婚槇鍊煎凡缁欏嚭鑷冲皯涓ゅ潡鍖哄煙锛氭部鐢ㄦ棫鐨勭浉瀵归槇鍊煎厹搴曪紝浣嗕粛璧?
    // 鏈€澶ц鏁拌鍒欙紙鏃у疄鐜版棤鏉′欢杩斿洖璇ュ厹搴曪紝鍙兘鎶?>=2 闄嶇骇鎴?0/1锛夈€?
    if (lowEdges) {
      consider(regionsFor(_kSparseFallbackFrac * g.max, bridgeGaps));
      consider(regionsFor(minFrac * g.max, bridgeGaps));
    }

    // 涓婚槇鍊间笉瓒充袱鍧楋細鏀惧鏈€灏忛潰绉悗鎸夆€滈槇鍊煎崌搴忊€濋€愮骇灏濊瘯銆傚崌搴忥紙浣庨槇鍊尖啋楂橀槇鍊硷級
    // 璁╂垜浠厛鐪嬪埌杈圭紭鏇村鐨勫€欓€夛紱鏈€缁堜粛鍙栨渶澶ц鏁帮紝鏁呴『搴忓彧褰卞搷骞冲眬褰掑睘銆?
    // 闃堝€奸泦鍚堜細鍘婚噸锛屽苟鏄惧紡鍖呭惈涓婚槇鍊间笌 minFrac*g.max銆?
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

  final normal = build(false);
  if (_hasPairCandidate(normal)) return normal;
  final bridged = build(true);
  if (_hasPairCandidate(bridged)) return bridged;
  return normal;
}

/// 鍑犱綍涓婃槸鍚﹀瓨鍦ㄤ竴瀵瑰彲閰嶅鍖哄煙锛堜笉鍚?OCR 鏍￠獙锛夈€?
bool _hasPairCandidate(List<RegionQuad> regions) {
  for (var i = 0; i < regions.length; i++) {
    for (var j = i + 1; j < regions.length; j++) {
      final a = regions[i], b = regions[j];
      final aa = _quadArea(a.quad), ab = _quadArea(b.quad);
      final mx = math.max(aa, ab);
      if (mx <= 0 || math.min(aa, ab) / mx < 1 / 1.3) continue;
      if ((a.aspect - b.aspect).abs() > 0.4) continue;
      final dx = math.max(0, math.max(a.minX - b.maxX, b.minX - a.maxX));
      final dy = math.max(0, math.max(a.minY - b.maxY, b.minY - a.maxY));
      if (math.sqrt(dx * dx + dy * dy) >= 10) continue;
      return true;
    }
  }
  return false;
}

/// 直接从 NMS 边点拟合四边形：按 8 邻域串成开曲线，端点间距 ≤ [maxGap]
/// 的曲线合并，再对合并后的点集拟合 minAreaRect。与 flood fill 不同，
/// 这里允许边链有微小缺口，不要求区域在像素级完全封闭。
List<RegionQuad> fitEdgeQuads(
  Uint8List rgba,
  int w,
  int h, {
  double? absThreshold,
  double minAreaFrac = 0.008,
  double maxAreaFrac = 0.20,
  double maxAspect = 2.6,
  int maxGap = 3,
  double minCoverage = 0.45,
}) {
  final n = w * h;
  final g = colorSobel(rgba, w, h);
  final thr = absThreshold ?? otsuGradThreshold(g);
  if (thr <= 0) return const [];
  final wall = nonMaxSuppressAbs(g, thr);
  final comp = Int32List(n)..fillRange(0, n, -1);
  final comps = <List<(double, double)>>[];
  final compIds = <List<int>>[];
  final queue = Int32List(n);
  for (var start = 0; start < n; start++) {
    if (wall[start] == 0 || comp[start] >= 0) continue;
    final id = comps.length;
    final pts = <(double, double)>[];
    final ids = <int>[];
    var qh = 0, qt = 0;
    queue[qt++] = start;
    comp[start] = id;
    while (qh < qt) {
      final idx = queue[qh++];
      ids.add(idx);
      final x = idx % w, y = idx ~/ w;
      pts.add((x.toDouble(), y.toDouble()));
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          final ni = yy * w + xx;
          if (wall[ni] != 0 && comp[ni] < 0) {
            comp[ni] = id;
            queue[qt++] = ni;
          }
        }
      }
    }
    comps.add(pts);
    compIds.add(ids);
  }
  if (comps.isEmpty) return const [];

  // 端点：8 邻域内同组件像素 ≤1 的点；闭合环没有端点。
  final endpoints = <List<(double, double)>>[];
  for (var id = 0; id < comps.length; id++) {
    final eps = <(double, double)>[];
    for (final idx in compIds[id]) {
      final x = idx % w, y = idx ~/ w;
      var deg = 0;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          if (comp[yy * w + xx] == id) deg++;
        }
      }
      if (deg <= 1) eps.add((x.toDouble(), y.toDouble()));
    }
    endpoints.add(eps);
  }

  final parent = List<int>.generate(comps.length, (i) => i);
  int find(int x) => parent[x] == x ? x : (parent[x] = find(parent[x]));
  void union(int a, int b) {
    final ra = find(a), rb = find(b);
    if (ra != rb) parent[rb] = ra;
  }

  final gap2 = maxGap * maxGap;
  for (var i = 0; i < endpoints.length; i++) {
    for (var j = i + 1; j < endpoints.length; j++) {
      var linked = false;
      for (final a in endpoints[i]) {
        for (final b in endpoints[j]) {
          if (_d2(a, b) <= gap2) {
            linked = true;
            break;
          }
        }
        if (linked) break;
      }
      if (linked) union(i, j);
    }
  }

  final groups = <int, List<(double, double)>>{};
  for (var id = 0; id < comps.length; id++) {
    groups.putIfAbsent(find(id), () => []).addAll(comps[id]);
  }

  final minArea = n * minAreaFrac;
  final maxArea = n * maxAreaFrac;
  final out = <RegionQuad>[];
  for (final pts in groups.values) {
    if (pts.length < 8) continue;
    final split = _trySplitPair(
        pts, wall, w, h, minArea, maxArea, maxAspect, minCoverage);
    if (split.length == 2) {
      out.addAll(split);
      continue;
    }
    final one =
        _fitPointQuad(pts, wall, w, h, minArea, maxArea, maxAspect, minCoverage);
    if (one != null) out.add(one);
  }

  out.sort((a, b) => _quadArea(b.quad).compareTo(_quadArea(a.quad)));
  final kept = <RegionQuad>[];
  for (final r in out) {
    var dup = false;
    for (final k in kept) {
      if (_bboxIoU(r, k) > 0.5) {
        dup = true;
        break;
      }
    }
    if (!dup) kept.add(r);
  }
  return kept;
}

RegionQuad? _fitPointQuad(List<(double, double)> pts, Uint8List wall,
    int w, int h, double minArea, double maxArea, double maxAspect,
    double minCoverage) {
  if (pts.length < 8) return null;
  final hull = _convexHull(pts);
  if (hull.length < 3) return null;
  final rect = _minAreaRect(hull);
  if (rect.length != 4) return null;
  final area = _quadArea(rect);
  if (area < minArea || area > maxArea) return null;
  final sides = <double>[
    for (var i = 0; i < 4; i++) math.sqrt(_d2(rect[i], rect[(i + 1) % 4])),
  ];
  final mn = sides.reduce(math.min);
  final mx = sides.reduce(math.max);
  if (mn <= 0 || mx / mn > maxAspect) return null;
  if (_perimeterCoverage(rect, wall, w, h) < minCoverage) return null;
  var minX = w, minY = h, maxX = -1, maxY = -1;
  for (final p in pts) {
    final x = p.$1.round(), y = p.$2.round();
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }
  return RegionQuad(rect, pts.length, mx / mn, minX, minY, maxX, maxY);
}

/// 两个棋子相邻时，它们的轮廓和中间接缝会连成一个连通域；单个 minRect 会
/// 把两颗棋一起框住。这里沿长轴中点试切，只有切线上确实有边墙（接缝）时
/// 才拆成两个四边形。
List<RegionQuad> _trySplitPair(List<(double, double)> pts, Uint8List wall,
    int w, int h, double minArea, double maxArea, double maxAspect,
    double minCoverage) {
  final hull = _convexHull(pts);
  if (hull.length < 3) return const [];
  final rect = _minAreaRect(hull);
  if (rect.length != 4) return const [];
  final s0 = math.sqrt(_d2(rect[0], rect[1]));
  final s1 = math.sqrt(_d2(rect[1], rect[2]));
  final cx = (rect[0].$1 + rect[1].$1 + rect[2].$1 + rect[3].$1) / 4;
  final cy = (rect[0].$2 + rect[1].$2 + rect[2].$2 + rect[3].$2) / 4;

  final axes = <((double, double), double)>[
    ((rect[1].$1 - rect[0].$1, rect[1].$2 - rect[0].$2), s1),
    ((rect[2].$1 - rect[1].$1, rect[2].$2 - rect[1].$2), s0),
  ];
  var bestScore = -double.infinity;
  var best = <RegionQuad>[];
  for (final (u, short) in axes) {
    final ulen = math.sqrt(u.$1 * u.$1 + u.$2 * u.$2);
    if (ulen <= 0) continue;
    final ux = u.$1 / ulen, uy = u.$2 / ulen;
    var minU = double.infinity, maxU = -double.infinity;
    for (final p in pts) {
      final d = (p.$1 - cx) * ux + (p.$2 - cy) * uy;
      if (d < minU) minU = d;
      if (d > maxU) maxU = d;
    }
    for (var ti = 3; ti <= 7; ti++) {
      final splitU = minU + (maxU - minU) * ti / 10;
      var hit = 0, total = 0;
      const steps = 24;
      for (var i = 0; i <= steps; i++) {
        final t = (i / steps - 0.5) * short;
        final x = (cx - uy * t + ux * splitU).round();
        final y = (cy + ux * t + uy * splitU).round();
        total++;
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
      if (total == 0 || hit / total < 0.45) continue;

      final left = <(double, double)>[];
      final right = <(double, double)>[];
      for (final p in pts) {
        final d = (p.$1 - cx) * ux + (p.$2 - cy) * uy;
        (d < splitU ? left : right).add(p);
      }
      final a = _fitPointQuad(
          left, wall, w, h, minArea, maxArea, maxAspect, minCoverage);
      final b = _fitPointQuad(
          right, wall, w, h, minArea, maxArea, maxAspect, minCoverage);
      if (a == null || b == null) continue;
      final aa = _quadArea(a.quad), ab = _quadArea(b.quad);
      final ratio = math.min(aa, ab) / math.max(aa, ab);
      final aspectDiff = (a.aspect - b.aspect).abs();
      if (ratio < 1 / 1.3 || aspectDiff > 0.4) continue;
      final dx = math.max(0, math.max(a.minX - b.maxX, b.minX - a.maxX));
      final dy = math.max(0, math.max(a.minY - b.maxY, b.minY - a.maxY));
      final gap = math.sqrt(dx * dx + dy * dy);
      if (gap >= 10) continue;
      final score = ratio + 1 / (1 + aspectDiff) + 1 / (1 + gap);
      if (score > bestScore) {
        bestScore = score;
        best = [a, b];
      }
    }
  }
  return best;
}

double _perimeterCoverage(
    List<(double, double)> rect, Uint8List wall, int w, int h) {
  var hit = 0, total = 0;
  for (var i = 0; i < rect.length; i++) {
    final a = rect[i], b = rect[(i + 1) % rect.length];
    final len = math.sqrt(_d2(a, b));
    final steps = math.max(1, len.round());
    for (var s = 0; s <= steps; s++) {
      final t = s / steps;
      final x = (a.$1 + (b.$1 - a.$1) * t).round();
      final y = (a.$2 + (b.$2 - a.$2) * t).round();
      total++;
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
  }
  return total == 0 ? 0 : hit / total;
}

double _bboxIoU(RegionQuad a, RegionQuad b) {
  final ix = math.max(0, math.min(a.maxX, b.maxX) - math.max(a.minX, b.minX));
  final iy = math.max(0, math.min(a.maxY, b.maxY) - math.max(a.minY, b.minY));
  final inter = ix * iy;
  final aa = (a.maxX - a.minX + 1) * (a.maxY - a.minY + 1);
  final ab = (b.maxX - b.minX + 1) * (b.maxY - b.minY + 1);
  return aa + ab - inter <= 0 ? 0 : inter / (aa + ab - inter);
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
  // 涓嶈兘鐢?minRect 鍋氬寘鍚繃婊わ細鎵嬬殑 minRect 浼氱洊浣忔瀛愶紝鎶婇棴鍚堢殑妫嬪瓙鍖哄煙璇垹銆?
  // 鍖哄煙鏈韩鏄簰涓嶇浉浜ょ殑杩為€氬煙锛岀洿鎺ヨ繑鍥炲叏閮ㄥ€欓€夛紝鐢遍厤瀵?OCR 鍐冲畾銆?
  return out;
}

Uint8List _close(Uint8List src, int w, int h, int radius) {
  var out = src;
  for (var i = 0; i < radius; i++) {
    out = _dilate(out, w, h);
  }
  for (var i = 0; i < radius; i++) {
    out = _erode3x3(out, w, h);
  }
  return out;
}

Uint8List _erode3x3(Uint8List src, int w, int h) {
  final dst = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var on = true;
      for (var dy = -1; dy <= 1 && on; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h || src[yy * w + xx] == 0) {
            on = false;
            break;
          }
        }
      }
      dst[y * w + x] = on ? 1 : 0;
    }
  }
  return dst;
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

double _quadArea(List<(double, double)> q) {
  if (q.length < 3) return 0;
  var s = 0.0;
  for (var i = 0; i < q.length; i++) {
    final j = (i + 1) % q.length;
    s += q[i].$1 * q[j].$2 - q[j].$1 * q[i].$2;
  }
  return s.abs() / 2;
}

double _d2((double, double) a, (double, double) b) {
  final dx = a.$1 - b.$1, dy = a.$2 - b.$2;
  return dx * dx + dy * dy;
}





