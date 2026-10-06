import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/ocr_rotation.dart';

/// 旋转遍 OCR 的坐标回映射。
///
/// 棋子可以以任意角度入镜（用户明确"不保证与屏幕长边平行或垂直"），
/// 而 ML Kit 中文识别器对大角度倾斜召回很差 —— 实测竖排照片
/// （IMG20261002105257，排长×2）三个通道加起来**一个块都认不出来**（n=0）。
/// 所以要补一遍"把图顺时针转 90° 之后再 OCR"，再把框映射回原图坐标。
///
/// 这里只测纯几何部分（不依赖 ML Kit，主机可跑）。
/// 端到端效果用设备端 48 张全量回放验证。
///
/// 正向关系（已用 numpy.rot90(k=-1) 实测校准，原图 W×H -> 旋转后 H×W）：
///   原 (x, y)  ->  旋转后 (H-1-y, x)
/// 反解（旋转后 -> 原图），本文件要测的就是这个：
///   原 x = 旋转后 y
///   原 y = H-1-旋转后 x
void main() {
  // 真机日志：IMG20261002105209 是 4096x1836 的横图
  const w = 4096.0;
  const h = 1836.0;
  // 旋转后图的尺寸：宽 = h = 1836，高 = w = 4096
  const rw = h;
  const rh = w;

  group('顺时针 90° 坐标回映射', () {
    test('旋转后图的左上角 (0,0) 对应原图左下角 (0, H-1)', () {
      final p = mapPointFromRot90Cw(const Offset(0, 0),
          originalWidth: w, originalHeight: h);
      expect(p.dx, closeTo(0, 0.01));
      expect(p.dy, closeTo(h - 1, 0.01));
    });

    test('旋转后图的右下角 (W-1, H-1) 对应原图右上角 (W-1, 0)', () {
      // 正向：原 (W-1, 0) -> (H-1, W-1) = (1835, 4095)
      final p = mapPointFromRot90Cw(const Offset(rw - 1, rh - 1),
          originalWidth: w, originalHeight: h);
      expect(p.dx, closeTo(w - 1, 0.01));
      expect(p.dy, closeTo(0, 0.01));
    });

    test('原图左上角往返一致', () {
      // 正向：原 (0,0) -> (H-1, 0) = (1835, 0)
      final p = mapPointFromRot90Cw(const Offset(1835, 0),
          originalWidth: w, originalHeight: h);
      expect(p.dx, closeTo(0, 0.01));
      expect(p.dy, closeTo(0, 0.01));
    });

    test('宽高互换：旋转后 60x120 的框映射回原图是 120x60', () {
      final rotated = const Rect.fromLTWH(10, 20, 60, 120);
      final back = mapRectBackFromRot90Cw(rotated,
          originalWidth: w, originalHeight: h);
      expect(back.width, closeTo(120, 0.01));
      expect(back.height, closeTo(60, 0.01));
    });

    test('中心点关系：back.center = (rotated.center.dy, H-1-rotated.center.dx)', () {
      final r = const Rect.fromLTWH(700, 500, 300, 200);
      final back = mapRectBackFromRot90Cw(r,
          originalWidth: w, originalHeight: h);
      expect(back.center.dx, closeTo(r.center.dy, 0.01));
      expect(back.center.dy, closeTo(h - 1 - r.center.dx, 0.01));
    });

    test('合法坐标映射后必定落在原图范围内', () {
      // 旋转后图是 rw x rh，合法的框必须在 [0,rw]x[0,rh] 内
      for (final r in const [
        Rect.fromLTWH(0, 0, 10, 10),
        Rect.fromLTWH(700, 500, 900, 900),
        Rect.fromLTWH(1000, 1500, 1300, 2600),
        Rect.fromLTWH(0, 0, rw, rh),
        Rect.fromLTWH(rw - 10, rh - 10, 10, 10),
      ]) {
        final back = mapRectBackFromRot90Cw(r,
            originalWidth: w, originalHeight: h);
        expect(back.left, greaterThanOrEqualTo(-0.01), reason: '$back');
        expect(back.top, greaterThanOrEqualTo(-0.01), reason: '$back');
        expect(back.right, lessThanOrEqualTo(w + 0.01), reason: '$back');
        expect(back.bottom, lessThanOrEqualTo(h + 0.01), reason: '$back');
      }
    });

    test('越界坐标被夹紧到原图内（防御 ML Kit 偶发越界框）', () {
      // 故意给一个超出旋转后图尺寸的框
      final back = mapRectBackFromRot90Cw(const Rect.fromLTWH(0, 0, 9999, 9999),
          originalWidth: w, originalHeight: h);
      expect(back.left, greaterThanOrEqualTo(-0.01), reason: '$back');
      expect(back.top, greaterThanOrEqualTo(-0.01), reason: '$back');
      expect(back.right, lessThanOrEqualTo(w + 0.01), reason: '$back');
      expect(back.bottom, lessThanOrEqualTo(h + 0.01), reason: '$back');
    });

    test('点映射也被夹紧', () {
      final p = mapPointFromRot90Cw(const Offset(9999, 9999),
          originalWidth: w, originalHeight: h);
      expect(p.dx, inInclusiveRange(0, w));
      expect(p.dy, inInclusiveRange(0, h));
    });
  });
}
