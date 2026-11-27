import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

class End {
  final int px, py;
  final double tx, ty;
  final int segId;
  End(this.px, this.py, this.tx, this.ty, this.segId);
}

class Reg {
  final List<int> comp;
  final List<(double, double)> rect;
  final double longSide, shortSide;
  Reg(this.comp, this.rect, this.longSide, this.shortSide);
}

List<Reg> _closed(Uint8List wall, int w, int h) {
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
    if (comp.length < 150) continue;
    final pts = <(double, double)>[for (final i in comp) ((i % w).toDouble(), (i ~/ w).toDouble())];
    final hull = _hull(pts);
    final rect = _minArea(hull);
    final ls = <double>[];
    for (var i = 0; i < 4; i++) {
      final a = rect[i], b = rect[(i + 1) % 4];
      ls.add(math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2)));
    }
    final lo = ls.reduce(math.min), hi = ls.reduce(math.max);
    regs.add(Reg(comp, rect, hi, lo));
  }
  regs.sort((a, b) => b.comp.length.compareTo(a.comp.length));
  return regs;
}

List<List<int>> _bridge(Uint8List wall, int w, int h) {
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
      for (final nb in nb8) { final xx = cx + nb.$1, yy = cy + nb.$2; if (!inB(xx, yy)) continue; final kk = yy * w + xx; if (wall[kk] != 0 && visited[kk] == 0) cands.add(kk); }
      if (cands.isEmpty) break;
      int b = cands.first; double bd2 = 1e9;
      for (final c in cands) { final d = maxDev(seg, start, c); if (d < bd2) { bd2 = d; b = c; } }
      if (bd2 > tol) { stk.add(b); break; }
      visited[b] = 1; seg.add(b); cur = b;
    }
    if (seg.length >= 10) segs.add(seg);
  }
  final ends = <End>[];
  for (var si = 0; si < segs.length; si++) {
    final s = segs[si]; final L = s.length;
    int a0 = s[0], a1 = s[math.min(5, L - 1)];
    double dx0 = ((a0 % w) - (a1 % w)).toDouble(), dy0 = ((a0 ~/ w) - (a1 ~/ w)).toDouble();
    final l0 = math.sqrt(dx0 * dx0 + dy0 * dy0);
    if (l0 > 1e-6) ends.add(End(a0 % w, a0 ~/ w, dx0 / l0, dy0 / l0, si));
    int b0 = s[L - 1], b1 = s[math.max(L - 6, 0)];
    double dx1 = ((b0 % w) - (b1 % w)).toDouble(), dy1 = ((b0 ~/ w) - (b1 ~/ w)).toDouble();
    final l1 = math.sqrt(dx1 * dx1 + dy1 * dy1);
    if (l1 > 1e-6) ends.add(End(b0 % w, b0 ~/ w, dx1 / l1, dy1 / l1, si));
  }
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
  final drawn = <List<int>>[];
  void drawLine(int ax, int ay, int bx, int by) {
    var x0 = ax, y0 = ay; final x1 = bx, y1 = by;
    final dx = (x1 - x0).abs(), dy = (y1 - y0).abs();
    final sx = x0 < x1 ? 1 : -1, sy = y0 < y1 ? 1 : -1;
    var err = dx - dy;
    final pix = <int>[];
    while (true) {
      if (inB(x0, y0)) { wall[y0 * w + x0] = 1; pix.add(y0 * w + x0); }
      if (x0 == x1 && y0 == y1) break;
      final e2 = 2 * err;
      if (e2 > -dy) { err -= dy; x0 += sx; }
      if (e2 < dx) { err += dx; y0 += sy; }
    }
    drawn.add(pix);
  }
  final done = <String>{};
  for (var i = 0; i < ends.length; i++) {
    for (var j = i + 1; j < ends.length; j++) {
      final a = ends[i], b = ends[j];
      if (a.segId == b.segId) continue;
      final dx = (b.px - a.px).toDouble(), dy = (b.py - a.py).toDouble();
      final L = math.sqrt(dx * dx + dy * dy);
      if (L < 0.5 || L > 10) continue;
      final cx2 = dx / L, cy2 = dy / L;
      final aToward = dot(a.tx, a.ty, cx2, cy2);
      final bToward = dot(b.tx, b.ty, cx2, cy2);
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
    }
  }
  return drawn;
}

void main() {
  test('bridged closed regions', () async {
    final dir = r'D:\junqi_referee\junqi_refereeimages';
    final jobs = [
      ['CAP2009698698196664344.jpg', 0.6, r'D:\junqi_referee\.superpowers\sdd\cap2009_bridged_regions.png'],
      ['CAP1252322357370569611.jpg', 0.45, r'D:\junqi_referee\.superpowers\sdd\cap1252_bridged_regions_045.png'],
      ['CAP1252322357370569611.jpg', 0.6, r'D:\junqi_referee\.superpowers\sdd\cap1252_bridged_regions_06.png'],
    ];
    for (final job in jobs) {
      final name = job[0] as String;
      final coef = job[1] as double;
      final outPath = job[2] as String;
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
      final n = w * h;
      final g = colorSobel(rgba, w, h);
      final thr = otsuGradThreshold(g);
      final wall = nonMaxSuppressAbs(g, thr * coef);
      final drawn = _bridge(wall, w, h);
      final regs = _closed(wall, w, h);
      print('$name coef=$coef  bridges=${drawn.length}  closedRegions=${regs.length}');
      for (final r in regs.take(6)) {
        var minX = w, minY = h, maxX = -1, maxY = -1;
        for (final i in r.comp) { final x = i % w, y = i ~/ w; if (x < minX) minX = x; if (x > maxX) maxX = x; if (y < minY) minY = y; if (y > maxY) maxY = y; }
        print('   region area=${r.comp.length} long=${r.longSide.toStringAsFixed(1)} short=${r.shortSide.toStringAsFixed(1)} bbox=($minX,$minY)-($maxX,$maxY)');
      }
      // draw
      final rec = ui.PictureRecorder();
      final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
      c.drawImage(img, ui.Offset.zero, ui.Paint());
      final pWall = ui.Paint()..color = ui.Color(0x4000E5FF)..style = ui.PaintingStyle.fill;
      for (var i = 0; i < n; i++) { if (wall[i] != 0) c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1, 1), pWall); }
      final cols = [0x66FF0000, 0x6600FF00, 0x660000FF, 0x66FF8800, 0x66FF00FF, 0x6600FFFF];
      for (var ri = 0; ri < regs.length; ri++) {
        final p = ui.Paint()..color = ui.Color(cols[ri % cols.length])..style = ui.PaintingStyle.fill;
        for (final i in regs[ri].comp) {
          c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1.5, 1.5), p);
        }
      }
      final pRed = ui.Paint()..color = ui.Color(0xFFFF0000)..style = ui.PaintingStyle.stroke..strokeWidth = 1.5;
      for (final pix in drawn) {
        for (final i in pix) {
          c.drawRect(ui.Rect.fromLTWH((i % w) - 0.5, (i ~/ w) - 0.5, 2, 2), pRed);
        }
      }
      final pic = rec.endRecording();
      final out = await pic.toImage(w, h);
      final obd = await out.toByteData(format: ui.ImageByteFormat.png);
      File(outPath).writeAsBytesSync(obd!.buffer.asUint8List());
      print('  saved $outPath');
    }
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}

List<(double, double)> _hull(List<(double, double)> pts) {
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

List<(double, double)> _minArea(List<(double, double)> hull) {
  if (hull.length < 3) return hull;
  var bestArea = double.infinity;
  var best = <(double, double)>[];
  for (var i = 0; i < hull.length; i++) {
    final a = hull[i], b = hull[(i + 1) % hull.length];
    final ang = math.atan2(b.$2 - a.$2, b.$1 - a.$1);
    final ca = math.cos(ang), sa = math.sin(ang);
    var mnx = double.infinity, mny = double.infinity, mxx = -double.infinity, mxy = -double.infinity;
    for (final pp in hull) {
      final x = pp.$1 * ca + pp.$2 * sa, y = -pp.$1 * sa + pp.$2 * ca;
      if (x < mnx) mnx = x; if (x > mxx) mxx = x; if (y < mny) mny = y; if (y > mxy) mxy = y;
    }
    final ar = (mxx - mnx) * (mxy - mny);
    if (ar < bestArea) {
      bestArea = ar;
      (double, double) back(double x, double y) => (x * ca - y * sa, x * sa + y * ca);
      best = [back(mnx, mny), back(mxx, mny), back(mxx, mxy), back(mnx, mxy)];
    }
  }
  return best;
}
