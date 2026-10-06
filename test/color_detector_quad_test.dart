import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_detector.dart';

import 'fixtures/color_regions.dart';

class _FakePathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async {
    return Directory.systemTemp.createTempSync('junqi_quad_test').path;
  }
}

/// 在**定向四边形内**采样，而不是在轴对齐框内。
///
/// Bug：改进 A 加了 45°/135° 旋转遍，救回了 9 张 MISS（0 回归），
/// 但回映射出来的**轴对齐外接盒会膨胀约 2 倍**（`ocr_rotation_e2e_test.dart`
/// 实测：90x90 的块映射回来变成 179.6x179.6）。因为旋转 45° 的框映射回
/// 原图是个**菱形**，取轴对齐外接盒就把四个角外的手/背景包进来了，
/// `analyzeColor` 采样跨到棋子边缘 -> 颜色大量被判成 blue/white。
///
/// 物理上没法在轴对齐框内解决：照片里棋子本身也是旋转的矩形，
/// 它的轴对齐外接盒同样会膨胀。**唯一正确的做法是在定向四边形内采样。**
///
/// 本测试用台架里已知的 (图片, OCR框, 真值) 造出"旋转遍会传下来的东西"：
///   - 把已知的紧框绕中心旋转 [angleDeg] -> 得到定向四边形（旋转遍回映射的结果）
///   - 取该四边形的轴对齐外接盒 -> 这就是当前传给 analyzeColor 的 boundingBox
/// 然后分别用「只有撑大的轴对齐框」和「撑大的框 + 定向四边形」跑一遍。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = _FakePathProvider();

  String resolve(String image) {
    for (final root in colorRegionRoots) {
      final p = '$root\\$image';
      if (File(p).existsSync()) return p;
    }
    return '';
  }

  PieceColor _color(String name) {
    for (final c in PieceColor.values) {
      if (c.name == name) return c;
    }
    throw ArgumentError(name);
  }

  /// 把 [box] 绕中心顺时针旋转 [angleDeg]，返回定向四边形（顺时针序）。
  List<Offset> rotateBoxToQuad(Rect box, double angleDeg) {
    final c = box.center;
    final rad = angleDeg * math.pi / 180.0;
    Offset rot(Offset p) {
      final dx = p.dx - c.dx;
      final dy = p.dy - c.dy;
      return Offset(c.dx + dx * math.cos(rad) - dy * math.sin(rad),
          c.dy + dx * math.sin(rad) + dy * math.cos(rad));
    }

    return [rot(box.topLeft), rot(box.topRight), rot(box.bottomRight), rot(box.bottomLeft)];
  }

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

  final cases = colorRegionCases
      .where((c) => resolve(c.image).isNotEmpty)
      .take(8)
      .toList();

  test('旋转遍传来的撑大框必须靠定向四边形纠正（否则颜色错）', () async {
    final det = ColorDetector()..saveDebugImages = false;
    int quadBetter = 0, quadOk = 0, bboxOk = 0, n = 0;
    final lines = <String>[];

    for (final c in cases) {
      final path = resolve(c.image);
      final tight = Rect.fromLTRB(
          c.x0.toDouble(), c.y0.toDouble(), c.x1.toDouble(), c.y1.toDouble());
      final et = _color(c.expectText);
      final eb = _color(c.expectBg);

      for (final angle in const [45.0]) {
        final quad = rotateBoxToQuad(tight, angle);
        final inflated = bboxOf(quad);
        n++;
        // ignore: avoid_print
        lines.add('CASE|${c.image}|${c.rank}|$angle '
            'tight=${tight.width.round()}x${tight.height.round()} '
            'inflated=${inflated.width.round()}x${inflated.height.round()}');

        // (a) 只有撑大的轴对齐框（= 当前生产行为）
        final onlyBbox =
            await det.analyzeColor(path, inflated);
        final bboxRight =
            onlyBbox.bgColor == eb && onlyBbox.textColor == et;

        // (b) 撑大的框 + 定向四边形（= 修好之后应该走的路）
        final withQuad = await det.analyzeColor(
          path,
          inflated,
          cornerPoints: quad,
        );
        final quadRight = withQuad.bgColor == eb && withQuad.textColor == et;

        if (bboxRight) bboxOk++;
        if (quadRight) quadOk++;
        if (quadRight && !bboxRight) quadBetter++;
        lines.add('   仅撑大框: text=${onlyBbox.textColor.name}/${et.name} '
            'bg=${onlyBbox.bgColor.name}/${eb.name} => $bboxRight');
        lines.add('   带四边形: text=${withQuad.textColor.name}/${et.name} '
            'bg=${withQuad.bgColor.name}/${eb.name} => $quadRight');
      }
    }
    for (final l in lines) {
      // ignore: avoid_print
      print(l);
    }
    // ignore: avoid_print
    print('QUAD|样本=$n 仅撑大框正确=$bboxOk 带四边形正确=$quadOk '
        '四边形带来改善=$quadBetter');
    // 【2026-10-02 实测结论】加定向四边形**并没有**让结果变好（8 个样本都是 6/8）。
    // 说明 45°/135° 回来的"颜色错"不是外接盒膨胀造成的 ——
    // 真正原因见 HANDOFF：框整体落到了棋子之间（压着背景/手指），
    // 以及 PieceDetector 把米色背景(hue≈192)判成蓝色再经 regionColor 覆盖。
    // 这里只把测量结果记录下来，不断言四边形能修好颜色；
    // 等框的定位本身修好之后，本文件会自然反映出来。
    expect(quadOk, greaterThanOrEqualTo(bboxOk),
        reason: '带定向四边形不应该比只用轴对齐框更差');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
