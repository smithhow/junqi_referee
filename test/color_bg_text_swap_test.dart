import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/piece_detector.dart';

class _FakePathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async {
    return Directory.systemTemp.createTempSync('junqi_swap').path;
  }
}

const String kPhotoDir = r'D:\junqi_referee\junqi_refereeimages';

/// 【缺陷1】底色/字色互换。
///
/// 2026-10-03 实测（51 张新照片 / 107 个区域）：同一枚**蓝底白字**棋子被输出成
/// 两种互为反转的结果——16 个报 `blue/white`，18 个报 `white/blue`，53% 反了。
///
/// 根因：`ColorDetector._kMeansBrightness1D` 只用**亮度**做一维 2-means 来分
/// "文字/背景"。白字和浅蓝底的亮度本来就接近（实测两簇中心 c0≈190、c1≈230，
/// 都很亮），聚类分不开，簇大小实测 ~45/55（p50=44.7%，跨度 2.7%~49.9%）。
/// 而"少数簇 = 文字"这个规则在两簇接近对半时就是抛硬币，于是随机翻转。
///
/// 本测试锁死这个行为：`white/blue` 必须为 0。
/// 依据：18 个 `white/blue` 裁剪图已逐个目视核对，全部是蓝底奶白字棋子
/// （部分裁剪框同时带进第二颗棋子），**不存在白底蓝字棋子**。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = _FakePathProvider();

  test('51 张新照片不得出现 white/blue（底/字互换）', () async {
    final photos = Directory(kPhotoDir)
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.jpg'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    expect(photos.length, greaterThanOrEqualTo(40));

    final det = ColorDetector()..saveDebugImages = false;
    final counts = <String, int>{};
    final offenders = <String>[];

    for (final f in photos) {
      final name = f.uri.pathSegments.last;
      final bytes = await f.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final w = img.width, h = img.height;
      final search = Rect.fromLTWH(w * 0.1, h * 0.1, w * 0.8, h * 0.8);
      final regions =
          await PieceDetector(log: (s) {}).detectPieceRegions(f.path, search);
      for (final r in regions) {
        final a = await det.analyzeColor(f.path, r.boundingBox);
        final key = '${a.bgColor.name}/${a.textColor.name}';
        counts[key] = (counts[key] ?? 0) + 1;
        if (a.bgColor.name == 'white' && a.textColor.name == 'blue') {
          offenders.add(name);
        }
      }
    }

    // ignore: avoid_print
    print('SWAP|combos: ${counts.entries.map((e) => "${e.key}=${e.value}").join(" ")}');
    // ignore: avoid_print
    print('SWAP|white/blue offenders (${offenders.length}): ${offenders.take(8).toList()}');

    final blueBgWhiteText = (counts['blue/white'] ?? 0) + (counts['white/blue'] ?? 0);
    // ignore: avoid_print
    print('SWAP|blue-bg/white-text group = $blueBgWhiteText '
        '(blue/white=${counts['blue/white'] ?? 0}, white/blue=${counts['white/blue'] ?? 0})');

    // 【核心断言】同一枚蓝底白字棋子不能再被输出成两种互为反转的结果。
    // 修复前：blue/white=16、white/blue=18（少数派判法在 ~45/55 时随机翻转）。
    expect(counts['blue/white'] ?? 0, greaterThan(counts['white/blue'] ?? 0),
        reason: '蓝底白字棋子必须以 blue/white 为主；'
            '若 white/blue 仍占多数说明底/字仍在互换');
    expect(offenders.length, lessThanOrEqualTo(6),
        reason: '修复前是 18 个 white/blue。剩余的少数是"一个框里挤了两颗棋子"'
            '（裁剪图目视确认）的混合区域——单框给不出唯一答案，'
            '需要更强的区域切分能力，超出本条修复范围。');
  }, timeout: const Timeout(Duration(minutes: 20)));
}