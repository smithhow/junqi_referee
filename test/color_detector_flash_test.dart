import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_detector.dart';

/// path_provider 在纯测试环境不可用，用假实现指向临时目录
class _FakePathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async {
    return Directory.systemTemp.createTempSync('junqi_color_test').path;
  }
}

/// Bug-1 定点回归：闪光把黄底冲淡成"高亮低饱和"，底色被判成 white。
///
/// 用真实原图 + 设备端 OCR 文字框在主机上跑 [ColorDetector.analyzeColor]。
/// 面上准确率闸门在 `color_region_accuracy_test.dart`；这里按名字钉住几个
/// 曾经明确判错的样本，避免"总体没变差但这几个又错了"被平均数掩盖。
///
/// 不放"绿底黄字"用例：它曾断言"primary（亮度分离）应该被保留"，那个假设被实测
/// 否掉了——`22-14-37`、`07-09-19` 的营长块上 primary 会自信地判反，必须让
/// `_recoverByHue` 接管才正确。绿底黄字的覆盖交给台架。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = _FakePathProvider();

  // (说明, 路径, OCR 文字框)
  const cases = <List<Object>>[
    [
      '闪光冲淡的黄底不得判成白底（2026-10-01 首发失效图）',
      r'D:\junqi_referee\debug_ocr\IMG20261001160408.jpg',
      Rect.fromLTRB(490, 1562, 940, 2004),
    ],
    [
      '18-45-22：闪光更重，饱和度掉到 0.22',
      r'D:\junqi_referee\camera_backup\Screenshot_2026-06-28-18-45-22-62_24284f75eb70577218a96e3354e9b7e4.jpg',
      Rect.fromLTRB(378, 1845, 623, 2062),
    ],
    [
      '18-45-47：本体判成 green，只剩闪光群能救',
      r'D:\junqi_referee\camera_backup\Screenshot_2026-06-28-18-45-47-56_24284f75eb70577218a96e3354e9b7e4.jpg',
      Rect.fromLTRB(299, 1861, 545, 2094),
    ],
    [
      '18-46-00：闪光占比最高（39133/50195）',
      r'D:\junqi_referee\camera_backup\Screenshot_2026-06-28-18-46-00-88_24284f75eb70577218a96e3354e9b7e4.jpg',
      Rect.fromLTRB(273, 1839, 589, 2121),
    ],
  ];

  for (final c in cases) {
    final desc = c[0] as String;
    final path = c[1] as String;
    final rect = c[2] as Rect;
    test(desc, () async {
      final det = ColorDetector()..saveDebugImages = false;
      final r = await det.analyzeColor(path, rect);
      expect(r.bgColor, PieceColor.yellow, reason: '司令是黄底，不能判成白底');
      expect(r.textColor, PieceColor.green, reason: '司令是绿字');
    }, skip: File(path).existsSync() ? null : '缺少原图 $path');
  }
}
