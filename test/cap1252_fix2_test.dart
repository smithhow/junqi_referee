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

void main() {
  test('1252 fix borderTouch pieces', () async {
    final bytes = await File(r'D:\junqi_referee\junqi_refereeimages\CAP1252322357370569611.jpg').readAsBytes();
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
    var wall = nonMaxSuppressAbs(g, thr * 0.6);
    // close r=1
    {
      final d = Uint8List.fromList(wall);
      for (var y = 0; y < h; y++) for (var x = 0; x < w; x++) {
        if (wall[y * w + x] == 0) continue;
        for (var dy = -1; dy <= 1; dy++) for (var dx = -1; dx <= 1; dx++) {
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          d[yy * w + xx] = 1;
        }
      }
      final e = Uint8List.fromList(d);
      for (var y = 0; y < h; y++) for (var x = 0; x < w; x++) {
        if (d[y * w + x] == 0) continue;
        var keep = true;
        for (var dy = -1; dy <= 1 && keep; dy++) for (var dx = -1; dx <= 1; dx++) {
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          if (d[yy * w + xx] == 0) { keep = false; break; }
        }
        e[y * w + x] = keep ? 1 : 0;
      }
      wall = e;
    }
    final label = Int32List(n)..fillRange(0, n, -1);
    final comps = <List<int>>[];
    bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
    const d4 = [(-1, 0), (1, 0), (0, -1), (0, 1)];
    for (var s = 0; s < n; s++) {
      if (wall[s] != 0 || label[s] != -1) continue;
      final id = comps.length;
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
      comps.add(cells);
    }
    // piece candidates: non-wall components (enclosed OR border-touch) with area 1500..12000
    final pieces = <Rg>[];
    for (final c in comps) {
      if (c.length < 1500 || c.length > 12000) continue;
      final pts = <(double, double)>[for (final i in c) ((i % w).toDouble(), (i ~/ w).toDouble())];
      final rect = _minArea(_hull(pts));
      final ls = <double>[];
      for (var i = 0; i < 4; i++) { final a = rect[i], b = rect[(i + 1) % 4]; ls.add(math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2))); }
      final lo = ls.reduce(math.min), hi = ls.reduce(math.max);
      pieces.add(Rg(c, rect, hi, lo));
    }
    pieces.sort((a, b) => b.comp.length.compareTo(a.comp.length));
    print('piece candidates=${pieces.length}');
    for (var i = 0; i < pieces.length; i++) {
      var minX = w, minY = h, maxX = -1, maxY = -1;
      for (final idx in pieces[i].comp) { final x = idx % w, y = idx ~/ w; if (x < minX) minX = x; if (x > maxX) maxX = x; if (y < minY) minY = y; if (y > maxY) maxY = y; }
      print('  PC$i area=${pieces[i].comp.length} long=${pieces[i].long.toStringAsFixed(1)} short=${pieces[i].short.toStringAsFixed(1)} bbox=($minX,$minY)-($maxX,$maxY)');
    }
    for (var i = 0; i < pieces.length; i++) {
      for (var j = i + 1; j < pieces.length; j++) {
        final a = pieces[i], b = pieces[j];
        final lr = math.min(a.long, b.long) / math.max(a.long, b.long);
        final sr = math.min(a.short, b.short) / math.max(a.short, b.short);
        if (lr >= 0.75 && sr >= 0.75) print('  PAIR PC$i-PC$j lr=${lr.toStringAsFixed(2)} sr=${sr.toStringAsFixed(2)} MATCH');
      }
    }
    // draw top-2 pieces
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
    c.drawImage(img, ui.Offset.zero, ui.Paint());
    final cols = [0xFFFF0000, 0xFF00FF00, 0xFFFF8800, 0xFFFF00FF];
    for (var i = 0; i < math.min(2, pieces.length); i++) {
      final p = ui.Paint()..color = ui.Color(cols[i])..style = ui.PaintingStyle.fill;
      for (final idx in pieces[i].comp) { c.drawRect(ui.Rect.fromLTWH((idx % w).toDouble(), (idx ~/ w).toDouble(), 1.2, 1.2), p); }
      final pr = ui.Paint()..color = ui.Color(cols[i])..style = ui.PaintingStyle.stroke..strokeWidth = 2;
      final rect = pieces[i].rect;
      for (var e = 0; e < 4; e++) { final a = rect[e], b = rect[(e + 1) % 4]; c.drawLine(ui.Offset(a.$1, a.$2), ui.Offset(b.$1, b.$2), pr); }
    }
    final pic = rec.endRecording();
    final out = await pic.toImage(w, h);
    final obd = await out.toByteData(format: ui.ImageByteFormat.png);
    File(r'D:\junqi_referee\.superpowers\sdd\cap1252_fixed_06.png').writeAsBytesSync(obd!.buffer.asUint8List());
    print('saved cap1252_fixed_06.png');
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 3)));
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
