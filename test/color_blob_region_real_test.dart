import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/color_blob_region.dart';

/// 工作长边，与 region_quad_real_test.dart 保持一致。
const int _kTargetLongSide = 480;

/// 色块法默认面积上下限（占工作图像素比例），与 colorBlobRegions 默认值一致。
const double _kMinAreaFrac = 0.008;
const double _kMaxAreaFrac = 0.20;

/// 色块法默认最大长宽比。
const double _kMaxAspect = 2.6;

/// 读取图像并缩放到工作尺寸，返回 (rgba, 工作宽, 工作高)。
Future<(Uint8List, int, int)> _decodeToWorking(Uint8List bytes) async {
  final c0 = await ui.instantiateImageCodec(bytes);
  final f0 = await c0.getNextFrame();
  final origW = f0.image.width, origH = f0.image.height;
  final k = _kTargetLongSide / (origW > origH ? origW : origH);
  final w = (origW * k).round(), h = (origH * k).round();
  final f = await (await ui.instantiateImageCodec(bytes,
          targetWidth: w, targetHeight: h))
      .getNextFrame();
  final bd = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final rgba = bd!.buffer.asUint8List();
  return (rgba, w, h);
}

/// 校验单个色块候选的几何不变量。
void _expectBlobInvariants(BlobRegion r, int w, int h, String ctx) {
  final n = w * h;
  final minArea = (n * _kMinAreaFrac).round();
  final maxArea = (n * _kMaxAreaFrac).round();

  // 近似多边形顶点数：贴边块允许 3~6，画面内 4~6。
  expect(r.polygon.length, inInclusiveRange(3, 6), reason: '$ctx polygon');
  expect(r.vertexCount, r.polygon.length, reason: '$ctx vertexCount');
  // 最小外接矩形固定 4 个顶点。
  expect(r.minAreaRect.length, 4, reason: '$ctx minAreaRect');
  // 长宽比始终 >= 1，且不超过配置上限。
  expect(r.aspect, greaterThanOrEqualTo(1.0 - 1e-9), reason: '$ctx aspect');
  expect(r.aspect, lessThanOrEqualTo(_kMaxAspect + 1e-9),
      reason: '$ctx aspect');
  // 配对/面积带使用 matchArea（不是连通域像素数）。
  expect(r.matchArea, greaterThanOrEqualTo(minArea), reason: '$ctx matchArea');
  expect(r.matchArea, lessThanOrEqualTo(maxArea), reason: '$ctx matchArea');
  // 外接框必须自洽（坐标已缩放到工作尺寸）。
  expect(r.minX, lessThanOrEqualTo(r.maxX), reason: '$ctx bbox');
  expect(r.minY, lessThanOrEqualTo(r.maxY), reason: '$ctx bbox');
  expect(r.minX, inInclusiveRange(0, w - 1), reason: '$ctx bbox');
  expect(r.maxX, inInclusiveRange(0, w - 1), reason: '$ctx bbox');
  expect(r.minY, inInclusiveRange(0, h - 1), reason: '$ctx bbox');
  expect(r.maxY, inInclusiveRange(0, h - 1), reason: '$ctx bbox');
}

/// 跑一组图像并打印 "tag total=... twoPlus=..."。
Future<void> _runSet(
  Directory dir,
  int expectedCount,
  String tag, {
  required bool recursive,
}) async {
  if (!dir.existsSync()) return;
  final files = dir
      .listSync(recursive: recursive)
      .whereType<File>()
      .where(tag == 'BLOB51'
          ? (f) {
              final name = f.uri.pathSegments.last;
              return name.startsWith('CAP') &&
                  name.toLowerCase().endsWith('.jpg');
            }
          : (f) {
              final name = f.uri.pathSegments.last.toLowerCase();
              return name.contains('_photo') && name.endsWith('.jpg');
            })
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  // 目录存在时必须命中约定样本数，避免空跑。
  expect(files.length, expectedCount, reason: '$tag 样本数应为 $expectedCount');

  var twoPlus = 0;
  final failing = <String>[];
  for (final file in files) {
    final bytes = await file.readAsBytes();
    final (rgba, w, h) = await _decodeToWorking(bytes);
    final regions = colorBlobRegions(rgba, w, h);
    if (regions.length >= 2) {
      twoPlus++;
    } else {
      failing.add(file.uri.pathSegments.last);
    }
    final ctx = '$tag/${file.uri.pathSegments.last}';
    for (final r in regions) {
      _expectBlobInvariants(r, w, h, ctx);
    }
  }

  // ignore: avoid_print
  print('$tag total=${files.length} twoPlus=$twoPlus');
  if (failing.isNotEmpty) {
    // ignore: avoid_print
    print('$tag oneOrZero=${failing.join(',')}');
  }
}

double _polyArea(List<(double, double)> poly) {
  var s = 0.0;
  for (var i = 0; i < poly.length; i++) {
    final a = poly[i], b = poly[(i + 1) % poly.length];
    s += a.$1 * b.$2 - b.$1 * a.$2;
  }
  return s.abs() / 2;
}

void main() {
  test('CAP1199: 配对面积按多边形算，两块应成对', () async {
    final file = File(
        r'D:\junqi_referee\junqi_refereeimages\CAP1199683250429291404.jpg');
    if (!file.existsSync()) return;
    final (rgba, w, h) = await _decodeToWorking(await file.readAsBytes());
    final regions = colorBlobRegions(rgba, w, h);
    expect(regions.length, 2);
    final a = regions[0].matchArea, b = regions[1].matchArea;
    expect(math.min(a, b) / math.max(a, b), greaterThan(0.9));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('CAP412858: 反光环形绿棋以 minRect 与外圈保留', () async {
    final file = File(
        r'D:\junqi_referee\junqi_refereeimages\CAP4128584716829488826.jpg');
    if (!file.existsSync()) return;
    final (rgba, w, h) = await _decodeToWorking(await file.readAsBytes());
    final regions = colorBlobRegions(rgba, w, h);
    expect(regions.length, 2);
    final ring = regions.firstWhere((r) => r.ring);
    expect(ring.vertexCount, 4);
    expect(ring.matchArea, greaterThan(ring.area));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('CAP5402: 近似四边形门槛不应丢掉绿棋', () async {
    final file = File(
        r'D:\junqi_referee\junqi_refereeimages\CAP5402836410673998358.jpg');
    if (!file.existsSync()) return;
    final (rgba, w, h) = await _decodeToWorking(await file.readAsBytes());
    final regions = colorBlobRegions(rgba, w, h);
    expect(regions.length, 2);
    expect(regions.any((r) => r.colorCluster == 8), isTrue,
        reason: '绿棋应恢复为候选');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('CAP9214: 背景环不能删除真棋子环', () async {
    final file = File(
        r'D:\junqi_referee\junqi_refereeimages\CAP9214872402364582111.jpg');
    if (!file.existsSync()) return;
    final (rgba, w, h) = await _decodeToWorking(await file.readAsBytes());
    final regions = colorBlobRegions(rgba, w, h);
    expect(regions.length, 2);
    expect(regions.map((r) => r.colorCluster).toSet(), {3, 5});
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('CAP1252: 出框5边形允许，并按补全面积与蓝块成对', () async {
    final file = File(
        r'D:\junqi_referee\junqi_refereeimages\CAP1252322357370569611.jpg');
    if (!file.existsSync()) return;
    final (rgba, w, h) = await _decodeToWorking(await file.readAsBytes());
    final regions = colorBlobRegions(rgba, w, h);
    expect(regions.length, greaterThanOrEqualTo(2));
    final cut = regions.firstWhere((r) => r.vertexCount == 5);
    final visible = _polyArea(cut.polygon);
    expect(cut.matchArea, greaterThanOrEqualTo(visible));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('color blob regions over 51 CAP images: invariants hold', () async {
    final dir = Directory(r'D:\junqi_referee\junqi_refereeimages');
    if (!dir.existsSync()) return;
    await _runSet(dir, 51, 'BLOB51', recursive: false);
  }, timeout: const Timeout(Duration(minutes: 30)));

  test('color blob regions over real_20261102: invariants hold', () async {
    final dir =
        Directory(r'D:\junqi_referee\junqi_refereeimages\real_20261102');
    if (!dir.existsSync()) return;
    await _runSet(dir, 18, 'BLOB18', recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
