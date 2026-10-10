import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';

/// A/B 实验组：用定位器给出的两颗棋子，替代整图 OCR 的分割结果。
///
/// 颜色走定位器 quad 路径（`analyzeColor` + 各自角点），并做**轮廓互斥采样**：
/// 分析一颗时把另一颗已定位轮廓作为 `siblingQuads` 传入，剔除落在其内的像素，
/// 避免重叠矩形互相污染底色/文字色（`processPhoto` 的 locatorMode 颜色路径
/// 就是同样的 quad analyzeColor，无后续覆盖，故此口径等同端到端）。
///
/// 输出与 replay_all_test.dart 同格式（REPLAY|name|n=..|rank/bg/text,...），
/// 以便直接用 tools/replay_verify.ps1 核验。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('回放（定位器路径）', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final ocr = OcrService();
    final color = ColorDetector()..saveDebugImages = false;
    final locator = PieceLocator(ocr: ocr, log: (_) {});

    for (final f in files) {
      final name = f.uri.pathSegments.last;
      try {
        final located = await locator.locate(f.path);

        final desc = <String>[];
        for (var i = 0; i < located.length; i++) {
          final p = located[i];
          final cs = p.rect.corners();
          final corners = cs.map((c) => ui.Offset(c.$1, c.$2)).toList();
          final bbox = _bbox(p.rect);

          // 其余已定位棋子作为兄弟轮廓（每颗 = 其 4 个定向角点）。
          final siblingQuads = <List<ui.Offset>>[];
          for (var j = 0; j < located.length; j++) {
            if (j == i) continue;
            final q = located[j];
            siblingQuads.add(
                q.rect.corners().map((c) => ui.Offset(c.$1, c.$2)).toList());
          }

          final analysis = await color.analyzeColor(
            f.path,
            bbox,
            cornerPoints: corners,
            siblingQuads: siblingQuads.isEmpty ? null : siblingQuads,
          );
          desc.add('${p.rank.name}/${analysis.bgColor.name}/${analysis.textColor.name}');
        }
        // ignore: avoid_print
        print('REPLAY|$name|n=${located.length}|${desc.join(',')}');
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