import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

void main() {
  test('cap2009 verify', () async {
    final bytes = await File(r'D:\junqi_referee\junqi_refereeimages\CAP2009698698196664344.jpg').readAsBytes();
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
    final coef = 0.45;
    final r = 2;
    var wall = nonMaxSuppressAbs(g, thr * coef);
    // close r
    for (var it = 0; it < r; it++) {
      final d = Uint8List.fromList(wall);
      for (var y = 0; y < h; y++) for (var x = 0; x < w; x++) {
        if (wall[y * w + x] == 0) continue;
        for (var dy = -1; dy <= 1; dy++) for (var dx = -1; dx <= 1; dx++) {
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          d[yy * w + xx] = 1;
        }
      }
      wall = d;
    }
    for (var it = 0; it < r; it++) {
      final d = Uint8List.fromList(wall);
      for (var y = 0; y < h; y++) for (var x = 0; x < w; x++) {
        if (wall[y * w + x] == 0) continue;
        var keep = true;
        for (var dy = -1; dy <= 1 && keep; dy++) for (var dx = -1; dx <= 1; dx++) {
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          if (wall[yy * w + xx] == 0) { keep = false; break; }
        }
        d[y * w + x] = keep ? 1 : 0;
      }
      wall = d;
    }
    // regions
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
    final comps = <List<int>>[];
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
      if (comp.length >= 150) comps.add(comp);
    }
    comps.sort((a, b) => b.length.compareTo(a.length));
    print('CAP2009 close r=$r @$coef regions=${comps.length}');
    for (var i = 0; i < comps.length; i++) {
      var minX = w, minY = h, maxX = -1, maxY = -1;
      for (final idx in comps[i]) { final x = idx % w, y = idx ~/ w; if (x < minX) minX = x; if (x > maxX) maxX = x; if (y < minY) minY = y; if (y > maxY) maxY = y; }
      print('  #$i area=${comps[i].length} bbox=($minX,$minY)-($maxX,$maxY) ${maxX - minX}x${maxY - minY}');
    }
    // draw all regions filled with distinct colors, labels
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
    c.drawImage(img, ui.Offset.zero, ui.Paint());
    final pWall = ui.Paint()..color = ui.Color(0x4000E5FF)..style = ui.PaintingStyle.fill;
    for (var i = 0; i < n; i++) { if (wall[i] != 0) c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1, 1), pWall); }
    final cols = [0x66FF0000, 0x6600FF00, 0x660000FF, 0x66FF8800, 0x66FF00FF, 0x6600FFFF];
    for (var i = 0; i < comps.length; i++) {
      final p = ui.Paint()..color = ui.Color(cols[i % cols.length])..style = ui.PaintingStyle.fill;
      for (final idx in comps[i]) { c.drawRect(ui.Rect.fromLTWH((idx % w).toDouble(), (idx ~/ w).toDouble(), 1.5, 1.5), p); }
      var minX = w, minY = h;
      for (final idx in comps[i]) { final x = idx % w, y = idx ~/ w; if (x < minX) minX = x; if (y < minY) minY = y; }
      final labelColor = ui.Color(0xFF000000 | (cols[i % cols.length] & 0xFFFFFF));
      final pb = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 14))
        ..pushStyle(ui.TextStyle(color: labelColor, fontSize: 16))
        ..addText('#$i');
      final para = pb.build()..layout(ui.ParagraphConstraints(width: 50));
      c.drawParagraph(para, ui.Offset(minX.toDouble(), minY.toDouble()));
    }
    final pic = rec.endRecording();
    final out = await pic.toImage(w, h);
    final obd = await out.toByteData(format: ui.ImageByteFormat.png);
    final outPath = r'D:\junqi_referee\.superpowers\sdd\cap2009_closer2_regions.png';
    File(outPath).writeAsBytesSync(obd!.buffer.asUint8List());
    print('saved $outPath');
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
