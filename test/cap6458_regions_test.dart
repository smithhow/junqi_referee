import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/region_quad.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;

void main() {
  test('draw CAP6458 regions', () async {
    final path = r'D:\junqi_referee\junqi_refereeimages\CAP6458720671445576297.jpg';
    final bytes = await File(path).readAsBytes();
    final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
    final ow = f0.image.width, oh = f0.image.height;
    const target = 480;
    final k = target / (ow > oh ? ow : oh);
    final w = (ow * k).round(), h = (oh * k).round();
    final fr = await (await ui.instantiateImageCodec(bytes,
            targetWidth: w, targetHeight: h))
        .getNextFrame();
    final img = fr.image;
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final rgba = bd!.buffer.asUint8List();
    final n = w * h;
    final g = colorSobel(rgba, w, h);
    final thr = otsuGradThreshold(g);
    final wall = nonMaxSuppressAbs(g, thr * 0.45);
    final regions = edgeRegions(rgba, w, h);
    regions.sort((a, b) => b.area.compareTo(a.area));

    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
    c.drawImage(img, ui.Offset.zero, ui.Paint());
    final pWall = ui.Paint()..color = ui.Color(0x4000E5FF)..style = ui.PaintingStyle.fill;
    for (var i = 0; i < n; i++) {
      if (wall[i] != 0) {
        c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1, 1), pWall);
      }
    }
    final cols = [
      0xFFFF0000, 0xFF00FF00, 0xFF0000FF, 0xFFFF8800, 0xFFFF00FF,
      0xFF00FFFF, 0xFFFFFF00, 0xFF8800FF, 0xFF00FF88, 0xFFFF0088,
      0xFF88FF00, 0xFF0088FF, 0xFFFFFFFF, 0xFF444444
    ];
    for (var i = 0; i < regions.length; i++) {
      final q = regions[i].quad;
      final p = ui.Paint()
        ..color = ui.Color(cols[i % cols.length])
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 2;
      for (var e = 0; e < q.length; e++) {
        final a = q[e], b = q[(e + 1) % q.length];
        c.drawLine(ui.Offset(a.$1, a.$2), ui.Offset(b.$1, b.$2), p);
      }
      // mark top-left corner with a filled dot; label index via paragraph
      c.drawCircle(ui.Offset(q[0].$1, q[0].$2), 4, ui.Paint()..color = ui.Color(cols[i % cols.length]));
      final pb = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 14, textAlign: ui.TextAlign.left))
        ..pushStyle(ui.TextStyle(color: ui.Color(cols[i % cols.length]), fontSize: 16))
        ..addText('#$i');
      final para = pb.build()..layout(ui.ParagraphConstraints(width: 60));
      c.drawParagraph(para, ui.Offset(q[0].$1 + 3, q[0].$2 + 3));
    }
    final pic = rec.endRecording();
    final out = await pic.toImage(w, h);
    final obd = await out.toByteData(format: ui.ImageByteFormat.png);
    final outPath = r'D:\junqi_referee\.superpowers\sdd\cap6458_edge_regions.png';
    File(outPath).writeAsBytesSync(obd!.buffer.asUint8List());
    print('regions=${regions.length} -> $outPath');
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
