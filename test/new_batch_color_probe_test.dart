import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/piece_detector.dart';

/// path_provider 在纯测试环境不可用，指到临时目录。
///
/// 注意：**必须缓存目录**。`ColorDetector.analyzeColor` 每次写日志都会调
/// `getApplicationDocumentsPath()`，若每次新建临时目录，一次探针跑完会留下
/// 82 个目录、每个只有 1 行日志，根本没法读。
class _FakePathProvider extends PathProviderPlatform {
  String? _dir;

  @override
  Future<String?> getApplicationDocumentsPath() async {
    return _dir ??= Directory.systemTemp.createTempSync('junqi_probe').path;
  }
}

const String kPhotoDir = r'D:\junqi_referee\junqi_refereeimages';
const String kCropDir = r'D:\junqi_referee\junqi_refereeimages\_crops';

/// 批量探针：用**与App 完全相同的代码路径**（PieceDetector + ColorDetector）
/// 跑一遍新照片，输出每张图检出的 (底色,字色) 组合。
///
/// 目的：验证颜色判据对**全部**棋子配色（白底红字 / 蓝底白字 / 黄底黑字 /
/// 绿底黄字）都成立，而不是只对某一套成立。
///
/// 注意 EXIF：手机存的是 1920x1440 横图 + Orientation=6，App 内部
/// instantiateImageCodec 会转成 1440x1920 竖图处理。本探针必须复现同一坐标系，
/// 所以也走 instantiateImageCodec，不自己读文件像素。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = _FakePathProvider();

  test('新照片 (底色,字色) 组合分布', () async {
    final dir = Directory(kPhotoDir);
    final photos = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.jpg'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    // ignore: avoid_print
    print('PROBE|photos=${photos.length}');
    expect(photos.length, greaterThanOrEqualTo(40),
        reason: '照片数量异常，先确认拉取/剔除是否正常');

    Directory(kCropDir).createSync(recursive: true);

    final det = ColorDetector()..saveDebugImages = false;
    final comboCount = <String, int>{};
    final regionCount = <String, int>{};
    int totalRegions = 0;
    int noRegion = 0;
    String? firstSize;

    // 导出每个区域的**精确矩形**（App 坐标系，即已按 EXIF 转正的 1440x1920）。
    // 建真值台架必须要 (图, 框, 期望底色, 期望字色)，框坐标不能靠裁剪图反推。
    final dump = <Map<String, dynamic>>[];

    for (final f in photos) {
      final name = f.uri.pathSegments.last;

      // 解码一次，既验证 EXIF 坐标系，也用于裁剪
      final bytes = await f.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final w = img.width, h = img.height;
      firstSize ??= '$w x $h';
      final bd = await img.toByteData(format: ImageByteFormat.rawRgba);
      if (bd == null) {
        print('PROBE|$name|DECODE_FAIL');
        continue;
      }
      final rgba = bd.buffer.asUint8List();

      final search = Rect.fromLTWH(w * 0.1, h * 0.1, w * 0.8, h * 0.8);
      final regions = await PieceDetector(log: (s) {}).detectPieceRegions(f.path, search);

      if (regions.isEmpty) {
        noRegion++;
        print('PROBE|$name|${w}x$h|regions=0');
        continue;
      }

      final parts = <String>[];
      for (var i = 0; i < regions.length; i++) {
        final r = regions[i];
        final a = await det.analyzeColor(f.path, r.boundingBox);
        final combo = '${a.bgColor.name}/${a.textColor.name}';
        comboCount[combo] = (comboCount[combo] ?? 0) + 1;
        totalRegions++;
        parts.add('$combo(bg=${a.bgColor.name},t=${a.textColor.name},'
            'votes=${a.bgVotes},glare=${a.glareRatio.toStringAsFixed(2)})');
        dump.add({
          'photo': name,
          'regionIdx': i,
          'imageW': w,
          'imageH': h,
          'x': r.boundingBox.left,
          'y': r.boundingBox.top,
          'w': r.boundingBox.width,
          'h': r.boundingBox.height,
          'predBg': a.bgColor.name,
          'predText': a.textColor.name,
          'glare': a.glareRatio,
          'dominant': r.dominantColor.name,
          'offColorFraction': r.offColorFraction,
        });
        await _saveCrop(rgba, w, h, r.boundingBox,
            '$kCropDir\\${_stem(name)}_r$i.png');
      }
      print('PROBE|$name|${w}x$h|regions=${regions.length}|${parts.join(' ; ')}');
    }

    // ignore: avoid_print
    print('PROBE|decoded_size=$firstSize  total_regions=$totalRegions  photos_without_region=$noRegion');
    File(r'D:\junqi_referee\junqi_refereeimages\_truth\regions.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(dump));
    // ignore: avoid_print
    print('PROBE|dumped ${dump.length} regions to _truth/regions.json');
    print('COMBO|=== (底色/字色) 组合分布 ===');
    final keys = comboCount.keys.toList()..sort((a, b) => -comboCount[a]!);
    for (final k in keys) {
      print('COMBO|$k = ${comboCount[k]}');
    }
    // 抛异常让 flutter test 打印完整输出长度，但不影响结论
  }, timeout: const Timeout(Duration(minutes: 20)));
}

String _stem(String n) => n.replaceAll('.jpg', '');

Future<void> _saveCrop(Uint8List rgba, int w, int h, Rect r, String outPath) async {
  final x0 = r.left.floor().clamp(0, w - 1);
  final y0 = r.top.floor().clamp(0, h - 1);
  final x1 = r.right.ceil().clamp(x0 + 1, w);
  final y1 = r.bottom.ceil().clamp(y0 + 1, h);
  final cw = x1 - x0, ch = y1 - y0;
  if (cw <= 0 || ch <= 0 || cw * ch > 4000000) return;
  final out = Uint8List(cw * ch * 4);
  for (var y = 0; y < ch; y++) {
    final src = ((y0 + y) * w + x0) * 4;
    final dst = y * cw * 4;
    out.setRange(dst, dst + cw * 4, rgba, src);
  }
  final completer = Completer<Image>();
  decodeImageFromPixels(out, cw, ch, PixelFormat.rgba8888,
      (Image im) => completer.complete(im));
  final im = await completer.future;
  final png = await im.toByteData(format: ImageByteFormat.png);
  if (png != null) File(outPath).writeAsBytesSync(png.buffer.asUint8List());
}