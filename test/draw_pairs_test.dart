import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

class Rg {
  final List<int> comp;
  final List<(double, double)> rect;
  final double long, short;
  Rg(this.comp, this.rect, this.long, this.short);
}

class PairRes {
  final Rg? a;
  final Rg? b;
  final List<(double, double)>? bRect;
  final String method;
  PairRes(this.a, this.b, this.bRect, this.method);
}

Uint8List _close(Uint8List src, int w, int h, int r) {
  var out = src;
  for (var it = 0; it < r; it++) {
    final d = Uint8List.fromList(out);
    for (var y = 0; y < h; y++) for (var x = 0; x < w; x++) {
      if (out[y * w + x] == 0) continue;
      for (var dy = -1; dy <= 1; dy++) for (var dx = -1; dx <= 1; dx++) {
        final xx = x + dx, yy = y + dy; if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue; d[yy * w + xx] = 1;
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
        final xx = x + dx, yy = y + dy; if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue; if (out[yy * w + xx] == 0) { keep = false; break; }
      }
      d[y * w + x] = keep ? 1 : 0;
    }
    out = d;
  }
  return out;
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
  var bestArea = double.infinity; var best = <(double, double)>[];
  for (var i = 0; i < hull.length; i++) {
    final a = hull[i], b = hull[(i + 1) % hull.length];
    final ang = math.atan2(b.$2 - a.$2, b.$1 - a.$1);
    final ca = math.cos(ang), sa = math.sin(ang);
    var mnx = double.infinity, mny = double.infinity, mxx = -double.infinity, mxy = -double.infinity;
    for (final pp in hull) { final x = pp.$1 * ca + pp.$2 * sa, y = -pp.$1 * sa + pp.$2 * ca; if (x < mnx) mnx = x; if (x > mxx) mxx = x; if (y < mny) mny = y; if (y > mxy) mxy = y; }
    final ar = (mxx - mnx) * (mxy - mny);
    if (ar < bestArea) { bestArea = ar; (double, double) back(double x, double y) => (x * ca - y * sa, x * sa + y * ca); best = [back(mnx, mny), back(mxx, mny), back(mxx, mxy), back(mnx, mxy)]; }
  }
  return best;
}

double _cov(List<(double, double)> rect, Uint8List wall, int w, int h) {
  bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
  var hit = 0, tot = 0;
  for (var e = 0; e < 4; e++) {
    final a = rect[e], b = rect[(e + 1) % 4];
    final sl = math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2));
    final steps = math.max(2, (sl / 2).round());
    for (var s = 0; s <= steps; s++) {
      final t = s / steps; final px = a.$1 + (b.$1 - a.$1) * t, py = a.$2 + (b.$2 - a.$2) * t; tot++;
      var hh = false;
      for (var dy = -2; dy <= 2 && !hh; dy++) for (var dx = -2; dx <= 2; dx++) { final xx = (px + dx).round(), yy = (py + dy).round(); if (!inB(xx, yy)) continue; if (wall[yy * w + xx] != 0) { hh = true; break; } }
      if (hh) hit++;
    }
  }
  return tot == 0 ? 0 : hit / tot;
}

List<Rg> _cands(Uint8List wall, int w, int h) {
  final n = w * h;
  final label = Int32List(n)..fillRange(0, n, -1);
  final out = <Rg>[];
  bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
  const d4 = [(-1, 0), (1, 0), (0, -1), (0, 1)];
  for (var s = 0; s < n; s++) {
    if (wall[s] != 0 || label[s] != -1) continue;
    final id = out.length; final q = <int>[s]; label[s] = id; final c = <int>[]; var qh = 0;
    while (qh < q.length) {
      final idx = q[qh++]; c.add(idx); final x = idx % w, y = idx ~/ w;
      for (final d in d4) { final xx = x + d.$1, yy = y + d.$2; if (!inB(xx, yy)) continue; final ni = yy * w + xx; if (wall[ni] == 0 && label[ni] == -1) { label[ni] = id; q.add(ni); } }
    }
    if (c.length < 1500 || c.length > 12000) continue;
    final pts = <(double, double)>[for (final i in c) ((i % w).toDouble(), (i ~/ w).toDouble())];
    final rect = _minArea(_hull(pts));
    final ls = <double>[];
    for (var i = 0; i < 4; i++) { final a = rect[i], b = rect[(i + 1) % 4]; ls.add(math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2))); }
    final lo = ls.reduce(math.min), hi = ls.reduce(math.max);
    if (lo < 20) continue;
    out.add(Rg(c, rect, hi, lo));
  }
  out.sort((a, b) => b.comp.length.compareTo(a.comp.length));
  return out;
}

PairRes? _solve(Uint8List wall, Uint8List base, int w, int h) {
  final ps = _cands(wall, w, h);
  for (var i = 0; i < ps.length; i++) for (var j = i + 1; j < ps.length; j++) {
    final lr = math.min(ps[i].long, ps[j].long) / math.max(ps[i].long, ps[j].long);
    final sr = math.min(ps[i].short, ps[j].short) / math.max(ps[i].short, ps[j].short);
    if (lr < 0.78 || sr < 0.78) continue;
    final ax0 = ps[i].rect.map((p) => p.$1).reduce(math.min), ax1 = ps[i].rect.map((p) => p.$1).reduce(math.max);
    final ay0 = ps[i].rect.map((p) => p.$2).reduce(math.min), ay1 = ps[i].rect.map((p) => p.$2).reduce(math.max);
    final bx0 = ps[j].rect.map((p) => p.$1).reduce(math.min), bx1 = ps[j].rect.map((p) => p.$1).reduce(math.max);
    final by0 = ps[j].rect.map((p) => p.$2).reduce(math.min), by1 = ps[j].rect.map((p) => p.$2).reduce(math.max);
    final gap = math.sqrt(math.pow(math.max(0, math.max(ax0 - bx1, bx0 - ax1)), 2) + math.pow(math.max(0, math.max(ay0 - by1, by0 - ay1)), 2));
    if (gap > 45) continue;
    return PairRes(ps[i], ps[j], null, 'I');
  }
  if (ps.isEmpty) return null;
  final f = ps.first;
  final ls = <double>[];
  for (var i = 0; i < 4; i++) { final a = f.rect[i], b = f.rect[(i + 1) % 4]; ls.add(math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2))); }
  final shortLen = ls.reduce(math.min);
  final longSides = (ls[0] + ls[2]) >= (ls[1] + ls[3]) ? [0, 2] : [1, 3];
  double bestCov = -1; List<(double, double)>? bestR;
  for (final si in longSides) {
    final a = f.rect[si], b = f.rect[(si + 1) % 4];
    final dx = b.$1 - a.$1, dy = b.$2 - a.$2; final len = math.sqrt(dx * dx + dy * dy);
    final nx = -dy / len, ny = dx / len;
    for (final sgn in [1.0, -1.0]) {
      final tx = nx * sgn * shortLen, ty = ny * sgn * shortLen;
      final tr = [for (final p in f.rect) (p.$1 + tx, p.$2 + ty)];
      final cov = _cov(tr, base, w, h);
      if (cov > bestCov) { bestCov = cov; bestR = tr; }
    }
  }
  if (bestCov >= 0.5) return PairRes(f, null, bestR, 'T');
  return null;
}

Future<(int, int, int, List<String>)> _runSet(List<File> files, String tag) async {
  var ci = 0, ct = 0, cf = 0;
  final fails = <String>[];
  final outDir = Directory(r'D:\junqi_referee\.superpowers\sdd\algo_pairs');
  outDir.createSync(recursive: true);
  for (final f in files) {
    final bytes = await f.readAsBytes();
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
    PairRes? res; Uint8List? usedBase; Uint8List? usedWall;
    for (final coef in [0.6, 0.5]) {
      if (res != null) break;
      final base = nonMaxSuppressAbs(g, thr * coef);
      for (var r = 1; r <= 2; r++) {
        final wall = _close(base, w, h, r);
        final s = _solve(wall, base, w, h);
        if (s != null) { res = s; usedBase = base; usedWall = wall; break; }
      }
    }
    final name = f.uri.pathSegments.last;
    if (res == null) { cf++; fails.add(name); }
    else if (res.method == 'I') { ci++; } else { ct++; }
    print('[$tag] $name -> ${res?.method ?? "F"}');
    if (res != null) {
      final rec = ui.PictureRecorder();
      final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
      c.drawImage(img, ui.Offset.zero, ui.Paint());
      final pWall = ui.Paint()..color = ui.Color(0x3000E5FF)..style = ui.PaintingStyle.fill;
      for (var i = 0; i < n; i++) { if (usedBase![i] != 0) c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1, 1), pWall); }
      void fillComp(Rg r, int color) {
        final p = ui.Paint()..color = ui.Color(color)..style = ui.PaintingStyle.fill;
        for (final idx in r.comp) { c.drawRect(ui.Rect.fromLTWH((idx % w).toDouble(), (idx ~/ w).toDouble(), 1.4, 1.4), p); }
      }
      void dr(List<(double, double)> r, int color, double sw) {
        final pr = ui.Paint()..color = ui.Color(color)..style = ui.PaintingStyle.stroke..strokeWidth = sw;
        for (var e = 0; e < 4; e++) { final a = r[e], b = r[(e + 1) % 4]; c.drawLine(ui.Offset(a.$1, a.$2), ui.Offset(b.$1, b.$2), pr); }
      }
      fillComp(res.a!, 0xFF0000FF); dr(res.a!.rect, 0xFF0000FF, 2.5);
      if (res.b != null) { fillComp(res.b!, 0xFFFF0000); dr(res.b!.rect, 0xFFFF0000, 2.5); }
      if (res.bRect != null) { dr(res.bRect!, 0xFFFF0000, 2.5); }
      final pic = rec.endRecording();
      final out = await pic.toImage(w, h);
      final obd = await out.toByteData(format: ui.ImageByteFormat.png);
      File('${outDir.path}\\${tag}_${name}.png').writeAsBytesSync(obd!.buffer.asUint8List());
    }
  }
  return (ci, ct, cf, fails);
}

void main() {
  test('draw pairs + real18', () async {
    final root = Directory(r'D:\junqi_referee\junqi_refereeimages');
    final cap = root.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jpg') && f.path.contains('CAP')).toList()..sort((a, b) => a.path.compareTo(b.path));
    final caps = cap.take(51).toList();
    final real = root.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jpg') && f.path.contains('real_20261102') && f.uri.pathSegments.last.contains('photo')).toList()..sort((a, b) => a.path.compareTo(b.path));
    final (ci1, ct1, cf1, fail1) = await _runSet(caps, 'CAP');
    print('=== CAP51: I=$ci1 T=$ct1 F=$cf1 fails=${fail1.join(",")}');
    print('=== REAL18 count=${real.length}');
    final (ci2, ct2, cf2, fail2) = await _runSet(real, 'REAL');
    print('=== REAL18: I=$ci2 T=$ct2 F=$cf2 fails=${fail2.join(",")}');
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 40)));
}
