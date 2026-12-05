import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

void main() {
  test('cap1252 scan', () async {
    final bytes = await File(r'D:\junqi_referee\junqi_refereeimages\CAP1252322357370569611.jpg').readAsBytes();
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
    Uint8List _close(Uint8List src, int r) {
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
    List<List<int>> _regions(Uint8List wall) {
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
        if (comp.length >= 400) out.add(comp);
      }
      out.sort((a, b) => b.length.compareTo(a.length));
      return out;
    }
    for (final coef in [0.45, 0.6]) {
      final base = nonMaxSuppressAbs(g, thr * coef);
      for (var r = 0; r <= 5; r++) {
        final wall = r == 0 ? base : _close(base, r);
        final regs = _regions(wall);
        final sb = StringBuffer();
        for (final comp in regs.take(5)) {
          var minX = w, minY = h, maxX = -1, maxY = -1;
          for (final i in comp) { final x = i % w, y = i ~/ w; if (x < minX) minX = x; if (x > maxX) maxX = x; if (y < minY) minY = y; if (y > maxY) maxY = y; }
          sb.write('[area=${comp.length} bbox=($minX,$minY)-($maxX,$maxY)] ');
        }
        print('coef=$coef r=$r regions=${regs.length}: $sb');
      }
    }
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
