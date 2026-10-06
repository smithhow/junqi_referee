import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/ocr_processor.dart';

/// A/B 实验专用：与 [replay_all_test.dart] 完全相同，唯一差别是
/// 强制打开 OcrService 的旋转梯（[OcrService.debugForceRotationLadder] = true）。
///
/// 要验证的假设
/// ------------
/// 2026-10-04 实拍照诊断（51 张已确认真值）：
///   - OCR 只读出 1 个军衔：45/51 张（88%）
///   - 读出 2 个时，检出 100% 正确；只读出 1 个时仅 29% 检出两棵
///   - 漏检率 63%
///
/// 本批照片棋子一律约 45° 对角摆放。生产门控是 `!_containsRankPair(merged)`
/// —— 只要已认出一个完整军衔就不再往上试，所以梯子从未被触发，
/// 第二颗棋子的字永远读不到。
///
/// 若本测试把漏检率显著压低，则说明门控条件与故障不匹配，
/// 生产门控应改为「读到的军衔数 < 预期数」也触发。
/// 若无变化，则排除旋转这条线，转查 ML Kit 文字框参数 / 分块策略。
///
/// 生产代码未改行为：那个开关默认 false，仅在此测试里置 true。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('回放（强制旋转梯）', (WidgetTester tester) async {
    OcrService.debugForceRotationLadder = true;
    // ignore: avoid_print
    print('FORCEROT|on');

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
    // 强制每张跑满 1 + 3 通道 + 4 旋转 = 8 遍 OCR，104 张会显著更慢，放宽时限。
  }, timeout: const Timeout(Duration(minutes: 90)));
}