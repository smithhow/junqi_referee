import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/seam_detector.dart';
import 'package:junqi_referee/utils/text_region_utils.dart';

class _FakePathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async {
    return Directory.systemTemp.createTempSync('junqi_decouple_test').path;
  }
}

/// 对一颗棋子复刻 `processPhoto`（locatorMode）的颜色路径：
/// 由**邻子 bbox** 推导接缝/邻心，再喂给 `analyzeColor`。
/// 用于锁定 Fix2 解耦：一颗棋子的钳制不得改变**邻子**的采样几何。
Future<PieceColorAnalysis> _analyzeLikeProcessPhoto({
  required String path,
  required List<Offset> corners,
  required Rect otherBox,
}) async {
  final box = _bbox(corners);
  final mid = box.center;
  final left = mid.dx <= otherBox.center.dx ? box : otherBox;
  final right = mid.dx <= otherBox.center.dx ? otherBox : box;
  var splitX = (left.right + right.left) / 2;
  final seam = await SeamDetector().detect(
    imagePath: path,
    box1: box,
    box2: otherBox,
    fullScanArea: box.expandToInclude(otherBox),
  );
  if (seam != null) splitX = seam.splitValue;
  final (scanArea: tightBox, :charCenter1, :charCenter2) =
      computeTextRegionFromGeometry(
    box, corners,
    imageSize: Size(_w!.toDouble(), _h!.toDouble()),
  );
  final myCenter = tightBox.center;
  final det = ColorDetector()..saveDebugImages = false;
  return det.analyzeColor(
    path,
    tightBox,
    cornerPoints: corners,
    adjacentPieceCenter: otherBox.center,
    thisPieceCenter: myCenter,
    splitX: splitX,
    seamLine: seam,
  );
}

double? _w;
double? _h;

Rect _bbox(List<Offset> cs) {
  var x0 = cs[0].dx, x1 = cs[0].dx, y0 = cs[0].dy, y1 = cs[0].dy;
  for (final c in cs) {
    if (c.dx < x0) x0 = c.dx;
    if (c.dx > x1) x1 = c.dx;
    if (c.dy < y0) y0 = c.dy;
    if (c.dy > y1) y1 = c.dy;
  }
  return Rect.fromLTRB(x0, y0, x1, y1);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = _FakePathProvider();

  const root = r'D:\junqi_referee\junqi_refereeimages';
  PieceColor _c(String n) => PieceColor.values.firstWhere((c) => c.name == n);

  test('7940：邻子(A)是否钳制不改变本子(B)的结果——未钳制(真实几何)得真值 yellow/green', () async {
    final path = '$root\\CAP794010058739014263.jpg';
    expect(File(path).existsSync(), isTrue);
    _w = 1440;
    _h = 1920;

    // 设备探针精确角点（replay_cutdiag_extract.txt）。
    // B = 出画的黄/绿子（located[1]），未被钳制。
    final cornersB = [
      const Offset(286.0, 520.6),
      const Offset(512.8, 768.2),
      const Offset(248.9, 1010.0),
      const Offset(22.1, 762.5),
    ];
    // A = 跨子合并框（located[0]），PRE 有负角点，POST 被钳到 x=0。
    final cornersAPre = [
      const Offset(269.6, 524.6),
      const Offset(743.2, 958.5),
      const Offset(435.0, 1294.7),
      const Offset(-38.5, 860.8),
    ];
    final cornersAPost = [
      const Offset(269.6, 524.6),
      const Offset(743.2, 958.5),
      const Offset(435.0, 1294.7),
      const Offset(0.0, 860.8),
    ];

    final withRaw = await _analyzeLikeProcessPhoto(
        path: path, corners: cornersB, otherBox: _bbox(cornersAPre));
    final withClamp = await _analyzeLikeProcessPhoto(
        path: path, corners: cornersB, otherBox: _bbox(cornersAPost));
    // ignore: avoid_print
    print('DECOUPLE|7940|raw=${withRaw.bgColor.name}/${withRaw.textColor.name} '
        'clamped=${withClamp.bgColor.name}/${withClamp.textColor.name}');

    // 未钳制的邻子几何（本修复在 processPhoto 层采用）→ B 得真值。
    expect(withRaw.bgColor, _c('yellow'));
    expect(withRaw.textColor, _c('green'));
    // 钳制后的邻子几何 → 复现 bug（B 翻转），说明"钳制 A 会改 B"的耦合点。
    expect(withClamp.bgColor, _c('green'));
    expect(withClamp.textColor, _c('yellow'));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
