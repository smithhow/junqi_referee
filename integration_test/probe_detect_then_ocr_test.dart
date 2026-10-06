import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_detector.dart';
import 'package:junqi_referee/utils/char_knowledge.dart';
import 'package:junqi_referee/utils/rank_mapping.dart';

/// 探针 3（不改生产代码）：验证「先检测两颗棋子，再分别 OCR」能否取代
/// 「整图 OCR 再分割」。
///
/// 已确立的事实（51 张实拍照，用户确认真值）
/// ------------------------------------------
/// - 整图 OCR 只有 1 个文本框的照片：25 张（49%）。ML Kit 根本没为第二颗
///   棋子的字返回检测框，后续所有环节都救不回来。
/// - 旋转梯无效：强制打开跑满 104 张，输出与基线 104/104 逐行相同，45 度补出 0 块。
/// - 对已有框做多种裁剪重识别：13 个框只救回 3 个，且多数照片没框可裁。
///
/// 所以瓶颈是文字「检测」，不是「识别」。本探针测另一条路：
/// 用 PieceDetector 找棋子框，对每个框单独 OCR，数能恢复几个军衔。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('探针：先检测两颗棋子再分别 OCR', (WidgetTester tester) async {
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
    void emptyLog(String _) {}

    Rank? rankOf(String raw) {
      final cleaned = CharDeduction.filterToKnownChars(raw);
      if (cleaned.isEmpty) return null;
      final r = RankMapping.fromText(cleaned);
      return r == Rank.unknown ? null : r;
    }

    for (final f in files) {
      final name = f.uri.pathSegments.last;

      late List<PieceRegion> regions;
      try {
        final codec = await ui.instantiateImageCodec(await f.readAsBytes());
        final frame = await codec.getNextFrame();
        final w = frame.image.width.toDouble();
        final h = frame.image.height.toDouble();
        final detector = PieceDetector(log: emptyLog);
        regions = await detector.detectPieceRegions(
          f.path,
          ui.Rect.fromLTWH(w * 0.1, h * 0.1, w * 0.8, h * 0.8),
        );
      } catch (e) {
        // ignore: avoid_print
        print('DETECT|$name|FAIL|$e');
        continue;
      }

      final desc = regions
          .map((r) => '${r.dominantColor.name}@'
              '${r.boundingBox.left.round()},${r.boundingBox.top.round()},'
              '${r.boundingBox.width.round()}x${r.boundingBox.height.round()}')
          .join(',');
      // ignore: avoid_print
      print('DETECT|$name|n=${regions.length}|$desc');

      final found = <String>{};
      for (var i = 0; i < regions.length; i++) {
        final box = regions[i].boundingBox;
        final dw = box.width * 0.20;
        final dh = box.height * 0.20;
        final rr = ui.Rect.fromLTRB(
          (box.left - dw).clamp(0.0, 100000.0),
          (box.top - dh).clamp(0.0, 100000.0),
          (box.right + dw).clamp(0.0, 100000.0),
          (box.bottom + dh).clamp(0.0, 100000.0),
        );

        var got = '-';
        var raw = '';
        for (final pad in [0.20, 0.05, 0.35]) {
          final tw = rr.width * pad;
          final th = rr.height * pad;
          final r2 = ui.Rect.fromLTRB(
            (rr.left - tw).clamp(0.0, 100000.0),
            (rr.top - th).clamp(0.0, 100000.0),
            (rr.right + tw).clamp(0.0, 100000.0),
            (rr.bottom + th).clamp(0.0, 100000.0),
          );
          try {
            final out = await ocr.processImageRegion(f.path, r2);
            for (final o in out) {
              raw = o.text.replaceAll('|', '/');
              final rk = rankOf(o.text);
              if (rk != null) {
                got = rk.label;
                break;
              }
            }
          } catch (_) {}
          if (got != '-') break;
        }
        found.add(got);
        // ignore: avoid_print
        print('BOXOCR|$name|$i|${regions[i].dominantColor.name}|raw=$raw|got=$got');
      }

      final real = found.where((e) => e != '-').toSet();
      // ignore: avoid_print
      print('BOXSUM|$name|regions=${regions.length}|ranksRecovered=${real.length}');
    }
  }, timeout: const Timeout(Duration(minutes: 90)));
}