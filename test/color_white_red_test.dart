import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/wall_piece_locator.dart';

Future<(Uint8List, int, int)> _decodeRgba(File f, {int target = 0}) async {
  final bytes = await f.readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  if (target <= 0) {
    final bd = await f0.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    return (bd!.buffer.asUint8List(), ow, oh);
  }
  final k = target / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final fr =
      await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h))
          .getNextFrame();
  final bd = await fr.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h);
}

Future<List<PieceColorAnalysis>> _analyzePieces(
    ColorDetector det, File f) async {
  final (_, ow, oh) = await _decodeRgba(f);
  final (rgba, w, h) = await _decodeRgba(f, target: 480);
  final boxes = WallPieceLocator.locate(rgba, w, h);
  final sx = ow / w, sy = oh / h;
  final out = <PieceColorAnalysis>[];
  for (final bx in boxes) {
    final q = bx.rect.map((p) => ui.Offset(p.$1 * sx, p.$2 * sy)).toList();
    var x0 = q.first.dx, x1 = q.first.dx, y0 = q.first.dy, y1 = q.first.dy;
    for (final p in q) {
      if (p.dx < x0) x0 = p.dx;
      if (p.dx > x1) x1 = p.dx;
      if (p.dy < y0) y0 = p.dy;
      if (p.dy > y1) y1 = p.dy;
    }
    out.add(await det.analyzeColor(
      f.path,
      ui.Rect.fromLTRB(x0, y0, x1, y1),
      cornerPoints: q,
      trustedTightQuad: true,
    ));
  }
  return out;
}

void main() {
  final dir = Directory(r'D:\junqi_referee\junqi_refereeimages\real_20261102');

  test('白底红字棋子应判出 bg=white（144537 platoon）', () async {
    final det = ColorDetector()..saveDebugImages = false;
    final f = File('${dir.path}/20261102_144537_107_photo0.jpg');
    final pieces = await _analyzePieces(det, f);
    // ignore: avoid_print
    for (final p in pieces) {
      print('144537 piece: bg=${p.bgColor.name} text=${p.textColor.name}');
    }
    expect(pieces.any((p) => p.bgColor == PieceColor.white), isTrue,
        reason: '白底红字棋子应识别为 white 底，实际: ${pieces.map((p) => p.bgColor.name).toList()}');
  });

  test('白底红字棋子应判出 bg=white（144559 landmine）', () async {
    final det = ColorDetector()..saveDebugImages = false;
    final f = File('${dir.path}/20261102_144559_225_photo1.jpg');
    final pieces = await _analyzePieces(det, f);
    // ignore: avoid_print
    for (final p in pieces) {
      print('144559 piece: bg=${p.bgColor.name} text=${p.textColor.name}');
    }
    expect(pieces.any((p) => p.bgColor == PieceColor.white), isTrue,
        reason: '白底红字棋子应识别为 white 底，实际: ${pieces.map((p) => p.bgColor.name).toList()}');
  });
}

