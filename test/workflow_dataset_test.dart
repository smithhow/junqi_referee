import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

List<List<int>> _regions(Uint8List wall, int w, int h) {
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
  final out = <List<int>>[];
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
    if (comp.length >= 150) out.add(comp);
  }
  return out;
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

class RR {
  double long, short;
  int area, minX, minY, maxX, maxY;
  RR(this.long, this.short, this.area, this.minX, this.minY, this.maxX, this.maxY);
}

List<RR> _regInfos(List<List<int>> regs, int w, int h) {
  final out = <RR>[];
  for (final comp in regs) {
    final pts = <(double, double)>[for (final i in comp) ((i % w).toDouble(), (i ~/ w).toDouble())];
    final rect = _minArea(_hull(pts));
    final ls = <double>[];
    for (var i = 0; i < 4; i++) {
      final a = rect[i], b = rect[(i + 1) % 4];
      ls.add(math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2)));
    }
    final lo = ls.reduce(math.min), hi = ls.reduce(math.max);
    var minX = w, minY = h, maxX = -1, maxY = -1;
    for (final i in comp) { final x = i % w, y = i ~/ w; if (x < minX) minX = x; if (x > maxX) maxX = x; if (y < minY) minY = y; if (y > maxY) maxY = y; }
    out.add(RR(hi, lo, comp.length, minX, minY, maxX, maxY));
  }
  out.sort((a, b) => b.area.compareTo(a.area));
  return out;
}

bool _pair(List<RR> regs) {
  for (var i = 0; i < regs.length; i++) {
    for (var j = i + 1; j < regs.length; j++) {
      final a = regs[i], b = regs[j];
      final lr = math.min(a.long, b.long) / math.max(a.long, b.long);
      final sr = math.min(a.short, b.short) / math.max(a.short, b.short);
      if (lr < 0.8 || sr < 0.8) continue;
      final dx = math.max(0, math.max(a.minX - b.maxX, b.minX - a.maxX)).toDouble();
      final dy = math.max(0, math.max(a.minY - b.maxY, b.minY - a.maxY)).toDouble();
      final gap = math.sqrt(dx * dx + dy * dy);
      if (gap > 30) continue;
      return true;
    }
  }
  return false;
}

void main() {
  test('dataset workflow', () async {
    final dir = Directory(r'D:\junqi_referee\junqi_refereeimages');
    final files = dir.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jpg') && f.path.contains('CAP')).toList()..sort((a, b) => a.path.compareTo(b.path));
    final samples = files.take(51).toList();
    var ok = 0;
    final fails = <String>[];
    for (final f in samples) {
      final bytes = await f.readAsBytes();
      final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
      final ow = f0.image.width, oh = f0.image.height;
      const target = 480;
      final k = target / (ow > oh ? ow : oh);
      final w = (ow * k).round(), h = (oh * k).round();
      final fr = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
      final bd = await fr.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rgba = bd!.buffer.asUint8List();
      final g = colorSobel(rgba, w, h);
      final thr = otsuGradThreshold(g);
      var paired = false;
      var usedR = -1;
      for (final coef in [0.45, 0.6]) {
        if (paired) break;
        final base = nonMaxSuppressAbs(g, thr * coef);
        for (var r = 0; r <= 2; r++) {
          final wall = r == 0 ? base : _close(base, w, h, r);
          final regs = _regInfos(_regions(wall, w, h), w, h);
          if (_pair(regs)) { paired = true; usedR = r; break; }
        }
      }
      if (paired) { ok++; } else { fails.add(f.uri.pathSegments.last); }
    }
    print('DATASET(close r=0..2 @0.45/0.6): paired=$ok / ${samples.length}');
    print('fails(${fails.length}): ${fails.join(", ")}');
    expect(ok, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 30)));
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
