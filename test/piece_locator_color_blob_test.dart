import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';

Uint8List _twoAdjacentNonPreset(int w, int h) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120;
      if (y >= 150 && y <= 330 && x >= 80 && x <= 320) {
        r = 230;
        g = 140;
        b = 20;
      }
      if (y >= 150 && y <= 330 && x > 320 && x <= 560) {
        r = 110;
        g = 60;
        b = 200;
      }
      final o = (y * w + x) * 4;
      rgba[o] = r;
      rgba[o + 1] = g;
      rgba[o + 2] = b;
      rgba[o + 3] = 255;
    }
  }
  return rgba;
}

Future<String> _writePng(Uint8List rgba, int w, int h) async {
  final completer = Completer<Image>();
  decodeImageFromPixels(
      rgba, w, h, PixelFormat.rgba8888, (Image im) => completer.complete(im));
  final image = await completer.future;
  final png = await image.toByteData(format: ImageByteFormat.png);
  final dir = Directory.systemTemp.createTempSync('locator_blob_');
  final file = File('${dir.path}${Platform.pathSeparator}two.png');
  await file.writeAsBytes(png!.buffer.asUint8List(), flush: true);
  return file.path;
}

class FakeOcr extends OcrService {
  final List<List<Offset>> quadScans = [];
  @override
  Future<List<RecognizedText>> processQuadRegion(
    String imagePath,
    List<Offset> quad, {
    double padRatio = 0.0,
    double minShortSide = 360.0,
  }) async {
    quadScans.add(quad);
    return const [
      RecognizedText(
        text: '排长',
        boundingBox: Rect.fromLTWH(0, 0, 50, 50),
        confidence: 1.0,
      ),
    ];
  }

  @override
  Future<List<RecognizedText>> processImageRegion(
    String imagePath,
    Rect region, {
    double shrinkRatio = 0,
    List<double> rotations = const [],
  }) async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('色块分支：非预设色两块都能被 locate 选为两颗', () async {
    debugUseColorBlobHull = true;
    addTearDown(() => debugUseColorBlobHull = false);
    const w = 640, h = 480;
    final path = await _writePng(_twoAdjacentNonPreset(w, h), w, h);
    addTearDown(() => File(path).deleteSync());

    final ocr = FakeOcr();
    final out = await PieceLocator(ocr: ocr, log: (_) {}).locate(
      path,
      workingLongSide: 640,
    );

    expect(out.length, 2);
    expect(out.every((p) => p.rank == Rank.platoonCommander), isTrue);
    expect(ocr.quadScans.length, lessThanOrEqualTo(4));
  });
}
