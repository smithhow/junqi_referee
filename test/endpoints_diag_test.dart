import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

void main() {
  test('endpoints diag', () async {
    final dir = r'D:\junqi_referee\junqi_refereeimages';
    final jobs = [
      ['CAP1252322357370569611.jpg', 0.45, r'D:\junqi_referee\.superpowers\sdd\cap1252_endpoints_045.png'],
      ['CAP1252322357370569611.jpg', 0.6, r'D:\junqi_referee\.superpowers\sdd\cap1252_endpoints_06.png'],
      ['CAP2009698698196664344.jpg', 0.6, r'D:\junqi_referee\.superpowers\sdd\cap2009_endpoints_06.png'],
    ];
    for (final job in jobs) {
      final name = job[0] as String;
      final coef = job[1] as double;
      final outPath = job[2] as String;
      final bytes = await File('$dir\\$name').readAsBytes();
      final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
      final ow = f0.image.width, oh = f0.image.height;
      const target = 480;
      final k = target / (ow > oh ? ow : oh);
      final w = (ow * k).round(), h = (oh * k).round();
      final fr = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
      final img = fr.image;
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rgba = bd!.buffer.asUint8List();
      final n = w * h;
      final g = colorSobel(rgba, w, h);
      final thr = otsuGradThreshold(g);
      final wall = nonMaxSuppressAbs(g, thr * coef);
      final nb8 = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)];
      bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
      final deg1 = <int>[];
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final i = y * w + x;
          if (wall[i] == 0) continue;
          var d = 0;
          for (final nb in nb8) {
            final xx = x + nb.$1, yy = y + nb.$2;
            if (!inB(xx, yy)) continue;
            if (wall[yy * w + xx] != 0) d++;
          }
          if (d <= 1) deg1.add(i);
        }
      }
      print('$name coef=$coef wallEndpoints=${deg1.length}');
      // draw
      final rec = ui.PictureRecorder();
      final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
      c.drawImage(img, ui.Offset.zero, ui.Paint());
      final pWall = ui.Paint()..color = ui.Color(0x5500E5FF)..style = ui.PaintingStyle.fill;
      for (var i = 0; i < n; i++) { if (wall[i] != 0) c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1, 1), pWall); }
      final pRed = ui.Paint()..color = ui.Color(0xFFFF0000)..style = ui.PaintingStyle.fill;
      for (final i in deg1) { c.drawCircle(ui.Offset((i % w).toDouble(), (i ~/ w).toDouble()), 2.2, pRed); }
      final pic = rec.endRecording();
      final out = await pic.toImage(w, h);
      final obd = await out.toByteData(format: ui.ImageByteFormat.png);
      File(outPath).writeAsBytesSync(obd!.buffer.asUint8List());
      print('  saved $outPath');
    }
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
