// test/mainpath_accuracy_test.dart
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/wall_piece_locator.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'fixtures/fixture_paths.dart' as fp;

Future<(Uint8List, int, int, double)> _dec(String path) async {
  final bytes = await File(path).readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  const target = 480;
  final k = target / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final fr = await (await ui.instantiateImageCodec(bytes,
      targetWidth: w, targetHeight: h)).getNextFrame();
  final bd = await fr.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h, ow / w);
}

void main() {
  test('主链路: 两块命中 + 底色正确率闸门', () async {
    final dir = fp.fixturesRecognitionDir();
    final cases = fp.loadRecognitionTruth(dir);
    final det = ColorDetector()..saveDebugImages = false;
    var twoHit = 0, bgOk = 0, total = 0;
    final fails = <String>[];
    for (final c in cases) {
      final path = '${dir}/${c.file}';
      if (!File(path).existsSync()) continue;
      total++;
      final (rgba, w, h, back) = await _dec(path);
      final boxes = WallPieceLocator.locate(rgba, w, h);
      if (boxes.length == 2) twoHit++;
      final gotBg = <String>{};
      for (final b in boxes) {
        final q = [for (final p in b.rect) ui.Offset(p.$1 * back, p.$2 * back)];
        var x0 = q[0].dx, x1 = q[0].dx, y0 = q[0].dy, y1 = q[0].dy;
        for (final p in q) {
          if (p.dx < x0) x0 = p.dx;
          if (p.dx > x1) x1 = p.dx;
          if (p.dy < y0) y0 = p.dy;
          if (p.dy > y1) y1 = p.dy;
        }
        final a = await det.analyzeColor(
            path, ui.Rect.fromLTRB(x0, y0, x1, y1),
            cornerPoints: q, trustedTightQuad: true);
        gotBg.add(a.bgColor.name);
      }
      final wantBg = {c.pieces[0].$2, c.pieces[1].$2};
      final ok = gotBg.length == 2 &&
          gotBg.containsAll(wantBg) &&
          wantBg.containsAll(gotBg);
      if (ok) bgOk++; else fails.add('${c.file} got=$gotBg want=$wantBg n=${boxes.length}');
    }
    for (final m in fails) {
      // ignore: avoid_print
      print('GATEFAIL $m');
    }
    // ignore: avoid_print
    print('GATE total=$total twoHit=$twoHit bgOk=$bgOk');
    expect(total, greaterThanOrEqualTo(6));
    expect(twoHit / total, greaterThanOrEqualTo(0.9)); // 几何闸门
    expect(bgOk / total, greaterThanOrEqualTo(0.8));   // 底色闸门
  }, timeout: const Timeout(Duration(minutes: 10)));
}
