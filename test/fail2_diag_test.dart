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

class Rg {
  final List<int> comp;
  final List<(double, double)> rect;
  final double long, short;
  final int minX, minY, maxX, maxY;
  Rg(this.comp, this.rect, this.long, this.short, this.minX, this.minY, this.maxX, this.maxY);
}

Uint8List _close(Uint8List src, int w, int h, int r) {
  var out = src;
  for (var it = 0; it < r; it++) {
    final d = Uint8List.fromList(out);
    for (var y = 0; y < h; y++) for (var x = 0; x < w; x++) {
      if (out[y * w + x] == 0) continue;
      for (var dy = -1; dy <= 1; dy++) for (var dx = -1; dx <= 1; dx++) {
        final xx = x + dx, yy = y + dy;
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        d[yy * w + xx] = 1;
      }
    }
    out = d;
  }
  for (var it = 0; it < r; it++) {
    final d = Uint8List.fromList(out);
    for (var y = 0; y < h; y++) for (var x = 0; x < w; x++) {
      if (out[y * w + x] == 0) continue;
      var keep = true;
      for (var dy = -1; dy <= 1 && keep; dy++) for (var dx = -1; dx <= 1; dx++) {
        final xx = x + dx, yy = y + dy;
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        if (out[yy * w + xx] == 0) { keep = false; break; }
      }
      d[y * w + x] = keep ? 1 : 0;
    }
    out = d;
  }
  return out;
}

List<Rg> _pieces(Uint8List wall, int w, int h) {
  final n = w * h;
  final label = Int32List(n)..fillRange(0, n, -1);
  final out = <Rg>[];
  bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
  const d4 = [(-1, 0), (1, 0), (0, -1), (0, 1)];
  for (var s = 0; s < n; s++) {
    if (wall[s] != 0 || label[s] != -1) continue;
    final id = out.length;
    final q = <int>[s]; label[s] = id; final cells = <int>[]; var qh = 0;
    while (qh < q.length) {
      final idx = q[qh++]; cells.add(idx);
      final x = idx % w, y = idx ~/ w;
      for (final d in d4) {
        final xx = x + d.$1, yy = y + d.$2;
        if (!inB(xx, yy)) continue;
        final ni = yy * w + xx;
        if (wall[ni] == 0 && label[ni] == -1) { label[ni] = id; q.add(ni); }
      }
    }
    if (cells.length < 1500 || cells.length > 12000) continue;
    final pts = <(double, double)>[for (final i in cells) ((i % w).toDouble(), (i ~/ w).toDouble())];
    final rect = _minArea(_hull(pts));
    final ls = <double>[];
    for (var i = 0; i < 4; i++) { final a = rect[i], b = rect[(i + 1) % 4]; ls.add(math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2))); }
    final lo = ls.reduce(math.min), hi = ls.reduce(math.max);
    var minX = w, minY = h, maxX = -1, maxY = -1;
    for (final i in cells) { final x = i % w, y = i ~/ w; if (x < minX) minX = x; if (x > maxX) maxX = x; if (y < minY) minY = y; if (y > maxY) maxY = y; }
    out.add(Rg(cells, rect, hi, lo, minX, minY, maxX, maxY));
  }
  out.sort((a, b) => b.comp.length.compareTo(a.comp.length));
  return out;
}

List<(double, double)> _bridgeMarks(Uint8List wall, int w, int h) {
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
    final seg = <int>[start]; visited[start] = 1; var cur = start;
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
    final dx = bx - ax, dy = by - ay; final L = math.sqrt((dx * dx + dy * dy).toDouble());
    if (L < 1e-6) return false;
    final steps = math.max(2, L.round());
    for (var i = 1; i < steps; i++) { final t = i / steps; final px = (ax + dx * t).round(), py = (ay + dy * t).round(); if (!inB(px, py)) continue; if (wall[py * w + px] != 0) return false; }
    return true;
  }
  final marks = <(double, double)>[];
  for (var i = 0; i < ends.length; i++) {
    for (var j = i + 1; j < ends.length; j++) {
      final a = ends[i], b = ends[j];
      if (a.segId == b.segId) continue;
      final dx = (b.px - a.px).toDouble(), dy = (b.py - a.py).toDouble();
      final L = math.sqrt(dx * dx + dy * dy);
      if (L < 0.5 || L > 10) continue;
      final cx2 = dx / L, cy2 = dy / L;
      final isA = dot(a.tx, a.ty, cx2, cy2) > 0.8 && dot(b.tx, b.ty, cx2, cy2) < -0.8 && dot(a.tx, a.ty, b.tx, b.ty) < -0.8 && L <= 7;
      final isB = dot(a.tx, a.ty, b.tx, b.ty).abs() < 0.35 && L <= 8;
      if (!(isA || isB)) continue;
      if (!gapEmpty(a.px, a.py, b.px, b.py)) continue;
      marks.add(((a.px + b.px) / 2.0, (a.py + b.py) / 2.0));
    }
  }
  final uniq = <(double, double)>[];
  for (final m in marks) {
    var d = false;
    for (final u in uniq) { if ((m.$1 - u.$1).abs() < 4 && (m.$2 - u.$2).abs() < 4) { d = true; break; } }
    if (!d) uniq.add(m);
  }
  return uniq;
}

void main() {
  test('fail2 diag', () async {
    final jobs = {
      'CAP3361133912818978334.jpg': 'cap3361',
      'CAP9153206585857287287.jpg': 'cap9153',
    };
    for (final job in jobs.entries) {
      final bytes = await File('D:\\junqi_referee\\junqi_refereeimages\\${job.key}').readAsBytes();
      final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
      final ow = f0.image.width, oh = f0.image.height;
      const target = 480;
      final k = target / (ow > oh ? ow : oh);
      final w = (ow * k).round(), h = (oh * k).round();
      final fr = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
      final img = fr.image;
      final bd = await fr.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rgba = bd!.buffer.asUint8List();
      final n = w * h;
      final g = colorSobel(rgba, w, h);
      final thr = otsuGradThreshold(g);
      for (final coef in [0.6, 0.45]) {
        final base = nonMaxSuppressAbs(g, thr * coef);
        final marks = _bridgeMarks(base, w, h);
        final wall = _close(base, w, h, 1);
        final pcs = _pieces(wall, w, h);
        print('${job.key} coef=$coef marks=${marks.length} pieceCandidates=${pcs.length}');
        for (var i = 0; i < pcs.length; i++) {
          print('   PC$i area=${pcs[i].comp.length} long=${pcs[i].long.toStringAsFixed(1)} short=${pcs[i].short.toStringAsFixed(1)} bbox=(${pcs[i].minX},${pcs[i].minY})-(${pcs[i].maxX},${pcs[i].maxY})');
        }
        for (var i = 0; i < pcs.length; i++) for (var j = i + 1; j < pcs.length; j++) {
          final a = pcs[i], b = pcs[j];
          final lr = math.min(a.long, b.long) / math.max(a.long, b.long);
          final sr = math.min(a.short, b.short) / math.max(a.short, b.short);
          print('   pair PC$i-PC$j lr=${lr.toStringAsFixed(2)} sr=${sr.toStringAsFixed(2)} ${(lr >= 0.78 && sr >= 0.78) ? "MATCH" : ""}');
        }
        // draw
        final rec = ui.PictureRecorder();
        final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
        c.drawImage(img, ui.Offset.zero, ui.Paint());
        final pWall = ui.Paint()..color = ui.Color(0x4000E5FF)..style = ui.PaintingStyle.fill;
        for (var i = 0; i < n; i++) { if (base[i] != 0) c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1, 1), pWall); }
        final cols = [0x66FF0000, 0x6600FF00, 0x660000FF, 0x66FF8800];
        for (var i = 0; i < pcs.length; i++) {
          final p = ui.Paint()..color = ui.Color(cols[i % cols.length])..style = ui.PaintingStyle.fill;
          for (final idx in pcs[i].comp) { c.drawRect(ui.Rect.fromLTWH((idx % w).toDouble(), (idx ~/ w).toDouble(), 1.5, 1.5), p); }
          final pr = ui.Paint()..color = ui.Color(cols[i % cols.length] | 0xFF000000)..style = ui.PaintingStyle.stroke..strokeWidth = 2;
          final rect = pcs[i].rect;
          for (var e = 0; e < 4; e++) { final a = rect[e], b = rect[(e + 1) % 4]; c.drawLine(ui.Offset(a.$1, a.$2), ui.Offset(b.$1, b.$2), pr); }
        }
        final pRed = ui.Paint()..color = ui.Color(0xFFFF0000)..style = ui.PaintingStyle.stroke..strokeWidth = 2;
        for (final m in marks) { c.drawCircle(ui.Offset(m.$1, m.$2), 6, pRed); }
        final pic = rec.endRecording();
        final out = await pic.toImage(w, h);
        final obd = await out.toByteData(format: ui.ImageByteFormat.png);
        final coefTag = coef.toString().replaceAll('.', '');
        File('D:\\junqi_referee\\.superpowers\\sdd\\${job.value}_${coefTag}.png').writeAsBytesSync(obd!.buffer.asUint8List());
        print('   saved ${job.value}_${coefTag}.png');
      }
    }
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 6)));
}

List<(double, double)> _hull(List<(double, double)> pts) {
  final p = [...pts]..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  if (p.length < 3) return p;
  double cross((double, double) o, (double, double) a, (double, double) b) => (a.$1 - o.$1) * (b.$2 - o.$2) - (a.$2 - o.$2) * (b.$1 - o.$1);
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
    for (final pp in hull) { final x = pp.$1 * ca + pp.$2 * sa, y = -pp.$1 * sa + pp.$2 * ca; if (x < mnx) mnx = x; if (x > mxx) mxx = x; if (y < mny) mny = y; if (y > mxy) mxy = y; }
    final ar = (mxx - mnx) * (mxy - mny);
    if (ar < bestArea) {
      bestArea = ar;
      (double, double) back(double x, double y) => (x * ca - y * sa, x * sa + y * ca);
      best = [back(mnx, mny), back(mxx, mny), back(mxx, mxy), back(mnx, mxy)];
    }
  }
  return best;
}
