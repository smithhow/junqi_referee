import 'dart:io';
import 'dart:ui' as ui;
import 'dart:ui' show Offset, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/ocr_processor.dart';
import 'package:junqi_referee/utils/char_knowledge.dart';
import 'package:junqi_referee/utils/rank_mapping.dart';

/// A/B 实验：多尺度 OCR 合并。
///
/// 依据（探针 4，51 张实拍照）
/// --------------------------
/// 单档工作分辨率读出「2 个军衔」的比例最高只有 21/51，且非单调
/// （720 档仅 13/51，比 480/640 差）。但**多档并集**：
///   [480,640,1600]        -> 40/51 (78%)
///   [原图,480,640,1600]    -> 43/51 (84%)
///   全部 7 档              -> 47/51 (92%)
/// 说明卡点是"只用了单一分辨率"，不是 ML Kit 不具备识别能力。
///
/// 本测试把 [original, 640, 1600] 三档的 OCR 结果合并（坐标映射回原图空间），
/// 再走原有 mergeSpatial -> processPhoto，与单档基线做端到端对比。
///
/// 关键风险：多档会带进重复块。若不去重，同一块被计两次会造成过检。
/// 这里先按「文本相同且包围盒高度重叠」去重，再看端到端 PASS/WRONG。
/// 文本能否解析出合法军衔（与生产同口径，开放判定，不特殊化任何军衔）。
Rank? _rankOf(String raw) {
  final cleaned = CharDeduction.filterToKnownChars(raw);
  if (cleaned.isEmpty) return null;
  final r = RankMapping.fromText(cleaned);
  return r == Rank.unknown ? null : r;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('回放（多尺度合并）', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    expect(inDir.existsSync(), isTrue, reason: '缺少 replay_in 目录');

    // 只跑有真值标注的 51 张实拍照：既避免 harness 超时，也让结果可直接核验。
    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.jpg') || f.path.endsWith('.png'))
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final tmp = Directory('${dir.path}/multiscale');
    if (!tmp.existsSync()) tmp.createSync(recursive: true);

    final ocr = OcrService();
    final color = ColorDetector()..saveDebugImages = false;
    final proc = OcrProcessor(colorDetector: color, ocrService: ocr, log: (_) {});
    // 旧整图分块基线：显式关闭定位器（生产默认已开启）。
    OcrProcessor.debugUsePieceLocator = false;

    // 目标长边；1.0 表示原图
    const scaleTargets = <int>[0, 640, 1600];

    RecognizedText scaleBlock(RecognizedText b, double k) {
      Rect s(Rect r) => Rect.fromLTRB(
          r.left * k, r.top * k, r.right * k, r.bottom * k);
      List<Offset>? sp(List<Offset>? ps) =>
          ps?.map((o) => Offset(o.dx * k, o.dy * k)).toList();
      return RecognizedText(
        text: b.text,
        boundingBox: s(b.boundingBox),
        cornerPoints: sp(b.cornerPoints),
        confidence: b.confidence,
        elementCorners:
            b.elementCorners?.map((l) => sp(l)!).toList(),
      );
    }

    double iou(Rect a, Rect b) {
      final l = a.left > b.left ? a.left : b.left;
      final t = a.top > b.top ? a.top : b.top;
      final r = a.right < b.right ? a.right : b.right;
      final bo = a.bottom < b.bottom ? a.bottom : b.bottom;
      if (r <= l || bo <= t) return 0;
      final inter = (r - l) * (bo - t);
      return inter / (a.width * a.height + b.width * b.height - inter);
    }

    /// 去重：**只看几何**，不看文本。
    ///
    /// 迭代记录（51 张实拍照，真值已确认）：
    ///   v1「文本相同 且 IoU>0.5」：漏检 7/51，过检 28/51
    ///        —— 不同尺度对同一块的读法不同（"排长"/"排"/"排长,"），
    ///           文本相等条件使去重失效，同一颗被计成多颗。
    ///   v2「忽略文本，IoU>0.6」  ：漏检 20/51，过检 11/51
    ///        —— 阈值太狠，把相邻的两颗也合并了，漏检反弹。
    ///   v3「忽略文本，IoU>0.85」（当前）：同一尺度重复块的框几乎重合（IoU 0.9+），
    ///        相邻两颗的紧贴框 IoU 很低，0.85 才分得开。
    ///
    /// 保留优先序：能读出合法军衔的 > 置信度高的。
    List<RecognizedText> dedup(List<RecognizedText> bs) {
      final out = <RecognizedText>[];
      for (final b in bs) {
        var merged = false;
        for (var i = 0; i < out.length; i++) {
          if (iou(out[i].boundingBox, b.boundingBox) > 0.85) {
            final oRanked = _rankOf(out[i].text) != null;
            final nRanked = _rankOf(b.text) != null;
            if (nRanked && !oRanked) {
              out[i] = b;
            } else if (oRanked == nRanked && b.confidence > out[i].confidence) {
              out[i] = b;
            }
            merged = true;
            break;
          }
        }
        if (!merged) out.add(b);
      }
      return out;
    }

    for (final f in files) {
      final name = f.uri.pathSegments.last;
      try {
        final bytes = await f.readAsBytes();
        final oc = await ui.instantiateImageCodec(bytes);
        final of = await oc.getNextFrame();
        final ow = of.image.width;
        final oh = of.image.height;
        final origLong = ow > oh ? ow : oh;

        final all = <RecognizedText>[];
        for (final target in scaleTargets) {
          if (target == 0 || target >= origLong) {
            final bl = await ocr.processImage(f.path);
            all.addAll(bl.cast<RecognizedText>());
            continue;
          }
          final k = target / origLong;
          final tw = (ow * k).round();
          final th = (oh * k).round();
          final codec = await ui.instantiateImageCodec(bytes,
              targetWidth: tw, targetHeight: th);
          final fr = await codec.getNextFrame();
          final png =
              await fr.image.toByteData(format: ui.ImageByteFormat.png);
          final out = File('${tmp.path}/s${target}_$name');
          await out.writeAsBytes(png!.buffer.asUint8List(), flush: true);
          final bl = await ocr.processImage(out.path);
          final back = 1.0 / k;
          all.addAll(bl.cast<RecognizedText>().map((b) => scaleBlock(b, back)));
        }

        final merged = proc.mergeSpatial(dedup(all));
        final res = await proc.processPhoto(
          imagePath: f.path,
          photoIdx: 0,
          ocrResults: merged,
          imageWidth: ow,
          imageHeight: oh,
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
  }, timeout: const Timeout(Duration(minutes: 120)));
}