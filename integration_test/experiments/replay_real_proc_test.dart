import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/ocr_processor.dart';
import 'package:junqi_referee/services/piece_locator.dart';

/// REAL 实拍回放（20 张 20261102_*_photoN），走生产 PieceLocator.locate + 真机 OCR，
/// 输出 REPLAY|name|n=..|rank/bg/text,... 与 TIME|name|locate=ms|proc=ms 便于计时。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('REAL 回放（定位器路径）', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) {
          final n = f.uri.pathSegments.last;
          return n.endsWith('.jpg') && !n.startsWith('CAP');
        })
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final ocr = OcrService();
    final color = ColorDetector()..saveDebugImages = false;
    final proc = OcrProcessor(colorDetector: color, ocrService: ocr, log: (_) {});
    final locator = PieceLocator(ocr: ocr, log: (_) {});

    OcrProcessor.debugUsePieceLocator = true;

    for (final f in files) {
      final name = f.uri.pathSegments.last;
      try {
        final codec = await ui.instantiateImageCodec(await f.readAsBytes());
        final frame = await codec.getNextFrame();
        final w = frame.image.width, h = frame.image.height;

        final sw = Stopwatch()..start();
        final located = await locator.locate(f.path);
        final locMs = sw.elapsedMilliseconds;

        final blocks = located.map((p) {
          final cs = p.rect.corners();
          return RecognizedText(
            text: p.rawText,
            boundingBox: _bbox(p.rect),
            cornerPoints: cs.map((c) => ui.Offset(c.$1, c.$2)).toList(),
            confidence: 1.0,
            tightTrusted: p.tightTrusted,
          );
        }).toList();

        final sw2 = Stopwatch()..start();
        final res = await proc.processPhoto(
          imagePath: f.path,
          photoIdx: 0,
          ocrResults: blocks,
          imageWidth: w,
          imageHeight: h,
        );
        final procMs = sw2.elapsedMilliseconds;

        final desc = res.pieces
            .map((p) =>
                '${p.rank.name}/${p.colorAnalysis.bgColor.name}/${p.colorAnalysis.textColor.name}')
            .join(',');
        // ignore: avoid_print
        print('REPLAY|$name|n=${res.pieces.length}|$desc');
        // ignore: avoid_print
        print('TIME|$name|locate=$locMs|proc=$procMs');
      } catch (e) {
        // ignore: avoid_print
        print('REPLAY|$name|ERROR|$e');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 90)));
}

ui.Rect _bbox(RectCandidate r) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final c in cs) {
    if (c.$1 < x0) x0 = c.$1;
    if (c.$1 > x1) x1 = c.$1;
    if (c.$2 < y0) y0 = c.$2;
    if (c.$2 > y1) y1 = c.$2;
  }
  return ui.Rect.fromLTRB(x0, y0, x1, y1);
}
