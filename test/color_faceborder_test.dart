import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_detector.dart';

class _FakePathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async {
    return Directory.systemTemp.createTempSync('junqi_faceborder_test').path;
  }
}

/// 出画触发（面到边界）：定位框停在画面内侧（未触边），但**棋子面色**的饱和带
/// 紧贴画面边缘时，`analyzeColor` 应把该侧外扩到边界并走"认准"读取，
/// 从而读对出画子的底色/字色；居中（面色不贴边）的棋子不受影响。
///
/// 四边形用设备探针 `replay_cutdiag_extract.txt` 的**精确定位角点**（非近似）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = _FakePathProvider();

  const root = r'D:\junqi_referee\junqi_refereeimages';
  PieceColor _c(String n) => PieceColor.values.firstWhere((c) => c.name == n);

  test('1252 出画子定位框停在 x≈62（未触边）仍按面色贴边读对 yellow/green', () async {
    final path = '$root\\CAP1252322357370569611.jpg';
    expect(File(path).existsSync(), isTrue);
    final det = ColorDetector()..saveDebugImages = false;
    // 设备探针 piece1（出画黄/绿子）：PRE/POST 未钳制，左缘 x≈61.8（未触边）。
    final quad = [
      const Offset(430.7, 820.8),
      const Offset(109.9, 1170.9),
      const Offset(61.8, 1126.8),
      const Offset(382.6, 776.7),
    ];
    final res = await det.analyzeColor(
      path,
      const Rect.fromLTRB(61.8, 776.7, 430.7, 1170.9),
      cornerPoints: quad,
    );
    // ignore: avoid_print
    print('FACE|1252 out|bg=${res.bgColor.name}|text=${res.textColor.name}');
    expect(res.bgColor, _c('yellow'));
    expect(res.textColor, _c('green'));
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('1252 居中蓝/白子（面色不贴边）不受触发影响，仍读 blue/white', () async {
    final path = '$root\\CAP1252322357370569611.jpg';
    final det = ColorDetector()..saveDebugImages = false;
    final quad = [
      const Offset(655.3, 1026.5),
      const Offset(334.5, 1376.6),
      const Offset(109.9, 1170.9),
      const Offset(430.7, 820.8),
    ];
    final res = await det.analyzeColor(
      path,
      const Rect.fromLTRB(109.9, 820.8, 655.3, 1376.6),
      cornerPoints: quad,
    );
    // ignore: avoid_print
    print('FACE|1252 in|bg=${res.bgColor.name}|text=${res.textColor.name}');
    expect(res.bgColor, _c('blue'));
    expect(res.textColor, _c('white'));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
