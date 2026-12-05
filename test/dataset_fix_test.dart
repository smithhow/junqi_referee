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

List<Rg> _pieces(Uint8List wall, int w, int h, {int amin = 1500, int amax = 12000}) {
  final n = w * h;
  final label = Int32List(n)..fillRange(0, n, -1);
  final out = <Rg>[];
  bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
  const d4 = [(-1, 0), (1, 0), (0, -1), (0, 1)];
  for (var s = 0; s < n; s++) {
    if (wall[s] != 0 || label[s] != -1) continue;
    final id = out.length;
    final q = <int>[s];
    label[s] = id;
    final cells = <int>[];
    var qh = 0;
    while (qh < q.length) {
      final idx = q[qh++];
      cells.add(idx);
      final x = idx % w, y = idx ~/ w;
      for (final d in d4) {
        final xx = x + d.$1, yy = y + d.$2;
        if (!inB(xx, yy)) continue;
        final ni = yy * w + xx;
        if (wall[ni] == 0 && label[ni] == -1) { label[ni] = id; q.add(ni); }
      }
    }
    if (cells.length < amin || cells.length > amax) continue;
    final pts = <(double, double)>[for (final i in cells) ((i % w).toDouble(), (i ~/ w).toDouble())];
    final rect = _minArea(_hull(pts));
    final ls = <double>[];
    for (var i = 0; i < 4; i++) { final a = rect[i], b = rect[(i + 1) % 4]; ls.add(math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2))); }
    final lo = ls.reduce(math.min), hi = ls.reduce(math.max);
    if (lo < 15) continue;
    out.add(Rg(cells, rect, hi, lo));
  }
  out.sort((a, b) => b.comp.length.compareTo(a.comp.length));
  return out;
}

bool _pair(List<Rg> ps) {
  for (var i = 0; i < ps.length; i++) {
    for (var j = i + 1; j < ps.length; j++) {
      final a = ps[i], b = ps[j];
      final lr = math.min(a.long, b.long) / math.max(a.long, b.long);
      final sr = math.min(a.short, b.short) / math.max(a.short, b.short);
      if (lr < 0.78 || sr < 0.78) continue;
      // proximity: bbox gap (from rect corners)
      var ax0 = 1 << 30, ay0 = 1 << 30, ax1 = -1, ay1 = -1;
      var bx0 = 1 << 30, by0 = 1 << 30, bx1 = -1, by1 = -1;
      for (final p in a.rect) { if (p.$1 < ax0) ax0 = p.$1.round(); if (p.$1 > ax1) ax1 = p.$1.round(); if (p.$2 < ay0) ay0 = p.$2.round(); if (p.$2 > ay1) ay1 = p.$2.round(); }
      for (final p in b.rect) { if (p.$1 < bx0) bx0 = p.$1.round(); if (p.$1 > bx1) bx1 = p.$1.round(); if (p.$2 < by0) by0 = p.$2.round(); if (p.$2 > by1) by1 = p.$2.round(); }
      final dx = math.max(0, math.max(ax0 - bx1, bx0 - ax1)).toDouble();
      final dy = math.max(0, math.max(ay0 - by1, by0 - ay1)).toDouble();
      final gap = math.sqrt(dx * dx + dy * dy);
      if (gap > 40) continue;
      return true;
    }
  }
  return false;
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

void main() {
  test('dataset fix run', () async {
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
      for (final coef in [0.6, 0.5, 0.45]) {
        if (paired) break;
        final base = nonMaxSuppressAbs(g, thr * coef);
        for (var r = 0; r <= 2; r++) {
          final wall = r == 0 ? base : _close(base, w, h, r);
          final ps = _pieces(wall, w, h);
          if (_pair(ps)) { paired = true; break; }
        }
      }
      if (paired) { ok++; } else { fails.add(f.uri.pathSegments.last); }
    }
    print('DATASET(fix incl 缺角): paired=$ok / ${samples.length}');
    print('fails(${fails.length}): ${fails.join(", ")}');
    expect(ok, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 30)));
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
