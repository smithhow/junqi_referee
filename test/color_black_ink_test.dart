import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_detector.dart';

Future<String> _makePiece({required ui.Color ink, required String tag}) async {
  const w = 600, h = 400;
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  c.drawRect(const ui.Rect.fromLTWH(0, 0, 600, 400),
      ui.Paint()..color = const ui.Color(0xFF808080));
  c.drawRect(const ui.Rect.fromLTWH(100, 100, 300, 200),
      ui.Paint()..color = const ui.Color(0xFFE6B800));
  final p = ui.Paint()..color = ink;
  c.drawRect(const ui.Rect.fromLTWH(170, 150, 30, 100), p);
  c.drawRect(const ui.Rect.fromLTWH(250, 150, 30, 100), p);
  c.drawRect(const ui.Rect.fromLTWH(210, 190, 30, 30), p);
  final img = await rec.endRecording().toImage(w, h);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  final f = File('${Directory.systemTemp.path}/$tag.png');
  await f.writeAsBytes(png!.buffer.asUint8List());
  return f.path;
}

Future<PieceColorAnalysis> _read(String path) => ColorDetector().analyzeColor(
      path,
      const ui.Rect.fromLTWH(100, 100, 300, 200),
      cornerPoints: const [
        ui.Offset(100, 100),
        ui.Offset(400, 100),
        ui.Offset(400, 300),
        ui.Offset(100, 300),
      ],
      trustedTightQuad: true,
    );

void main() {
  test('trusted tight quad: pure black ink on yellow reads black/yellow',
      () async {
    final path = await _makePiece(
        ink: const ui.Color(0xFF000000), tag: 'junqi_ink_black');
    final a = await _read(path);
    expect(a.bgColor, PieceColor.yellow);
    expect(a.textColor, PieceColor.black);
  });

  test('trusted tight quad: neutral dark tinted ink reads black/yellow',
      () async {
    final path = await _makePiece(
        ink: const ui.Color(0xFF202820), tag: 'junqi_ink_tinted');
    final a = await _read(path);
    expect(a.bgColor, PieceColor.yellow);
    expect(a.textColor, PieceColor.black);
  });

  test('trusted tight quad: chromatic navy ink still reads blue/yellow',
      () async {
    final path = await _makePiece(
        ink: const ui.Color(0xFF203060), tag: 'junqi_ink_navy');
    final a = await _read(path);
    expect(a.bgColor, PieceColor.yellow);
    expect(a.textColor, PieceColor.blue);
  });
}
