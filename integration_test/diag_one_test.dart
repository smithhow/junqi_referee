import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/ocr_processor.dart';

/// 诊断回放：只跑指定文件，跑完把 App 目录下的三份判定日志整体转储出来，
/// 用来定位"底色判成 white"到底发生在哪条代码路径。
/// 用 -dart-define=DIAG_PREFIX=IMG 只跑匹配前缀的文件（默认全部）。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('诊断回放', (WidgetTester tester) async {
    const prefix = String.fromEnvironment('DIAG_PREFIX', defaultValue: '');
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    expect(inDir.existsSync(), isTrue, reason: '缺少 replay_in 目录');

    // 先清空旧日志，保证本次输出只含本次判定
    for (final name in const ['color_log.txt', 'ocrproc_log.txt', 'colorblock_log.txt']) {
      final f = File('${dir.path}/$name');
      if (f.existsSync()) await f.delete();
    }

    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) =>
            f.path.endsWith('.png') ||
            f.path.endsWith('.jpg') ||
            f.path.endsWith('.jpeg'))
        .where((f) => prefix.isEmpty || f.uri.pathSegments.last.contains(prefix))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    // ignore: avoid_print
    print('DIAGPREFIX|$prefix|files=${files.length}');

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

    for (final name in const ['colorblock_log.txt', 'ocrproc_log.txt', 'color_log.txt']) {
      final f = File('${dir.path}/$name');
      // ignore: avoid_print
      print('DIAGFILE|$name|exists=${f.existsSync()}');
      if (!f.existsSync()) continue;
      for (final line in await f.readAsLines()) {
        // ignore: avoid_print
        print('DIAG|$name|$line');
      }
    }
  });
}
