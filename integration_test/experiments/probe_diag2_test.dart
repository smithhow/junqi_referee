// 诊断探针 2（只采集证据，不改行为）：颜色链路 + 军衔 OCR 试次。
//
// 针对 color-gradient 修复后仍失败的照片，逐颗已定位棋子 dump：
//  A) 颜色链路：located 四角 / 兄弟轮廓四角（看两 quad 是否仍重叠）、
//     path(quad/fallback)、采样簇中位数(captured)、反漂移后中位数(dedrifted)、
//     文字/底色投票与胜出、以及 analyzeColor 最终返回的 text/bg(RESULT)。
//     行格式：CDIAG|<photo>|p<i>|<payload>
//  B) 军衔 OCR 试次：复刻 locate 的 scan 裁剪（bbox 外扩 12% 最大边，原图坐标），
//     跑 shrinkRatio 0/0.15/0.25，打印每试次全部识别文本。
//     行格式：RANK|<photo>|p<i>|trial=<sh>|texts=[...]
//
// 真值硬编码自 D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv。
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

  // 真值（来自 replay_truth_real.csv，rank/bg/text 成对、以 ; 分隔）。
  const truth = <String, String>{
    // ===== 仅颜色错 =====
    'CAP171588892023284886.jpg':
        'platoonCommander/blue/white;platoonCommander/yellow/green',
    'CAP4736614673282129686.jpg':
        'platoonCommander/blue/white;platoonCommander/white/red',
    'CAP5477317465201779180.jpg':
        'platoonCommander/blue/white;platoonCommander/yellow/green',
    'CAP6376833910625444179.jpg':
        'platoonCommander/blue/white;platoonCommander/yellow/green',
    // ===== 军衔错 =====
    'CAP1471578141285385577.jpg':
        'commander/yellow/green;battalionCommander/green/yellow',
    'CAP4128584716829488826.jpg':
        'commander/yellow/green;battalionCommander/green/yellow',
    'CAP5044189440407508075.jpg':
        'commander/yellow/green;battalionCommander/green/yellow',
    'CAP5402836410673998358.jpg':
        'commander/yellow/green;battalionCommander/green/yellow',
    'CAP7668362899832965431.jpg':
        'commander/yellow/green;battalionCommander/green/yellow',
    'CAP9153206585857287287.jpg':
        'commander/yellow/green;battalionCommander/green/yellow',
    'CAP9214872402364582111.jpg':
        'commander/yellow/green;battalionCommander/green/yellow',
  };

  testWidgets('诊断2：颜色链路 + 军衔 OCR 试次', (WidgetTester tester) async {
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

      // 原图尺寸（军衔试次 scan 裁剪 clamp 用）。
      final imgBytes = File(path).readAsBytesSync();
      final codec = await instantiateImageCodec(imgBytes);
      final frame = await codec.getNextFrame();
      final iw = frame.image.width.toDouble();
      final ih = frame.image.height.toDouble();

      final det = ColorDetector()..saveDebugImages = false;

      for (var i = 0; i < pieces.length; i++) {
        final p = pieces[i];
        final cs = p.rect.corners();
        final corners = cs.map((c) => Offset(c.$1, c.$2)).toList();
        final bbox = _bboxOf(p.rect);

        final siblingQuads = <List<Offset>>[];
        for (var j = 0; j < pieces.length; j++) {
          if (j == i) continue;
          siblingQuads
              .add(pieces[j].rect.corners().map((c) => Offset(c.$1, c.$2)).toList());
        }

        final cornerStr = cs
            .map((c) => '${c.$1.toStringAsFixed(1)},${c.$2.toStringAsFixed(1)}')
            .join(';');
        final sibStr = siblingQuads
            .map((q) => q
                .map((c) => '${c.dx.toStringAsFixed(1)},${c.dy.toStringAsFixed(1)}')
                .join(';'))
            .join(' || ');
        _p('CDIAG|$name|p$i|rank=${p.rank.label}|rawText=${p.rawText}'
            '|corners=$cornerStr|sib=$sibStr');

        ColorDetector.debugSink = (s) => _p('CDIAG|$name|p$i|$s');
        final res = await det.analyzeColor(path, bbox,
            cornerPoints: corners,
            siblingQuads: siblingQuads.isEmpty ? null : siblingQuads);
        ColorDetector.debugSink = null;

        _p('CDIAG|$name|p$i|RESULT text=${res.textColor.name}'
            '|bg=${res.bgColor.name}|glare=${res.glareRatio.toStringAsFixed(3)}');

        // ===== 军衔 OCR 试次：复刻 locate 的 scan 裁剪 =====
        final pad = 0.12 *
            (p.rect.sideA > p.rect.sideB ? p.rect.sideA : p.rect.sideB);
        final scan = Rect.fromLTRB(
          (bbox.left - pad).clamp(0.0, iw),
          (bbox.top - pad).clamp(0.0, ih),
          (bbox.right + pad).clamp(0.0, iw),
          (bbox.bottom + pad).clamp(0.0, ih),
        );
        _p('RANK|$name|p$i|locatedRank=${p.rank.name}'
            '(${p.rank.label})|rawText=${p.rawText}'
            '|scan=${scan.left.toStringAsFixed(1)},${scan.top.toStringAsFixed(1)},'
            '${scan.right.toStringAsFixed(1)},${scan.bottom.toStringAsFixed(1)}');
        for (final sh in const [0.0, 0.15, 0.25]) {
          List<RecognizedText> out;
          try {
            out = await ocr.processImageRegion(path, scan, shrinkRatio: sh);
          } catch (e) {
            _p('RANK|$name|p$i|trial=$sh|error=$e');
            continue;
          }
          final texts = out.map((o) => '"${o.text}"').join(',');
          _p('RANK|$name|p$i|trial=$sh|n=${out.length}|texts=[$texts]');
        }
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
