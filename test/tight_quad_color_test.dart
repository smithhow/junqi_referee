import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_detector.dart';

/// 正确紧四边形的“直接读色”：底色 = 四边形内缩 4–14px 环带中位，
/// 字色 = 有向四边形中心 60% 内去眩光后的异于底色像素中位（原图分辨率）。
///
/// 四边形来自主机原型 `houghquad_final.py`（工作坐标 ×4 = 原图坐标），
/// IoU 0.93–0.97 / recall 96–99%，是本轮“先保证框对，再读色”的基准。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const root = r'D:\junqi_referee\junqi_refereeimages';

  final cases = <({
    String file,
    String piece,
    List<Offset> quad,
    PieceColor bg,
    PieceColor text,
  })>[
    (
      file: 'CAP3699463380476713360.jpg',
      piece: 'blue',
      quad: const [
        Offset(438.5, 797.5),
        Offset(672.6, 1009.0),
        Offset(357.2, 1357.2),
        Offset(118.0, 1118.0),
      ],
      bg: PieceColor.blue,
      text: PieceColor.white,
    ),
    (
      file: 'CAP3699463380476713360.jpg',
      piece: 'yellow',
      quad: const [
        Offset(201.7, 570.3),
        Offset(446.1, 789.9),
        Offset(118.0, 1118.0),
        Offset(-114.0, 886.0),
      ],
      bg: PieceColor.yellow,
      text: PieceColor.green,
    ),
    (
      file: 'CAP794010058739014263.jpg',
      piece: 'blue',
      quad: const [
        Offset(520.0, 764.0),
        Offset(748.4, 975.6),
        Offset(432.4, 1291.6),
        Offset(201.2, 1082.8),
      ],
      bg: PieceColor.blue,
      text: PieceColor.white,
    ),
    (
      file: 'CAP794010058739014263.jpg',
      piece: 'yellow',
      quad: const [
        Offset(273.2, 537.6),
        Offset(514.0, 770.0),
        Offset(199.6, 1084.4),
        Offset(-3.2, 864.8),
      ],
      bg: PieceColor.yellow,
      text: PieceColor.green,
    ),
    (
      file: 'CAP5477317465201779180.jpg',
      piece: 'blue',
      quad: const [
        Offset(594.8, 854.0),
        Offset(830.0, 1051.6),
        Offset(544.0, 1387.6),
        Offset(325.2, 1187.2),
      ],
      bg: PieceColor.blue,
      text: PieceColor.white,
    ),
    (
      file: 'CAP5477317465201779180.jpg',
      piece: 'yellow',
      quad: const [
        Offset(386.4, 659.6),
        Offset(594.8, 854.0),
        Offset(328.8, 1182.8),
        Offset(104.4, 973.2),
      ],
      bg: PieceColor.yellow,
      text: PieceColor.green,
    ),
  ];

  Rect bboxOf(List<Offset> quad) {
    var l = double.infinity, t = double.infinity;
    var r = double.negativeInfinity, b = double.negativeInfinity;
    for (final p in quad) {
      if (p.dx < l) l = p.dx;
      if (p.dy < t) t = p.dy;
      if (p.dx > r) r = p.dx;
      if (p.dy > b) b = p.dy;
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  test('正确紧四边形直接读色：3 张图 6 颗棋子底色+字色全对', () async {
    final det = ColorDetector()..saveDebugImages = false;
    var ok = 0;
    final lines = <String>[];

    for (final c in cases) {
      final path = '$root\\${c.file}';
      expect(File(path).existsSync(), isTrue, reason: '前置：原图需存在');
      final want = '${c.bg.name}/${c.text.name}';
      final res = await det.analyzeColor(
        path,
        bboxOf(c.quad),
        cornerPoints: c.quad,
        trustedTightQuad: true,
      );
      final got = '${res.bgColor.name}/${res.textColor.name}';
      final pass = res.bgColor == c.bg && res.textColor == c.text;
      if (pass) ok++;
      lines.add('${c.file} ${c.piece}: got=$got want=$want pass=$pass');
    }
    for (final line in lines) {
      // ignore: avoid_print
      print(line);
    }
    expect(
      ok,
      cases.length,
      reason: '正确紧四边形应直接读对全部 6 颗，实际 $ok/${cases.length}',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));
}
