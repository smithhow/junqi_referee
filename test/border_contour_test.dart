import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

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

(double, double) _reflect((double, double) p, (double, double) q1, (double, double) q2) {
  final dx = q2.$1 - q1.$1, dy = q2.$2 - q1.$2;
  final l2 = dx * dx + dy * dy;
  final t = ((p.$1 - q1.$1) * dx + (p.$2 - q1.$2) * dy) / l2;
  final px = q1.$1 + t * dx, py = q1.$2 + t * dy;
  return (2 * px - p.$1, 2 * py - p.$2);
}

// Moore boundary trace of a region (mask=1 inside). Returns ordered boundary pixels.
List<int> _moore(Uint8List mask, int w, int h) {
  bool m(int x, int y) => x >= 0 && y >= 0 && x < w && y < h && mask[y * w + x] != 0;
  int start = -1;
  for (var i = 0; i < w * h; i++) { if (mask[i] != 0) { start = i; break; } }
  if (start < 0) return const [];
  // dirs clockwise starting W,NW,N,NE,E,SE,S,SW
  final dirs = [(-1, 0), (-1, -1), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1)];
  int bx = start % w, by = start ~/ w;
  int cx = bx - 1, cy = by; // backtrack (west, guaranteed background for topmost-leftmost)
  final out = <int>[start];
  final limit = w * h * 8;
  for (var steps = 0; steps < limit; steps++) {
    int di = 0;
    for (var i = 0; i < 8; i++) { if (bx + dirs[i].$1 == cx && by + dirs[i].$2 == cy) { di = i; break; } }
    int? nb; int nbj = -1;
    for (var k = 1; k <= 8; k++) {
      final j = (di + k) % 8;
      final xx = bx + dirs[j].$1, yy = by + dirs[j].$2;
      if (m(xx, yy)) { nb = yy * w + xx; nbj = j; break; }
    }
    if (nb == null) break;
    final jb = (nbj - 1 + 8) % 8;
    cx = bx + dirs[jb].$1; cy = by + dirs[jb].$2;
    bx = nb % w; by = nb ~/ w;
    out.add(nb);
    if (nb == start) break;
  }
  return out;
}

void main() {
  test('moore contour + mirror', () async {
    final jobs = {'CAP3361133912818978334.jpg': 'cap3361_moore', 'CAP9153206585857287287.jpg': 'cap9153_moore'};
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
      final base = nonMaxSuppressAbs(g, thr * 0.6);
      final wall = _close(base, w, h, 1);
      bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
      const d4 = [(-1, 0), (1, 0), (0, -1), (0, 1)];
      final label = Int32List(n)..fillRange(0, n, -1);
      final comps = <List<int>>[];
      for (var s = 0; s < n; s++) {
        if (wall[s] != 0 || label[s] != -1) continue;
        final id = comps.length; final q = <int>[s]; label[s] = id; final c = <int>[]; var qh = 0;
        while (qh < q.length) {
          final idx = q[qh++]; c.add(idx); final x = idx % w, y = idx ~/ w;
          for (final d in d4) { final xx = x + d.$1, yy = y + d.$2; if (!inB(xx, yy)) continue; final ni = yy * w + xx; if (wall[ni] == 0 && label[ni] == -1) { label[ni] = id; q.add(ni); } }
        }
        comps.add(c);
      }
      List<int>? best;
      for (final c in comps) { if (c.length >= 1500 && c.length <= 12000) { if (best == null || c.length > best.length) best = c; } }
      if (best == null) { print('${job.key}: none'); continue; }
      final mask = Uint8List(n);
      for (final i in best) { mask[i] = 1; }
      final contour = _moore(mask, w, h);
      final contourPts = <(double, double)>[for (final i in contour) ((i % w).toDouble(), (i ~/ w).toDouble())];
      final rect = _minArea(_hull(contourPts));
      final ls = <double>[];
      for (var i = 0; i < 4; i++) { final a = rect[i], b = rect[(i + 1) % 4]; ls.add(math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2))); }
      final longSides = (ls[0] + ls[2]) >= (ls[1] + ls[3]) ? [0, 2] : [1, 3];
      double bestCov = -1; int bestSi = longSides[0];
      for (final si in longSides) {
        final q1 = rect[si], q2 = rect[(si + 1) % 4];
        var hit = 0;
        for (final p in contourPts) {
          final r = _reflect(p, q1, q2);
          var ok = false;
          for (var dy = -2; dy <= 2 && !ok; dy++) for (var dx = -2; dx <= 2; dx++) {
            final xx = (r.$1 + dx).round(), yy = (r.$2 + dy).round(); if (!inB(xx, yy)) continue;
            if (base[yy * w + xx] != 0) { ok = true; break; }
          }
          if (ok) hit++;
        }
        final cv = contourPts.isEmpty ? 0.0 : hit / contourPts.length;
        if (cv > bestCov) { bestCov = cv; bestSi = si; }
      }
      final q1 = rect[bestSi], q2 = rect[(bestSi + 1) % 4];
      final mirrorPts = [for (final p in contourPts) _reflect(p, q1, q2)];
      print('${job.key}: contour=${contour.length} rect=${ls.map((e) => e.toStringAsFixed(0)).toList()} mirrorCov=${bestCov.toStringAsFixed(2)}');
      final rec = ui.PictureRecorder();
      final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
      c.drawImage(img, ui.Offset.zero, ui.Paint());
      final pWall = ui.Paint()..color = ui.Color(0x3000E5FF)..style = ui.PaintingStyle.fill;
      for (var i = 0; i < n; i++) { if (base[i] != 0) c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1, 1), pWall); }
      final pBlue = ui.Paint()..color = ui.Color(0xFF0000FF)..style = ui.PaintingStyle.fill;
      for (final p in contourPts) { c.drawCircle(ui.Offset(p.$1, p.$2), 1.3, pBlue); }
      final pRed = ui.Paint()..color = ui.Color(0xFFFF0000)..style = ui.PaintingStyle.fill;
      for (final p in mirrorPts) { c.drawCircle(ui.Offset(p.$1, p.$2), 1.3, pRed); }
      final pic = rec.endRecording();
      final out = await pic.toImage(w, h);
      final obd = await out.toByteData(format: ui.ImageByteFormat.png);
      File('D:\\junqi_referee\\.superpowers\\sdd\\${job.value}.png').writeAsBytesSync(obd!.buffer.asUint8List());
      print('   saved ${job.value}.png');
    }
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
