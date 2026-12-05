import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_detector.dart';

import 'fixtures/color_regions.dart';

/// path_provider 在纯测试环境不可用，用假实现指向临时目录
class _FakePathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async {
    return Directory.systemTemp.createTempSync('junqi_region_test').path;
  }
}

PieceColor _color(String name) {
  for (final c in PieceColor.values) {
    if (c.name == name) return c;
  }
  throw ArgumentError('未知颜色 $name');
}

/// 区域级颜色准确率台架 + 性能闸门。
///
/// 用真实原图 + 设备端 OCR 文字框，在主机上跑 [ColorDetector.analyzeColor]，
/// 逐条对比真值（司令=黄底绿字，营长=绿底黄字）。
///
/// 目的有两个：
///  1. 让颜色算法的迭代不依赖 25~30 分钟一轮的设备端回放
///     （`flutter install` 每次都要重跑 gradle）。
///  2. 把"准确率"变成可回归的闸门——Bug-1 就是在底色准确率只有 32% 的状态下
///     被漏掉的，肉眼只看 46 张回放的结果串很难发现。
///
/// 闸门下限来自 2026-10-01 的实测：修好分类器后是 88%（22/25），
/// 留 3 个百分点的余量；任何把准确率打回 60% 以下的改动都会让这里红。
const double kMinBgAccuracy = 0.95;
const double kMinBothAccuracy = 0.95;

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

  final available =
      colorRegionCases.where((c) => resolve(c.image).isNotEmpty).toList();
  // 该台架依赖 toolbox 里的真图（colorRegionRoots）。真图不在时无从评测，
  // 跳过而非失败（避免把"无数据"误报成"准确率回归"）。
  final skipReason = available.length < 20
      ? '真图不在（colorRegionRoots 目录缺失），跳过区域级颜色台架'
      : null;

  test('区域级颜色准确率不低于闸门', () async {
    // ignore: avoid_print
    print('REGION|总数=${colorRegionCases.length} 可跑=${available.length}');
    final det = ColorDetector()..saveDebugImages = false;
    int textOk = 0, bgOk = 0, bothOk = 0, runnable = 0;
    final misses = <String>[];
    for (final c in available) {
      final path = resolve(c.image);
      if (path.isEmpty) continue;
      runnable++;
      final r = await det.analyzeColor(
          path,
          Rect.fromLTRB(
              c.x0.toDouble(), c.y0.toDouble(), c.x1.toDouble(), c.y1.toDouble()));
      final et = _color(c.expectText);
      final eb = _color(c.expectBg);
      final tok = r.textColor == et;
      final bok = r.bgColor == eb;
      if (tok) textOk++;
      if (bok) bgOk++;
      if (tok && bok) {
        bothOk++;
      } else {
        misses.add('${c.image} ${c.rank} '
            'text=${r.textColor.name}/${et.name} bg=${r.bgColor.name}/${eb.name} '
            'box=(${c.x0},${c.y0})-(${c.x1},${c.y1})');
      }
    }
    final bgAcc = runnable == 0 ? 0.0 : bgOk / runnable;
    final bothAcc = runnable == 0 ? 0.0 : bothOk / runnable;
    // ignore: avoid_print
    print('REGION|可跑=$runnable 底色对=$bgOk 字色对=$textOk 全对=$bothOk '
        '底色准确率=${(bgAcc * 100).toStringAsFixed(1)}% '
        '全对率=${(bothAcc * 100).toStringAsFixed(1)}%');
    for (final m in misses) {
      // ignore: avoid_print
      print('REGIONMISS|$m');
    }
    expect(runnable, greaterThanOrEqualTo(20),
        reason: '可跑样本太少，台架失去意义（真图是否还在？）');
    expect(bgAcc, greaterThanOrEqualTo(kMinBgAccuracy),
        reason: '底色准确率跌破闸门。剩余错误见上面 REGIONMISS');
    expect(bothAcc, greaterThanOrEqualTo(kMinBothAccuracy),
        reason: '底色+字色同时正确率跌破闸门。剩余错误见上面 REGIONMISS');
  }, skip: skipReason, timeout: const Timeout(Duration(minutes: 10)));
}
