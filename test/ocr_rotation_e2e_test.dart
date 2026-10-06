import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/ocr_rotation.dart';

/// 旋转遍「中心方框裁剪 -> 旋转 -> 框回映射原图」整条链路的**端到端**验证。
///
/// 背景：设备端 48 张回放里，旋转遍救回了 9 张 MISS（0 回归），但日志显示
/// 某些回映射出来的框落在了手/背景上（例如 `18-45-05-40` 的框 cy=1833，
/// 而棋子实际在 y≈900~1400）。`RotationFrame.destToSrc` 单独测过，
/// 但"裁剪偏移 + 旋转"合起来是否自洽从没验证过 —— 这里用真实像素验证。
///
/// 方法：找出一块纯色区域（用真实原图里的棋子区域），记录它在**原图**里的
/// 位置；按生产代码的方式裁剪+旋转这块区域；在**旋转后**的图上找到它；
/// 用 [RotationFrame] 映射回原图，检查是否落回原位。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const imgPath = r'D:\junqi_referee\debug_ocr\IMG20261002105257.jpg';

  test('裁剪+旋转+回映射自洽（真实像素）', () async {
    if (!File(imgPath).existsSync()) {
      // ignore: avoid_print
      print('MAPTEST|缺图，跳过');
      return;
    }
    final bytes = await File(imgPath).readAsBytes();
    final frame0 = await (await instantiateImageCodec(bytes)).getNextFrame();
    final img = frame0.image;
    final W = img.width.toDouble();
    final H = img.height.toDouble();
    // ignore: avoid_print
    print('MAPTEST|原图 ${img.width}x${img.height}');

    // 造一个"棋子"标记。**必须放在中心正方形裁剪区内**，否则旋转后就没有它。
    // 1836x4096 的图：裁剪区 x∈[0,1836], y∈[1130,2966]
    final cropForMark = centerSquareCrop(W, H);
    final mark = Rect.fromLTWH(cropForMark.left + 220, cropForMark.top + 320, 90, 90);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(img, Offset.zero, Paint());
    canvas.drawRect(mark, Paint()..color = const Color(0xFFFF00FF));
    final marked = await recorder.endRecording().toImage(img.width, img.height);
    final md = await marked.toByteData(format: ui.ImageByteFormat.rawRgba);
    final mbuf = md!.buffer.asUint8List();

    // 在原图上找品红块的实测包围盒（与标注值比较，确认读取无误）
    Rect? foundInOriginal;
    for (int y = 0; y < img.height && foundInOriginal == null; y++) {
      for (int x = 0; x < img.width; x++) {
        final i = (y * img.width + x) * 4;
        if (mbuf[i] > 240 && mbuf[i + 1] < 15 && mbuf[i + 2] > 240) {
          foundInOriginal = Rect.fromLTWH(x.toDouble(), y.toDouble(), 0, 0);
          break;
        }
      }
    }
    expect(foundInOriginal, isNotNull, reason: '原图上应能找到标记块');
    // ignore: avoid_print
    print('MAPTEST|标记块原点 原图=${foundInOriginal!.topLeft}');

    for (final angle in const [45.0, 90.0, 135.0]) {
      // ---- 完全按生产代码的方式裁剪 + 旋转 ----
      final crop = centerSquareCrop(W, H);
      final rf = RotationFrame.rotated(
          angleDeg: angle, srcW: crop.width, srcH: crop.height);
      final rec2 = ui.PictureRecorder();
      final c2 = Canvas(rec2);
      c2.translate(rf.destW / 2.0, rf.destH / 2.0);
      c2.rotate(angle * math.pi / 180.0);
      c2.drawImageRect(
        marked,
        Rect.fromLTWH(crop.left, crop.top, crop.width, crop.height),
        Rect.fromLTWH(-rf.srcW / 2.0, -rf.srcH / 2.0, rf.srcW, rf.srcH),
        Paint(),
      );
      final rotImg = await rec2.endRecording()
          .toImage(rf.destWidthPx, rf.destHeightPx);
      final rd = await rotImg.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rbuf = rd!.buffer.asUint8List();

      // ---- 在旋转后的图上找标记块的实测包围盒 ----
      double minX = 1e9, minY = 1e9, maxX = -1e9, maxY = -1e9;
      var count = 0;
      for (int y = 0; y < rotImg.height; y++) {
        for (int x = 0; x < rotImg.width; x++) {
          final i = (y * rotImg.width + x) * 4;
          // 旋转会做线性插值，品红会被插值成偏粉，放宽判定
          if (rbuf[i] > 200 && rbuf[i + 1] < 90 && rbuf[i + 2] > 200) {
            if (x < minX) minX = x.toDouble();
            if (y < minY) minY = y.toDouble();
            if (x > maxX) maxX = x.toDouble();
            if (y > maxY) maxY = y.toDouble();
            count++;
          }
        }
      }
      if (count < 20) {
        // ignore: avoid_print
        print('MAPTEST|$angle 标记块被裁出旋转区（count=$count），跳过');
        continue;
      }
      final foundInRotated =
          Rect.fromLTRB(minX, minY, maxX + 1, maxY + 1);
      // ignore: avoid_print
      print('MAPTEST|$angle 旋转图 ${rotImg.width}x${rotImg.height} '
          '标记块=$foundInRotated count=$count');

      // ---- 用 RotationFrame 映射回原图 ----
      final backInCrop = rf.destRectToSrc(foundInRotated);
      final backInOriginal = backInCrop.shift(Offset(crop.left, crop.top));
      // ignore: avoid_print
      print('MAPTEST|$angle 映射回原图=$backInOriginal  '
          '（标注应为 Rect.fromLTRB(${mark.left}, ${mark.top}, '
          '${mark.right}, ${mark.bottom}））');

      // 【成立的保证】中心必须精确落回原位。
      // 旋转 45°/135° 时，旋转后的轴对齐框映射回原图是一个**菱形**，
      // 取轴对齐外接盒必然比原始框大（见下面的膨胀断言），中心仍然正确。
      expect(backInOriginal.center.dx, closeTo(mark.center.dx, 1.0),
          reason: '$angle 中心 x 偏差过大');
      expect(backInOriginal.center.dy, closeTo(mark.center.dy, 1.0),
          reason: '$angle 中心 y 偏差过大');

      if (angle == 90.0) {
        // 90° 是轴对齐的特例，映射回来必须**逐像素对齐**，没有膨胀。
        expect(backInOriginal.left, closeTo(mark.left, 2.0));
        expect(backInOriginal.top, closeTo(mark.top, 2.0));
        expect(backInOriginal.right, closeTo(mark.right, 2.0));
        expect(backInOriginal.bottom, closeTo(mark.bottom, 2.0));
      } else {
        // 【已知缺陷】45°/135° 的轴对齐外接盒会膨胀。
        // 90x90 的方块转 45° 后外接盒是 127x127（=90*sqrt2），
        // 映射回原图的菱形外接盒又比 90 大 —— 实测 179.6。
        // 后果：旋转遍救回的那些图，颜色被判成 blue/white 之类，
        // 因为 analyzeColor 拿到的是被撑大的框，采样跨到了棋子边缘的手/背景。
        // 正确修法是让 analyzeColor 在**定向四边形内**采样（它已有 cornerPoints，
        // 但 k-means 那条路用的是轴对齐框），而不是继续调映射。
        // ignore: avoid_print
        print('MAPTEST|$angle 膨胀: 宽 ${backInOriginal.width} vs ${mark.width}'
            '，高 ${backInOriginal.height} vs ${mark.height}');
        expect(backInOriginal.width,
            greaterThan(mark.width),
            reason: '记录当前膨胀行为，若哪天变成 0 说明修法生效了');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
