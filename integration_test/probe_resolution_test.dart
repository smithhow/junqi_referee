import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/ocr_processor.dart';
import 'package:junqi_referee/utils/char_knowledge.dart';
import 'package:junqi_referee/utils/rank_mapping.dart';

/// 探针 4（不改生产代码）：测「工作分辨率」对 OCR 军衔召回的影响。
///
/// 为什么实测而不是查文档
/// --------------------
/// 本环境访问 developers.google.com / firebase.google.com 均失败（传输错误、超时），
/// 拿不到官方给出的最小文字高度；官方数值也是通用建议，未必适用于我们的图——
/// 文字是凸起的、带高光、约 45 度斜排。真正要回答的是：
/// **在我们的照片上，缩到多宽时 ML Kit 还能可靠读出军衔。**
///
/// 做法：同一批 51 张实拍照分别缩到不同长边，跑整图 OCR，数读出的有效军衔数。
/// 这是「工作分辨率」这个设计参数直接的经验判据。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('探针：工作分辨率 vs 军衔召回', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    expect(inDir.existsSync(), isTrue, reason: '缺少 replay_in 目录');

    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.jpg'))
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    // 长边目标像素；0 = 不缩放（原图）
    const targets = <int>[0, 1600, 1280, 960, 720, 640, 480];

    final tmp = Directory('${dir.path}/resprobe');
    if (!tmp.existsSync()) tmp.createSync(recursive: true);

    final ocr = OcrService();
    final color = ColorDetector()..saveDebugImages = false;
    final proc = OcrProcessor(colorDetector: color, ocrService: ocr, log: (_) {});

    Rank? rankOf(String raw) {
      final cleaned = CharDeduction.filterToKnownChars(raw);
      if (cleaned.isEmpty) return null;
      final r = RankMapping.fromText(cleaned);
      return r == Rank.unknown ? null : r;
    }

    for (final f in files) {
      final name = f.uri.pathSegments.last;
      final bytes = await f.readAsBytes();
      final orig = await ui.instantiateImageCodec(bytes);
      final of = await orig.getNextFrame();
      final ow = of.image.width;
      final oh = of.image.height;
      final origLong = ow > oh ? ow : oh;

      for (final target in targets) {
        var path = f.path;
        var w = ow;
        var h = oh;

        if (target != 0 && target < origLong) {
          final scale = target / origLong;
          w = (ow * scale).round();
          h = (oh * scale).round();
          final codec = await ui.instantiateImageCodec(bytes,
              targetWidth: w, targetHeight: h);
          final fr = await codec.getNextFrame();
          final png = await fr.image.toByteData(
              format: ui.ImageByteFormat.png);
          final out = File('${tmp.path}/r${target}_$name');
          await out.writeAsBytes(png!.buffer.asUint8List(), flush: true);
          path = out.path;
        }

        var ranks = 0;
        var blocks = 0;
        try {
          final bl = await ocr.processImage(path);
          blocks = bl.length;
          final merged = proc.mergeSpatial(bl);
          for (final b in merged) {
            if (rankOf(b.text as String) != null) ranks++;
          }
        } catch (_) {}

        // ignore: avoid_print
        print('RES|$name|long=$origLong|target=$target|'
            'actual=${w}x$h|blocks=$blocks|ranks=$ranks');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 120)));
}