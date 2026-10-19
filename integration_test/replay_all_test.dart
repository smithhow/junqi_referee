import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/ocr_processor.dart';

/// 设备端批量回放：把 app_flutter/replay_in/ 下的所有原图逐张喂进当前
/// 流程（真实 ML Kit OCR → mergeSpatial → processPhoto），
/// 每张输出一行 ASCII 结果，便于评估识别是否在进化。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('回放 replay_in 下所有原图', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    expect(inDir.existsSync(), isTrue, reason: '缺少 replay_in 目录');
    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) =>
            f.path.endsWith('.png') ||
            f.path.endsWith('.jpg') ||
            f.path.endsWith('.jpeg'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final ocr = OcrService();
    final color = ColorDetector()..saveDebugImages = false;
    final proc = OcrProcessor(colorDetector: color, ocrService: ocr, log: (_) {});
    // 旧整图分块基线：显式关闭定位器（生产默认已开启）。
    OcrProcessor.debugUsePieceLocator = false;

    for (final f in files) {
      final name = f.uri.pathSegments.last;
      try {
        final codec = await ui.instantiateImageCodec(await f.readAsBytes());
        final frame = await codec.getNextFrame();
        final w = frame.image.width;
        final h = frame.image.height;
        final blocks = await ocr.processImage(f.path);
        final merged = proc.mergeSpatial(blocks);
        final res = await proc.processPhoto(
          imagePath: f.path,
          photoIdx: 0,
          ocrResults: merged,
          imageWidth: w,
          imageHeight: h,
        );
        final desc = res.pieces
            .map((p) =>
                '${p.rank.name}/${p.colorAnalysis.bgColor.name}/${p.colorAnalysis.textColor.name}')
            .join(',');
        // ignore: avoid_print
        print('REPLAY|$name|n=${res.pieces.length}|$desc');
      } catch (e) {
        // ignore: avoid_print
        print('REPLAY|$name|ERROR|$e');
      }
    }
    // 旋转遍（改进 A）最多让每张图跑 6 遍 OCR，50+ 张整体会超过 harness
    // 默认时限，必须显式放宽。
  }, timeout: const Timeout(Duration(minutes: 45)));
}