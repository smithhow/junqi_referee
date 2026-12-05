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

void main() {
  test('fail2 wide scan', () async {
    for (final name in ['CAP3361133912818978334.jpg', 'CAP9153206585857287287.jpg']) {
      final bytes = await File('D:\\junqi_referee\\junqi_refereeimages\\$name').readAsBytes();
      final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
      final ow = f0.image.width, oh = f0.image.height;
      const target = 480;
      final k = target / (ow > oh ? ow : oh);
      final w = (ow * k).round(), h = (oh * k).round();
      final fr = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
      final bd = await fr.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rgba = bd!.buffer.asUint8List();
      final n = w * h;
      final g = colorSobel(rgba, w, h);
      final thr = otsuGradThreshold(g);
      bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
      const d4 = [(-1, 0), (1, 0), (0, -1), (0, 1)];
      print('===== $name');
      for (final coef in [0.6, 0.5, 0.4, 0.35]) {
        final base = nonMaxSuppressAbs(g, thr * coef);
        for (var r = 0; r <= 3; r++) {
          final wall = r == 0 ? base : _close(base, w, h, r);
          final label = Int32List(n)..fillRange(0, n, -1);
          final cells = <List<int>>[];
          for (var s = 0; s < n; s++) {
            if (wall[s] != 0 || label[s] != -1) continue;
            final id = cells.length;
            final q = <int>[s]; label[s] = id; final c = <int>[]; var qh = 0;
            while (qh < q.length) {
              final idx = q[qh++]; c.add(idx);
              final x = idx % w, y = idx ~/ w;
              for (final d in d4) {
                final xx = x + d.$1, yy = y + d.$2;
                if (!inB(xx, yy)) continue;
                final ni = yy * w + xx;
                if (wall[ni] == 0 && label[ni] == -1) { label[ni] = id; q.add(ni); }
              }
            }
            cells.add(c);
          }
          final sb = StringBuffer();
          for (final c in cells) {
            if (c.length < 3000 || c.length > 40000) continue;
            var minX = w, minY = h, maxX = -1, maxY = -1;
            for (final idx in c) { final x = idx % w, y = idx ~/ w; if (x < minX) minX = x; if (x > maxX) maxX = x; if (y < minY) minY = y; if (y > maxY) maxY = y; }
            sb.write('[a=${c.length} (${minX},${minY})-(${maxX},${maxY}) ${maxX - minX}x${maxY - minY}] ');
          }
          print('  coef=$coef r=$r comps(3000-40000): $sb');
        }
      }
    }
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 10)));
}
