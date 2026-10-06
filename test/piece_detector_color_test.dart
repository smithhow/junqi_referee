import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/piece_detector.dart';

/// D2a：`PieceDetector` 的颜色命名必须与 `ColorClassifier` 统一。
///
/// Bug 现场（`Screenshot_2026-06-28-18-45-05-40`，设备端 color_log.txt）：
///   analyzeColor 采到的是米色/灰青背景 `bgH=192 S=0.17 V=0.70 RGB=148/170/174`
///   PieceDetector: found 2 regions (蓝色@Rect(166,1521,1013,2108), 白色@…)
///   最终结果       : battalionCommander/**blue**/white
///
/// 根因：`PieceDetector._classifyPieceColor` 是工程里**第二套独立的颜色命名**，
/// 用硬色相带 `hue >= 165 && hue < 260 → blue`，把米色背景判成蓝色；
/// 随后 `ocr_processor` 的 `regionColor` 就近覆盖把底色改成了 blue。
/// `ColorClassifier` 用的是 R/G 通道序（实测 0% 双向误判），两者必须统一。
void main() {
  const img = r'D:\junqi_referee\camera_backup\Screenshot_2026-06-28-18-45-05-40_24284f75eb70577218a96e3354e9b7e4.jpg';

  test('米色/灰青背景（hue≈192）不得被判成蓝色', () async {
    if (!File(img).existsSync()) {
      // ignore: avoid_print
      print('DETECT|缺图，跳过');
      return;
    }
    final det = PieceDetector(log: (String s) {
      // ignore: avoid_print
      if (s.contains('color=')) print('DETECT|$s');
    });
    final regions = await det.detectPieceRegions(
        img, const Rect.fromLTWH(0, 0, 1240, 2772));

    // ignore: avoid_print
    print('DETECT|区域数=${regions.length}');
    for (final r in regions) {
      // ignore: avoid_print
      print('DETECT|  ${r.dominantColor.name} hue=${r.hue.toStringAsFixed(0)} '
          'sat=${r.saturation.toStringAsFixed(2)} val=${r.value.toStringAsFixed(2)} '
          'area=${r.area.round()} ${r.boundingBox}');
    }
    final blues =
        regions.where((r) => r.dominantColor == PieceColor.blue).toList();
    expect(blues, isEmpty,
        reason: '这张图的米色背景(hue≈192)被误判成蓝色：'
            '${blues.map((b) => "${b.dominantColor.name} hue=${b.hue.toStringAsFixed(0)}").toList()}');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
