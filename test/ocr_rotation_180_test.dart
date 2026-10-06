import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/ocr_rotation.dart';
import 'package:junqi_referee/services/ocr_service.dart';

/// 棋子进入镜头的角度**无法约束**（用户明确要求）。`camera_backup` 那批真值图
/// 全部是 180° 倒置的，正是必测场景。
///
/// 原来的旋转梯 `[45, 90, 135]` **不含 180°**，靠 `ocr_service.dart` 里一句
/// "相信 ML Kit 自身的上下翻转容忍度"的注释兜着——那是未经验证的假设。
/// 本测试把两件事锁住：
/// 1. 梯子里必须包含 180°（契约）
/// 2. `RotationFrame` 在 180° 的坐标映射必须精确（几何）
///
/// 注意：这里只能证明**映射数学正确 + 梯子包含 180°**。
/// "ML Kit 能否读出倒置文字"必须在设备上跑真图才能证明，
/// 那部分由 integration_test 覆盖，不在本文件范围。
void main() {
  group('旋转梯契约', () {
    test('必须覆盖 180°（倒置）', () {
      expect(OcrService.kRotationLadder,
          contains(180.0),
          reason: '倒置是必测场景，不能靠未验证的 ML Kit 容忍度兜底');
    });

    test('必须覆盖斜排区间 30~60°（实测 MISS 组 57% 落在这里）', () {
      final ladder = OcrService.kRotationLadder;
      bool covered(double deg) =>
          ladder.any((a) => (a - deg).abs() <= 22.5);
      for (final d in [30.0, 45.0, 60.0]) {
        expect(covered(d), isTrue, reason: '$d° 附近未被覆盖');
      }
    });

    test('梯子按角度升序、无重复', () {
      final l = OcrService.kRotationLadder;
      for (var i = 1; i < l.length; i++) {
        expect(l[i], greaterThan(l[i - 1]), reason: '梯子必须严格升序以便逐级停止');
      }
    });
  });

  group('RotationFrame 在 180° 的坐标映射', () {
    // 方形裁剪（旋转遍用的是 centerSquareCrop），180° 不改变尺寸
    const srcW = 400.0, srcH = 400.0;
    final f = RotationFrame.rotated(angleDeg: 180, srcW: srcW, srcH: srcH);

    test('尺寸不变', () {
      expect(f.destWidthPx, 400);
      expect(f.destHeightPx, 400);
    });

    test('中心点映回中心点', () {
      final c = Offset(f.destW / 2, f.destH / 2);
      final s = f.destToSrc(c);
      expect(s.dx, closeTo(srcW / 2, 0.01));
      expect(s.dy, closeTo(srcH / 2, 0.01));
    });

    test('左上角 ↔ 右下角（180° 的定义性质）', () {
      final s = f.destToSrc(const Offset(0, 0));
      expect(s.dx, closeTo(srcW, 0.5));
      expect(s.dy, closeTo(srcH, 0.5));
      final s2 = f.destToSrc(Offset(f.destW, f.destH));
      expect(s2.dx, closeTo(0, 0.5));
      expect(s2.dy, closeTo(0, 0.5));
    });

    test('dest→src→dest 往返一致（180° 下 destToSrc 是对合）', () {
      for (final p in const [
        Offset(10, 20), Offset(123, 45), Offset(399, 1), Offset(200, 380),
      ]) {
        final back = f.destToSrc(f.destToSrc(p));
        expect(back.dx, closeTo(p.dx, 0.01));
        expect(back.dy, closeTo(p.dy, 0.01));
      }
    });

    test('矩形映射后宽高不变（180° 只是翻转，不缩放）', () {
      final r = f.destRectToSrc(const Rect.fromLTWH(20, 30, 100, 60));
      expect(r.width, closeTo(100, 0.5));
      expect(r.height, closeTo(60, 0.5));
    });
  });
}