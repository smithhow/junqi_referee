import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

class Reg {
  final List<(double, double)> rect;
  final double longSide, shortSide;
  final int area;
  final int minX, minY, maxX, maxY;
  Reg(this.rect, this.longSide, this.shortSide, this.area, this.minX, this.minY, this.maxX, this.maxY);
  double get aspect => shortSide <= 0 ? 999 : longSide / shortSide;
}

class End {
  final int px, py;
  final double tx, ty;
  final int segId;
  End(this.px, this.py, this.tx, this.ty, this.segId);
}

(Uint8List, List<Reg>) _closedRegions(Uint8List wall, int w, int h, {int minArea = 150}) {
  final n = w * h;
  final outside = Uint8List(n);
  final q = <int>[];
  for (var x = 0; x < w; x++) {
    if (wall[x] == 0 && outside[x] == 0) { outside[x] = 1; q.add(x); }
    final bi = (h - 1) * w + x;
    if (wall[bi] == 0 && outside[bi] == 0) { outside[bi] = 1; q.add(bi); }
  }
  for (var y = 0; y < h; y++) {
    if (wall[y * w] == 0 && outside[y * w] == 0) { outside[y * w] = 1; q.add(y * w); }
    final ri = y * w + (w - 1);
    if (wall[ri] == 0 && outside[ri] == 0) { outside[ri] = 1; q.add(ri); }
  }
  var qh = 0;
  const d4 = [(-1, 0), (1, 0), (0, -1), (0, 1)];
  while (qh < q.length) {
    final idx = q[qh++];
    final x = idx % w, y = idx ~/ w;
    for (final d in d4) {
      final xx = x + d.$1, yy = y + d.$2;
      if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
      final ni = yy * w + xx;
      if (wall[ni] == 0 && outside[ni] == 0) { outside[ni] = 1; q.add(ni); }
    }
  }
  final seen = Uint8List(n);
  final regs = <Reg>[];
  for (var s = 0; s < n; s++) {
    if (wall[s] != 0 || outside[s] != 0 || seen[s] != 0) continue;
    final comp = <int>[];
    final qq = <int>[s];
    seen[s] = 1;
    var qqh = 0;
    while (qqh < qq.length) {
      final idx = qq[qqh++];
      comp.add(idx);
      final x = idx % w, y = idx ~/ w;
      for (final d in d4) {
        final xx = x + d.$1, yy = y + d.$2;
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        final ni = yy * w + xx;
        if (wall[ni] == 0 && outside[ni] == 0 && seen[ni] == 0) { seen[ni] = 1; qq.add(ni); }
      }
    }
    if (comp.length < minArea) continue;
    final pts = <(double, double)>[for (final i in comp) ((i % w).toDouble(), (i ~/ w).toDouble())];
    final hull = _convexHull(pts);
    final rect = _minAreaRect(hull);
    if (rect.length != 4) continue;
    final ls = <double>[];
    for (var i = 0; i < 4; i++) {
      final a = rect[i], b = rect[(i + 1) % 4];
      ls.add(math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2)));
    }
    final lo = ls.reduce(math.min), hi = ls.reduce(math.max);
    var minX = w, minY = h, maxX = -1, maxY = -1;
    for (final i in comp) {
      final x = i % w, y = i ~/ w;
      if (x < minX) minX = x; if (x > maxX) maxX = x;
      if (y < minY) minY = y; if (y > maxY) maxY = y;
    }
    regs.add(Reg(rect, hi, lo, comp.length, minX, minY, maxX, maxY));
  }
  regs.sort((a, b) => b.area.compareTo(a.area));
  return (outside, regs);
}

(List<Reg>, String)? _pairRegions(List<Reg> regs) {
  List<Reg>? best;
  double bestScore = -1;
  for (var i = 0; i < regs.length; i++) {
    for (var j = i + 1; j < regs.length; j++) {
      final a = regs[i], b = regs[j];
      final lr = math.min(a.longSide, b.longSide) / math.max(a.longSide, b.longSide);
      final sr = math.min(a.shortSide, b.shortSide) / math.max(a.shortSide, b.shortSide);
      if (lr < 0.8 || sr < 0.8) continue;
      final dx = math.max(0, math.max(a.minX - b.maxX, b.minX - a.maxX)).toDouble();
      final dy = math.max(0, math.max(a.minY - b.maxY, b.minY - a.maxY)).toDouble();
      final gap = math.sqrt(dx * dx + dy * dy);
      if (gap > 30) continue;
      final score = (a.area + b.area) + (lr + sr) * 1000 - gap;
      if (score > bestScore) { bestScore = score; best = [a, b]; }
    }
  }
  if (best == null) return null;
  return (best, 'long ${best[0].longSide.toStringAsFixed(1)}/${best[1].longSide.toStringAsFixed(1)} short ${best[0].shortSide.toStringAsFixed(1)}/${best[1].shortSide.toStringAsFixed(1)}');
}

List<End> _segEnds(Uint8List wall, int w, int h) {
  final n = w * h;
  final nb8 = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)];
  bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
  const tol = 2.0;
  double maxDev(List<int> seg, int start, int cand) {
    final sx = start % w, sy = start ~/ w;
    final cx = cand % w, cy = cand ~/ w;
    final dx = (cx - sx).toDouble(), dy = (cy - sy).toDouble();
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-6) return 0;
    final nx = -dy / len, ny = dx / len;
    var m = 0.0;
    for (final i in seg) { final x = i % w, y = i ~/ w; final d = ((x - sx) * nx + (y - sy) * ny).abs(); if (d > m) m = d; }
    return m;
  }
  final visited = Uint8List(n);
  final stk = <int>[];
  for (var i = 0; i < n; i++) { if (wall[i] != 0) stk.add(i); }
  final segs = <List<int>>[];
  while (stk.isNotEmpty) {
    final start = stk.removeLast();
    if (visited[start] != 0) continue;
    final seg = <int>[start];
    visited[start] = 1;
    var cur = start;
    while (true) {
      final cx = cur % w, cy = cur ~/ w;
      final cands = <int>[];
      for (final nb in nb8) {
        final xx = cx + nb.$1, yy = cy + nb.$2;
        if (!inB(xx, yy)) continue;
        final kk = yy * w + xx;
        if (wall[kk] != 0 && visited[kk] == 0) cands.add(kk);
      }
      if (cands.isEmpty) break;
      int b = cands.first; double bd = 1e9;
      for (final c in cands) { final d = maxDev(seg, start, c); if (d < bd) { bd = d; b = c; } }
      if (bd > tol) { stk.add(b); break; }
      visited[b] = 1; seg.add(b); cur = b;
    }
    if (seg.length >= 10) segs.add(seg);
  }
  final ends = <End>[];
  for (var si = 0; si < segs.length; si++) {
    final s = segs[si];
    final L = s.length;
    int a0 = s[0], a1 = s[math.min(5, L - 1)];
    double dx0 = ((a0 % w) - (a1 % w)).toDouble(), dy0 = ((a0 ~/ w) - (a1 ~/ w)).toDouble();
    final l0 = math.sqrt(dx0 * dx0 + dy0 * dy0);
    if (l0 > 1e-6) ends.add(End(a0 % w, a0 ~/ w, dx0 / l0, dy0 / l0, si));
    int b0 = s[L - 1], b1 = s[math.max(L - 6, 0)];
    double dx1 = ((b0 % w) - (b1 % w)).toDouble(), dy1 = ((b0 ~/ w) - (b1 ~/ w)).toDouble();
    final l1 = math.sqrt(dx1 * dx1 + dy1 * dy1);
    if (l1 > 1e-6) ends.add(End(b0 % w, b0 ~/ w, dx1 / l1, dy1 / l1, si));
  }
  return ends;
}

int _bridge(Uint8List wall, int w, int h) {
  final ends = _segEnds(wall, w, h);
  bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
  double dot(double ax, double ay, double bx, double by) => ax * bx + ay * by;
  bool gapEmpty(int ax, int ay, int bx, int by) {
    final dx = bx - ax, dy = by - ay;
    final L = math.sqrt((dx * dx + dy * dy).toDouble());
    if (L < 1e-6) return false;
    final steps = math.max(2, L.round());
    for (var i = 1; i < steps; i++) {
      final t = i / steps;
      final px = (ax + dx * t).round(), py = (ay + dy * t).round();
      if (!inB(px, py)) continue;
      if (wall[py * w + px] != 0) return false;
    }
    return true;
  }
  void drawLine(int ax, int ay, int bx, int by) {
    var x0 = ax, y0 = ay; final x1 = bx, y1 = by;
    final dx = (x1 - x0).abs(), dy = (y1 - y0).abs();
    final sx = x0 < x1 ? 1 : -1, sy = y0 < y1 ? 1 : -1;
    var err = dx - dy;
    while (true) {
      if (inB(x0, y0)) wall[y0 * w + x0] = 1;
      if (x0 == x1 && y0 == y1) break;
      final e2 = 2 * err;
      if (e2 > -dy) { err -= dy; x0 += sx; }
      if (e2 < dx) { err += dx; y0 += sy; }
    }
  }
  var bridges = 0;
  final done = <String>{};
  for (var i = 0; i < ends.length; i++) {
    for (var j = i + 1; j < ends.length; j++) {
      final a = ends[i], b = ends[j];
      if (a.segId == b.segId) continue;
      final dx = (b.px - a.px).toDouble(), dy = (b.py - a.py).toDouble();
      final L = math.sqrt(dx * dx + dy * dy);
      if (L < 0.5 || L > 10) continue;
      final cx = dx / L, cy = dy / L;
      final aToward = dot(a.tx, a.ty, cx, cy);
      final bToward = dot(b.tx, b.ty, cx, cy);
      final tOpp = dot(a.tx, a.ty, b.tx, b.ty);
      final isA = aToward > 0.8 && bToward < -0.8 && tOpp < -0.8 && L <= 7;
      final tPerp = dot(a.tx, a.ty, b.tx, b.ty);
      final isB = tPerp.abs() < 0.35 && L <= 8;
      if (!(isA || isB)) continue;
      if (!gapEmpty(a.px, a.py, b.px, b.py)) continue;
      final key = '${(a.px + b.px) ~/ 4}_${(a.py + b.py) ~/ 4}';
      if (done.contains(key)) continue;
      done.add(key);
      drawLine(a.px, a.py, b.px, b.py);
      bridges++;
    }
  }
  return bridges;
}

void main() {
  test('workflow 5-step', () async {
    final dir = r'D:\junqi_referee\junqi_refereeimages';
    for (final name in ['CAP6458720671445576297.jpg', 'CAP2009698698196664344.jpg', 'CAP1252322357370569611.jpg']) {
      final bytes = await File('$dir\\$name').readAsBytes();
      final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
      final ow = f0.image.width, oh = f0.image.height;
      const target = 480;
      final k = target / (ow > oh ? ow : oh);
      final w = (ow * k).round(), h = (oh * k).round();
      final fr = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
      final img = fr.image;
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rgba = bd!.buffer.asUint8List();
      print('===== $name');
      for (final coef in [0.45, 0.6]) {
        var wall = nonMaxSuppressAbs(colorSobel(rgba, w, h), otsuGradThreshold(colorSobel(rgba, w, h)) * coef);
        final (_, r1) = _closedRegions(wall, w, h);
        final p1 = _pairRegions(r1);
        print('  coef=$coef step1-2: regions=${r1.length} pair=${p1 == null ? "NONE" : p1.$2}');
        if (p1 != null) continue;
        final wallB = Uint8List.fromList(wall);
        final nb = _bridge(wallB, w, h);
        final (_, r2) = _closedRegions(wallB, w, h);
        final p2 = _pairRegions(r2);
        print('  step3 bridges=$nb  step4 regions=${r2.length} step5 pair=${p2 == null ? "NONE" : p2.$2}');
        for (final r in r2.take(6)) {
          print('    region area=${r.area} long=${r.longSide.toStringAsFixed(1)} short=${r.shortSide.toStringAsFixed(1)} bbox=(${r.minX},${r.minY})-(${r.maxX},${r.maxY})');
        }
      }
    }
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}

List<(double, double)> _convexHull(List<(double, double)> pts) {
  final p = [...pts]..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  if (p.length < 3) return p;
  double cross((double, double) o, (double, double) a, (double, double) b) =>
      (a.$1 - o.$1) * (b.$2 - o.$2) - (a.$2 - o.$2) * (b.$1 - o.$1);
  final lo = <(double, double)>[];
  for (final q in p) { while (lo.length >= 2 && cross(lo[lo.length - 2], lo.last, q) <= 0) { lo.removeLast(); } lo.add(q); }
  final hi = <(double, double)>[];
  for (final q in p.reversed) { while (hi.length >= 2 && cross(hi[hi.length - 2], hi.last, q) <= 0) { hi.removeLast(); } hi.add(q); }
  lo.removeLast(); hi.removeLast();
  return [...lo, ...hi];
}

List<(double, double)> _minAreaRect(List<(double, double)> hull) {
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
      if (x < minX) minX = x; if (x > maxX) maxX = x;
      if (y < minY) minY = y; if (y > maxY) maxY = y;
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
