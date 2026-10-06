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

/// 一次性探针（不改生产代码）：验证「按块裁剪重识别」能否救回第二颗棋子。
///
/// 已排除的假设
/// ------------
/// 1. 旋转无效：强制打开旋转梯跑满 104 张，输出与基线 104/104 逐行相同，
///    45 度旋转补出 0 个块。
/// 2. 颜色/装配层无责：PieceDetector 区域数与最终产出不耦合（1 个区域也能量出
///    2 颗，2 个区域反而只出 1 颗）。
///
/// 待验证的假设
/// ------------
/// 45/51 张实拍照 OCR 只读出一颗棋子，导致只产出一颗，漏检 63%。
/// 整图上 ML Kit 把手/椅孔/棋子边缘都切成文本块（"X" 69 次、"三" 59、
/// "△" 47、"口" 44），真实文字与垃圾竞争。
/// 若改为按块裁剪再识别，第二颗可能被救回。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('探针：按块裁剪重识别能否救回漏检的棋子', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    expect(inDir.existsSync(), isTrue, reason: '缺少 replay_in 目录');

    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.jpg') || f.path.endsWith('.png'))
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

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
      List<dynamic> blocks;
      try {
        blocks = await ocr.processImage(f.path);
      } catch (e) {
        // ignore: avoid_print
        print('PROBE|$name|OCR_FAIL|$e');
        continue;
      }

      final merged = proc.mergeSpatial(blocks);
      var whole = 0;
      final lost = <dynamic>[];
      for (final b in merged) {
        if (rankOf(b.text as String) != null) {
          whole++;
        } else {
          lost.add(b);
        }
      }
      // ignore: avoid_print
      print('WHOLE|$name|ranks=$whole|lost=${lost.length}');

      for (var i = 0; i < lost.length; i++) {
        final b = lost[i];
        final raw = (b.text as String).replaceAll('|', '/');
        final box = b.boundingBox as ui.Rect;
        var recovered = '-';
        var via = '-';

        final dw = box.width * 0.12;
        final dh = box.height * 0.12;
        final tries = <String, ui.Rect>{
          'asIs': box,
          'pad12': ui.Rect.fromLTRB(box.left - dw, box.top - dh,
              box.right + dw, box.bottom + dh),
          'in10': ui.Rect.fromLTRB(box.left + box.width * 0.10,
              box.top + box.height * 0.10, box.right - box.width * 0.10,
              box.bottom - box.height * 0.10),
          'in22': ui.Rect.fromLTRB(box.left + box.width * 0.22,
              box.top + box.height * 0.22, box.right - box.width * 0.22,
              box.bottom - box.height * 0.22),
        };

        for (final e in tries.entries) {
          final rr = ui.Rect.fromLTRB(
            e.value.left.clamp(0.0, 100000.0),
            e.value.top.clamp(0.0, 100000.0),
            e.value.right.clamp(0.0, 100000.0),
            e.value.bottom.clamp(0.0, 100000.0),
          );
          if (rr.width < 8 || rr.height < 8) continue;
          try {
            final out = await ocr.processImageRegion(f.path, rr);
            for (final o in out) {
              final r2 = rankOf(o.text);
              if (r2 != null) {
                recovered = r2.label;
                via = e.key;
                break;
              }
            }
          } catch (_) {}
          if (recovered != '-') break;
        }

        // ignore: avoid_print
        print('RECOVER|$name|$i|raw=$raw|box='
            '${box.left.round()},${box.top.round()},'
            '${box.width.round()}x${box.height.round()}'
            '|got=$recovered|via=$via');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 90)));
}