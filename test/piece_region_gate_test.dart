import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:junqi_referee/services/piece_detector.dart';

class _FakePathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async {
    return Directory.systemTemp.createTempSync('junqi_gate').path;
  }
}

const String kPhotoDir = r'D:\junqi_referee\junqi_refereeimages';

/// 【缺陷2】PieceDetector 会把背景当棋子返回。
///
/// 2026-10-03 实测（51 张真照片 / 107 个候选区域）：107 个里有 **33 个根本不是
/// 棋子**，是白墙、柜门或手指——目视核对裁剪图确认。这些区域照样被输出了颜色
/// （`yellow/white` 22 个里绝大多数是米色墙）。这正是"米色背景被当成棋子颜色"
/// 一类问题的源头。
///
/// 门禁用两条**与尺度无关、且有物理含义**的判据：
/// 1. **长宽比**：军棋棋子是圆角方块。实测真棋子 0.664~1.273，背景 0.308~2.235。
/// 2. **异色像素占比**：棋子上有字，所以区域里必须有一大片"和主色不同"的像素；
///    白墙/柜门/皮肤是平的，这个值很低。实测真棋子 min=0.252 / p50=0.701，
///    背景 p50=0.099 / max=0.501。
///
/// 两条合起来：误伤 **0/74** 棋子，挡掉 **31/33** 背景。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = _FakePathProvider();

  group('isPieceLike 门禁判据', () {
    test('实测的真棋子全部通过', () {
      // 真棋子 74 个的长宽比范围 0.664~1.273、异色占比 min=0.252。
      // 取范围边界与几个代表值。
      const samples = <List<double>>[
        [0.664, 0.252], // 最差组合：最扁 + 字最少
        [1.273, 0.455],
        [0.980, 0.701], // p50
        [1.012, 0.975],
        [0.664, 0.987],
        [1.273, 0.252],
      ];
      for (final s in samples) {
        expect(PieceDetector.isPieceLike(
                aspect: s[0], offColorFraction: s[1]),
            isTrue,
            reason: '真实棋子样本 aspect=${s[0]} d=${s[1]} 不该被挡');
      }
    });

    test('实测的背景全部被挡（或至少长宽比被挡）', () {
      // 背景里长宽比极端的那些（0.308 左右的窄条、1.8~2.2 的横条）
      const wallStrips = <List<double>>[
        [0.308, 0.00], [0.313, 0.05], [0.309, 0.44], [1.808, 0.10], [2.235, 0.50],
      ];
      for (final s in wallStrips) {
        expect(PieceDetector.isPieceLike(
                aspect: s[0], offColorFraction: s[1]),
            isFalse,
            reason: '墙面窄条 aspect=${s[0]} 不该通过');
      }
      // 又宽又平的柜门：长宽比可能正常，但平 → 异色占比不足
      expect(PieceDetector.isPieceLike(aspect: 1.12, offColorFraction: 0.02),
          isFalse);
    });

    test('边界值行为明确', () {
      expect(PieceDetector.isPieceLike(aspect: 0.60, offColorFraction: 0.08), isTrue);
      expect(PieceDetector.isPieceLike(aspect: 0.59, offColorFraction: 0.08), isFalse);
      expect(PieceDetector.isPieceLike(aspect: 1.65, offColorFraction: 0.08), isTrue);
      expect(PieceDetector.isPieceLike(aspect: 1.66, offColorFraction: 0.08), isFalse);
      expect(PieceDetector.isPieceLike(aspect: 1.0, offColorFraction: 0.079), isFalse);
    });
  });

  test('51 张照片上返回的区域数应显著下降（背景被挡掉）', () async {
    final photos = Directory(kPhotoDir)
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.jpg'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    expect(photos.length, greaterThanOrEqualTo(40));

    int total = 0;
    int zeroRegionPhotos = 0;
    for (final f in photos) {
      final bytes = await f.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final w = img.width, h = img.height;
      final search = Rect.fromLTWH(w * 0.1, h * 0.1, w * 0.8, h * 0.8);
      final regions =
          await PieceDetector(log: (s) {}).detectPieceRegions(f.path, search);
      total += regions.length;
      if (regions.isEmpty) zeroRegionPhotos++;
      for (final r in regions) {
        // 返回的每一个区域都必须自己通过门禁
        expect(PieceDetector.isPieceLike(
          aspect: r.boundingBox.width / r.boundingBox.height,
          offColorFraction: r.offColorFraction,
        ), isTrue, reason: '${f.uri.pathSegments.last} 返回了未通过门禁的区域');
      }
    }
    // ignore: avoid_print
    print('GATE|total_regions=$total  photos_without_region=$zeroRegionPhotos');
    expect(total, lessThanOrEqualTo(85),
        reason: '门禁前 107 个区域里 33 个是背景；门禁后应降到 ~75。'
            '若仍 >85 说明门禁没生效');
  }, timeout: const Timeout(Duration(minutes: 20)));
}