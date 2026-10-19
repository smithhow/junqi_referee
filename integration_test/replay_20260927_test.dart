import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/models/recognized_piece.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/ocr_processor.dart';
import 'package:junqi_referee/services/piece_assembler.dart';

/// 设备端回放：把 2026-09-27 10:48 那轮当场的原图，喂进当前代码的
/// 完整流程（真实 ML Kit OCR → processPhoto → PieceAssembler），
/// 验证"连长/营长互换"缺陷是否已修复。
///
/// 需先把原图推送进 App 目录（见运行脚本），文件名 replay_1048_{0,1,2}.png。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('回放 2026-09-27 10:48 原图：应识别出 连长 + 营长（旧逻辑为连长+连长）',
      (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final names = [
      'replay_1048_0.png',
      'replay_1048_1.png',
      'replay_1048_2.png',
    ];

    final ocr = OcrService();
    final color = ColorDetector()..saveDebugImages = false;
    final proc = OcrProcessor(colorDetector: color, ocrService: ocr, log: (_) {});
    // 旧整图分块基线：显式关闭定位器（生产默认已开启）。
    OcrProcessor.debugUsePieceLocator = false;

    final allPieces = <RecognizedPiece>[];
    for (int i = 0; i < names.length; i++) {
      final f = File('${dir.path}/${names[i]}');
      expect(f.existsSync(), isTrue, reason: '缺少回放图片 ${names[i]}');
      final codec = await ui.instantiateImageCodec(await f.readAsBytes());
      final frame = await codec.getNextFrame();
      final imageWidth = frame.image.width;
      final imageHeight = frame.image.height;

      final blocks = await ocr.processImage(f.path);
      final merged = proc.mergeSpatial(blocks);
      final res = await proc.processPhoto(
        imagePath: f.path,
        photoIdx: i,
        ocrResults: merged,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
      );
      allPieces.addAll(res.pieces);
    }

    final assembly = await PieceAssembler.assemble(
      allPieces: allPieces,
      colorDetector: color,
      debugMode: false,
      log: (_) {},
    );

    expect(assembly, isNotNull, reason: '装配不应为 null');
    final ranks = {assembly!.piece1.rank, assembly.piece2.rank};
    expect(ranks.contains(Rank.battalionCommander), isTrue,
        reason: '应识别出营长（旧逻辑误读为连长），实际=$ranks');
    expect(ranks.contains(Rank.companyCommander), isTrue,
        reason: '应识别出连长，实际=$ranks');
  });
}