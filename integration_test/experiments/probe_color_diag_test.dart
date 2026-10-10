// 探针：颜色管线全链路诊断（只采集证据，不改行为）。
//
// 对 3 张已知失败照片，dump 每颗已定位棋子的：
//   located rect 四角 / bbox -> ColorDetector.debugSink 吐出的
//   path+采样像素数 -> 簇中位数(captured) -> 反漂移后中位数 -> 投票 -> 胜出，
//   以及最终 analyzeColor 返回的 textColor/bgColor。
//
// 输出行格式：CDIAG|<photo>|piece<i>|<rank>|<payload>
// 真值来自 51 张 A/B 真值表（硬编码在 _truth，便于人工对账）。
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';

// ignore: avoid_print
void _p(Object o) => print(o);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // 真值（51 张 A/B 真值表）。
  const truth = <String, String>{
    'CAP1252322357370569611.jpg': 'blue/white + yellow/green',
    'CAP171588892023284886.jpg': 'blue/white + yellow/green',
    'CAP4736614673282129686.jpg': 'blue/white + white/red',
  };

  testWidgets('颜色管线诊断转储', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    final ocr = OcrService();

    for (final entry in truth.entries) {
      final name = entry.key;
      final path = '${inDir.path}/$name';
      if (!File(path).existsSync()) {
        _p('CDIAG|$name|MISSING');
        continue;
      }
      _p('CDIAG|$name|TRUTH|${entry.value}');

      final loc = PieceLocator(ocr: ocr, log: (_) {});
      late List<LocatedPiece> pieces;
      try {
        pieces = await loc.locate(path);
      } catch (e) {
        _p('CDIAG|$name|LOCATE_FAIL|$e');
        continue;
      }
      _p('CDIAG|$name|located=${pieces.length}');

      final det = ColorDetector();
      for (var i = 0; i < pieces.length; i++) {
        final p = pieces[i];
        final cs = p.rect.corners();
        final corners = cs.map((c) => Offset(c.$1, c.$2)).toList();
        final bbox = _bboxOf(p.rect);
        final cornerStr = cs
            .map((c) => '${c.$1.toStringAsFixed(1)},${c.$2.toStringAsFixed(1)}')
            .join(';');
        _p('CDIAG|$name|piece$i|${p.rank.label}|rawText=${p.rawText}'
            '|rect=$cornerStr'
            '|bbox=${bbox.left.toStringAsFixed(1)},${bbox.top.toStringAsFixed(1)},'
            '${bbox.right.toStringAsFixed(1)},${bbox.bottom.toStringAsFixed(1)}');

        ColorDetector.debugSink =
            (s) => _p('CDIAG|$name|piece$i|${p.rank.label}|$s');
        final res = await det.analyzeColor(path, bbox, cornerPoints: corners);
        ColorDetector.debugSink = null;

        _p('CDIAG|$name|piece$i|${p.rank.label}|RESULT text=${res.textColor.name}'
            '|bg=${res.bgColor.name}|glare=${res.glareRatio.toStringAsFixed(3)}');
      }
    }
    ColorDetector.debugSink = null;
  }, timeout: const Timeout(Duration(minutes: 90)));
}

// LocatedPiece.rect 是 RectCandidate（原图坐标），取四角包围盒得到轴对齐矩形。
Rect _bboxOf(RectCandidate r) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final c in cs) {
    if (c.$1 < x0) x0 = c.$1;
    if (c.$1 > x1) x1 = c.$1;
    if (c.$2 < y0) y0 = c.$2;
    if (c.$2 > y1) y1 = c.$2;
  }
  return Rect.fromLTRB(x0, y0, x1, y1);
}
