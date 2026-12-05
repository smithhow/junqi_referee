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

double _perimeterCov(List<(double, double)> rect, Uint8List wall, int w, int h) {
  bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
  var hit = 0, tot = 0;
  for (var e = 0; e < 4; e++) {
    final a = rect[e], b = rect[(e + 1) % 4];
    final sl = math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2));
    final steps = math.max(2, (sl / 2).round());
    for (var s = 0; s <= steps; s++) {
      final t = s / steps;
      final px = a.$1 + (b.$1 - a.$1) * t, py = a.$2 + (b.$2 - a.$2) * t;
      tot++;
      var hh = false;
      for (var dy = -3; dy <= 3 && !hh; dy++) for (var dx = -3; dx <= 3; dx++) {
        final xx = (px + dx).round(), yy = (py + dy).round();
        if (!inB(xx, yy)) continue;
        if (wall[yy * w + xx] != 0) { hh = true; break; }
      }
      if (hh) hit++;
    }
  }
  return tot == 0 ? 0 : hit / tot;
}

List<(double, double)> _snapSides(List<(double, double)> rect, Uint8List wall, int w, int h) {
  bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
  final cx = (rect[0].$1 + rect[1].$1 + rect[2].$1 + rect[3].$1) / 4;
  final cy = (rect[0].$2 + rect[1].$2 + rect[2].$2 + rect[3].$2) / 4;
  final out = <(double, double)>[];
  for (var e = 0; e < 4; e++) {
    final a = rect[e], b = rect[(e + 1) % 4];
    final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-6) { out.add(a); out.add(b); continue; }
    var nx = -dy / len, ny = dx / len;
    // outward: dot with (mid - center)
    final mx = (a.$1 + b.$1) / 2, my = (a.$2 + b.$2) / 2;
    if (nx * (mx - cx) + ny * (my - cy) < 0) { nx = -nx; ny = -ny; }
    final offs = <double>[];
    final steps = math.max(2, len.round());
    for (var s = 1; s < steps; s++) {
      final t = s / steps;
      final px = a.$1 + dx * t, py = a.$2 + dy * t;
      double? found;
      for (var o = 0.0; o <= 8.0; o += 1.0) {
        for (final sgn in [1.0, -1.0]) {
          final xx = (px + nx * sgn * o).round(), yy = (py + ny * sgn * o).round();
          if (!inB(xx, yy)) continue;
          if (wall[yy * w + xx] != 0) { found = sgn * o; break; }
        }
        if (found != null) break;
      }
      if (found != null) offs.add(found);
    }
    double shift = 0;
    if (offs.isNotEmpty) { offs.sort(); shift = offs[offs.length ~/ 2]; }
    out.add((a.$1 + nx * shift, a.$2 + ny * shift));
    out.add((b.$1 + nx * shift, b.$2 + ny * shift));
  }
  return out;
}

void main() {
  test('mirror + snap', () async {
    final jobs = {'CAP3361133912818978334.jpg': 'cap3361_snap', 'CAP9153206585857287287.jpg': 'cap9153_snap'};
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
      final label = Int32List(n)..fillRange(0, n, -1);
      bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
      const d4 = [(-1, 0), (1, 0), (0, -1), (0, 1)];
      final comps = <List<int>>[];
      for (var s = 0; s < n; s++) {
        if (wall[s] != 0 || label[s] != -1) continue;
        final id = comps.length; final q = <int>[s]; label[s] = id; final c = <int>[]; var qh = 0;
        while (qh < q.length) {
          final idx = q[qh++]; c.add(idx);
          final x = idx % w, y = idx ~/ w;
          for (final d in d4) { final xx = x + d.$1, yy = y + d.$2; if (!inB(xx, yy)) continue; final ni = yy * w + xx; if (wall[ni] == 0 && label[ni] == -1) { label[ni] = id; q.add(ni); } }
        }
        comps.add(c);
      }
      List<int>? best;
      for (final c in comps) { if (c.length >= 1500 && c.length <= 12000) { if (best == null || c.length > best.length) best = c; } }
      if (best == null) { print('${job.key}: none'); continue; }
      final pts = <(double, double)>[for (final i in best) ((i % w).toDouble(), (i ~/ w).toDouble())];
      final rect = _minArea(_hull(pts));
      final ls = <double>[];
      for (var i = 0; i < 4; i++) { final a = rect[i], b = rect[(i + 1) % 4]; ls.add(math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2))); }
      final longSides = (ls[0] + ls[2]) >= (ls[1] + ls[3]) ? [0, 2] : [1, 3];
      List<(double, double)>? bestMirror;
      double bestCov = -1;
      for (final si in longSides) {
        final q1 = rect[si], q2 = rect[(si + 1) % 4];
        final mr = [for (final p in rect) _reflect(p, q1, q2)];
        final cov = _perimeterCov(mr, base, w, h);
        if (cov > bestCov) { bestCov = cov; bestMirror = mr; }
      }
      final snapRect = _snapSides(rect, base, w, h);
      final snapMirror = _snapSides(bestMirror!, base, w, h);
      print('${job.key}: mirrorCov=${bestCov.toStringAsFixed(2)}');
      // draw
      final rec = ui.PictureRecorder();
      final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
      c.drawImage(img, ui.Offset.zero, ui.Paint());
      final pWall = ui.Paint()..color = ui.Color(0x5500E5FF)..style = ui.PaintingStyle.fill;
      for (var i = 0; i < n; i++) { if (base[i] != 0) c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1, 1), pWall); }
      void dr(List<(double, double)> r, int color, double sw) {
        final pr = ui.Paint()..color = ui.Color(color)..style = ui.PaintingStyle.stroke..strokeWidth = sw;
        for (var e = 0; e < 4; e++) { final a = r[e], b = r[(e + 1) % 4]; c.drawLine(ui.Offset(a.$1, a.$2), ui.Offset(b.$1, b.$2), pr); }
      }
      dr(rect, 0x550000FF, 1.5);       // found (thin blue)
      dr(bestMirror, 0x55FF0000, 1.5); // mirror (thin red)
      dr(snapRect, 0xFF0000FF, 3);     // snapped found (thick blue)
      dr(snapMirror, 0xFFFF0000, 3);   // snapped mirror (thick red)
      final pic = rec.endRecording();
      final out = await pic.toImage(w, h);
      final obd = await out.toByteData(format: ui.ImageByteFormat.png);
      File('D:\\junqi_referee\\.superpowers\\sdd\\${job.value}.png').writeAsBytesSync(obd!.buffer.asUint8List());
      print('   saved ${job.value}.png');
    }
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
