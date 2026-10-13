import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_detector.dart';

class _FakePathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async {
    return Directory.systemTemp.createTempSync('junqi_cutedge_test').path;
  }
}

/// 出画棋子的"认准"读取（diag-cutedge-full.md）：棋子探出画面边界时，
/// `analyzeColor` 应对**可见面**做底色内环带 + 去眩光中心字色读取，
/// 而不是沿用"外框边界一圈 = 底色"的 quad-shrink 前提。
///
/// 用 10 张出画照片中的 2 张（可见面 bbox 来自 diag-cutedge-full.md），
/// 以"触到左边界的可见面四边形"喂 `cornerPoints`，断言得到真值：
/// 8113/9401 的出画子 = yellow 底 / green 字。
/// 注：这里用轴对齐可见面 bbox 近似真实（旋转）四角；设备上用的是定位器给出
/// 的精确四边形，故完整验证以设备回放为准（本测试锁定"出画覆盖路径生效"）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = _FakePathProvider();

  const root = r'D:\junqi_referee\junqi_refereeimages';
  final cases = <(String, int, int, int, int)>[
    // (file, visible-bbox l,t,r,b) —— 出画子可见面（左边被画面截断）
    ('CAP8113331535553806657.jpg', 0, 568, 464, 1064),
    ('CAP794010058739014263.jpg', 0, 572, 456, 1060),
  ];

  PieceColor _color(String name) =>
      PieceColor.values.firstWhere((c) => c.name == name);

  test('触到画面边界的出画子能按可见面读对底色+字色（yellow/green）', () async {
    final det = ColorDetector()..saveDebugImages = false;
    var correct = 0;
    final lines = <String>[];

    for (final (file, l, t, r, b) in cases) {
      final path = '$root\\$file';
      expect(File(path).existsSync(), isTrue, reason: '前置：原图需存在');
      // 可见面四边形（触左边界）：TL/TR/BR/BL
      final quad = [
        Offset(l.toDouble(), t.toDouble()),
        Offset(r.toDouble(), t.toDouble()),
        Offset(r.toDouble(), b.toDouble()),
        Offset(l.toDouble(), b.toDouble()),
      ];
      final res = await det.analyzeColor(
        path,
        Rect.fromLTRB(l.toDouble(), t.toDouble(), r.toDouble(), b.toDouble()),
        cornerPoints: quad,
      );
      final ok = res.bgColor == _color('yellow') && res.textColor == _color('green');
      if (ok) correct++;
      lines.add('$file: bg=${res.bgColor.name} text=${res.textColor.name} => $ok');
    }
    for (final l in lines) {
      // ignore: avoid_print
      print(l);
    }
    expect(correct, cases.length,
        reason: '全部出画子都应读对 yellow/green，实际 $correct/${cases.length}');
  }, timeout: const Timeout(Duration(minutes: 10)));
}