import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/ocr_rotation.dart';

/// 任意角度旋转遍的坐标系。纯几何，主机可测。
///
/// 校准基准：θ=90° 的无裁剪特例必须精确等于
/// `mapPointFromRot90Cw`（后者已用 numpy.rot90(k=-1) 实测确认），
/// 这样通用实现和已验证的 90° 实现在数学上就是同一套。
void main() {
  group('RotationFrame：θ=90° 必须退化成已验证的 90° 映射', () {
    const w = 4096.0;
    const h = 1836.0;
    final f = RotationFrame.rotated(angleDeg: 90, srcW: w, srcH: h);

    test('目标尺寸是 h x w', () {
      expect(f.destWidthPx, h.toInt());
      expect(f.destHeightPx, w.toInt());
    });

    test('点的回映射与 mapPointFromRot90Cw 一致（容差 1.5px）', () {
      // 容差说明：本实现用"中心点 + 连续坐标"，mapPointFromRot90Cw 用
      // "离散像素 (H-1-y, x)"，两者天然差半个像素，1.5px 容差足够。
      for (final p in const [
        Offset(0, 0),
        Offset(1835, 0),
        Offset(0, 4095),
        Offset(1835, 4095),
        Offset(700, 1500),
        Offset(1200, 3300),
      ]) {
        final a = f.destToSrc(p);
        final b = mapPointFromRot90Cw(p, originalWidth: w, originalHeight: h);
        expect(a.dx, closeTo(b.dx, 1.5), reason: 'p=$p');
        expect(a.dy, closeTo(b.dy, 1.5), reason: 'p=$p');
      }
    });
  });

  group('RotationFrame：非 90 倍数角度（45°/135°）', () {
    test('45° 旋转正方形，目标尺寸是 side*sqrt(2)', () {
      final f = RotationFrame.rotated(angleDeg: 45, srcW: 1000, srcH: 1000);
      expect(f.destW, closeTo(1000 * math.sqrt(2), 0.01));
      expect(f.destH, closeTo(1000 * math.sqrt(2), 0.01));
    });

    test('45° 与 135° 目标尺寸相同（都是 |cos|+|sin|）', () {
      final a = RotationFrame.rotated(angleDeg: 45, srcW: 800, srcH: 600);
      final b = RotationFrame.rotated(angleDeg: 135, srcW: 800, srcH: 600);
      expect(a.destW, closeTo(b.destW, 0.01));
      expect(a.destH, closeTo(b.destH, 0.01));
    });

    test('0° 旋转目标尺寸等于源尺寸（退化情形）', () {
      final f = RotationFrame.rotated(angleDeg: 0, srcW: 640, srcH: 480);
      expect(f.destW, closeTo(640, 0.01));
      expect(f.destH, closeTo(480, 0.01));
    });

    test('0° 旋转：中心点映射回中心', () {
      final f = RotationFrame.rotated(angleDeg: 0, srcW: 640, srcH: 480);
      final c = Offset(320, 240);
      final back = f.destToSrc(c);
      expect(back.dx, closeTo(c.dx, 0.5));
      expect(back.dy, closeTo(c.dy, 0.5));
    });

    test('任意角度：目标中心回映射到源中心', () {
      for (final a in const [15.0, 30.0, 45.0, 60.0, 90.0, 135.0, 170.0]) {
        final f = RotationFrame.rotated(angleDeg: a, srcW: 900, srcH: 700);
        final back = f.destToSrc(Offset(f.destW / 2, f.destH / 2));
        expect(back.dx, closeTo(450, 0.5), reason: 'angle=$a');
        expect(back.dy, closeTo(350, 0.5), reason: 'angle=$a');
      }
    });

    test('任意角度：旋转-回映射是刚性变换（保距离）', () {
      final f = RotationFrame.rotated(angleDeg: 45, srcW: 1000, srcH: 1000);
      const d = 200.0;
      final p1 = Offset(300, 300);
      final p2 = Offset(300 + d, 300);
      final b1 = f.destToSrc(p1);
      final b2 = f.destToSrc(p2);
      final distBefore = (p1 - p2).distance;
      final distAfter = (b1 - b2).distance;
      expect(distAfter, closeTo(distBefore, 0.5));
    });

    test('任意角度：回映射后的矩形必定夹紧在源范围内', () {
      for (final a in const [30.0, 45.0, 60.0, 135.0]) {
        final f = RotationFrame.rotated(angleDeg: a, srcW: 1000, srcH: 800);
        for (final r in <Rect>[
          const Rect.fromLTWH(0, 0, 1, 1),
          Rect.fromLTWH(0, 0, f.destW, f.destH),
          Rect.fromLTWH(f.destW / 2, f.destH / 2, 200, 200),
          Rect.fromLTWH(f.destW - 10, f.destH - 10, 20, 20),
        ]) {
          final back = f.destRectToSrc(r);
          expect(back.left, greaterThanOrEqualTo(-0.01), reason: 'a=$a $back');
          expect(back.top, greaterThanOrEqualTo(-0.01), reason: 'a=$a $back');
          expect(back.right, lessThanOrEqualTo(1000.01), reason: 'a=$a $back');
          expect(back.bottom, lessThanOrEqualTo(800.01), reason: 'a=$a $back');
        }
      }
    });
  });

  group('中心正方形裁剪', () {
    test('横图：边长取短边，左右居中', () {
      final r = centerSquareCrop(1240, 2772);
      expect(r.width, closeTo(1240, 0.01));
      expect(r.height, closeTo(1240, 0.01));
      expect(r.center.dx, closeTo(620, 0.01));
      expect(r.center.dy, closeTo(1386, 0.01));
    });

    test('竖图：边长取短边，上下居中', () {
      final r = centerSquareCrop(2772, 1240);
      expect(r.width, closeTo(1240, 0.01));
      expect(r.height, closeTo(1240, 0.01));
      expect(r.center.dy, closeTo(620, 0.01));
    });

    test('正图：裁剪后不变', () {
      final r = centerSquareCrop(1000, 1000);
      expect(r.width, closeTo(1000, 0.01));
      expect(r.left, closeTo(0, 0.01));
      expect(r.top, closeTo(0, 0.01));
    });
  });
}
