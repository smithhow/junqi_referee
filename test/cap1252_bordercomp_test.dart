import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

void main() {
  test('1252 border comps', () async {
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
    // background components (non-wall), track component sizes; seed label via BFS over all non-wall
    final label = Int32List(n)..fillRange(0, n, -1);
    final comps = <List<int>>[];
    bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
    const d4 = [(-1, 0), (1, 0), (0, -1), (0, 1)];
    for (var s = 0; s < n; s++) {
      if (wall[s] != 0 || label[s] != -1) continue;
      final id = comps.length;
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
      comps.add(cells);
    }
    print('non-wall components=${comps.length}');
    final rows = <String>[];
    for (var i = 0; i < comps.length; i++) {
      final c = comps[i];
      if (c.length < 800) continue;
      var minX = w, minY = h, maxX = -1, maxY = -1;
      var borderTouch = false;
      for (final idx in c) {
        final x = idx % w, y = idx ~/ w;
        if (x < minX) minX = x; if (x > maxX) maxX = x;
        if (y < minY) minY = y; if (y > maxY) maxY = y;
        if (x == 0 || y == 0 || x == w - 1 || y == h - 1) borderTouch = true;
      }
      rows.add('comp$i area=${c.length} borderTouch=$borderTouch bbox=($minX,$minY)-($maxX,$maxY) ${maxX - minX}x${maxY - minY}');
    }
    for (final r in rows) { print('  $r'); }
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
