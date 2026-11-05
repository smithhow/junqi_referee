import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show Offset, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_blob_region.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/pair_regions.dart';
import 'package:junqi_referee/services/region_quad.dart';

/// 工作长边，与 region_quad_real_test.dart 保持一致。
const int _kTargetLongSide = 480;

/// 对比结果输出目录（实验产物，不进入版本库）。
const String _kOutDir =
    r'D:\junqi_referee\.superpowers\sdd\2026-11-05-color-blob-hull-experiment';

/// 打开对比开关的环境变量名。
const String _kCompareEnv = 'JUNQI_BLOB_COMPARE';

/// 解码图像到工作尺寸，返回 rgba、工作宽高与原图宽高。
Future<(Uint8List, int, int, int, int)> _decodeWorking(Uint8List bytes) async {
  final c0 = await ui.instantiateImageCodec(bytes);
  final f0 = await c0.getNextFrame();
  final origW = f0.image.width, origH = f0.image.height;
  final k = _kTargetLongSide / (origW > origH ? origW : origH);
  final w = (origW * k).round(), h = (origH * k).round();
  final f = await (await ui.instantiateImageCodec(bytes,
          targetWidth: w, targetHeight: h))
      .getNextFrame();
  final bd = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h, origW, origH);
}

/// 解码原图，用于叠加调试轮廓。
Future<ui.Image> _decodeOriginal(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  return (await codec.getNextFrame()).image;
}

/// 收集待对比的真实图片：51 张顶层 CAP + 18 张 real_20261102 照片。
List<(File, String)> _collectImages() {
  final out = <(File, String)>[];

  final capDir = Directory(r'D:\junqi_referee\junqi_refereeimages');
  if (capDir.existsSync()) {
    final files = capDir
        .listSync()
        .whereType<File>()
        .where((f) {
          final name = f.uri.pathSegments.last;
          return name.startsWith('CAP') &&
              name.toLowerCase().endsWith('.jpg');
        })
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    out.addAll(files.map((f) => (f, 'CAP51')));
  }

  final realDir =
      Directory(r'D:\junqi_referee\junqi_refereeimages\real_20261102');
  if (realDir.existsSync()) {
    final files = realDir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) {
          final name = f.uri.pathSegments.last.toLowerCase();
          return name.contains('_photo') && name.endsWith('.jpg');
        })
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    out.addAll(files.map((f) => (f, 'REAL18')));
  }
  return out;
}

/// 闭合多边形面积（鞋带公式）。
double _polygonArea(List<(double, double)> poly) {
  if (poly.length < 3) return 0;
  var a = 0.0;
  for (var i = 0; i < poly.length; i++) {
    final j = (i + 1) % poly.length;
    a += poly[i].$1 * poly[j].$2 - poly[j].$1 * poly[i].$2;
  }
  return a.abs() / 2;
}

/// 工作坐标 → 原图坐标。
List<Offset> _scaleCorners(
    List<(double, double)> pts, double backX, double backY) {
  return [
    for (final p in pts) Offset(p.$1 * backX, p.$2 * backY),
  ];
}

/// 用同一套几何条件判断候选能否成对；[ocrValid] 返回常量，不触发 OCR。
Future<bool> _canPair(List<RegionQuad> regions) async {
  if (regions.length < 2) return false;
  final pair = await selectRegionPair(regions, (_) async => 'X');
  return pair != null;
}

/// 分析前两个候选的底色与字色是否都已知。
Future<bool> _firstTwoColorKnown(
  ColorDetector detector,
  String path,
  List<(Rect, List<Offset>)> candidates,
) async {
  if (candidates.length < 2) return false;
  for (var i = 0; i < 2; i++) {
    final (bbox, corners) = candidates[i];
    final analysis = await detector.analyzeColor(
      path,
      bbox,
      cornerPoints: corners,
      trustedTightQuad: false,
    );
    if (analysis.bgColor == PieceColor.unknown ||
        analysis.textColor == PieceColor.unknown) {
      return false;
    }
  }
  return true;
}

/// 保存叠加图：色块多边形（蓝）+ minAreaRect（红）。
Future<String> _saveOverlay(
  String path,
  ui.Image image,
  List<BlobRegion> regions,
  double backX,
  double backY,
) async {
  final w = image.width.toDouble(), h = image.height.toDouble();
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder, ui.Rect.fromLTWH(0, 0, w, h));
  canvas.drawImage(image, ui.Offset.zero, ui.Paint());

  final blue = ui.Paint()
    ..style = ui.PaintingStyle.stroke
    ..strokeWidth = 3
    ..color = const ui.Color(0xFF2196F3);
  final red = ui.Paint()
    ..style = ui.PaintingStyle.stroke
    ..strokeWidth = 2
    ..color = const ui.Color(0xFFF44336);

  for (final r in regions) {
    // 色块近似多边形（蓝）
    final polyPath = ui.Path();
    final poly = _scaleCorners(r.polygon, backX, backY);
    polyPath.moveTo(poly.first.dx, poly.first.dy);
    for (var i = 1; i < poly.length; i++) {
      polyPath.lineTo(poly[i].dx, poly[i].dy);
    }
    polyPath.close();
    canvas.drawPath(polyPath, blue);

    // 最小外接矩形（红）
    final rectPath = ui.Path();
    final rect = _scaleCorners(r.minAreaRect, backX, backY);
    rectPath.moveTo(rect.first.dx, rect.first.dy);
    for (var i = 1; i < rect.length; i++) {
      rectPath.lineTo(rect[i].dx, rect[i].dy);
    }
    rectPath.close();
    canvas.drawPath(rectPath, red);
  }

  final picture = recorder.endRecording();
  final out = await picture.toImage(image.width, image.height);
  final png = await out.toByteData(format: ui.ImageByteFormat.png);
  final name = path.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'\.jpg$'), '');
  final file = File('$_kOutDir\\overlays\\$name.png');
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(png!.buffer.asUint8List());
  return file.path;
}

String _pct(int part, int total) {
  if (total == 0) return '0/0';
  return '$part/$total';
}

/// 条件比例：分母为该方法候选 >=2 的图片数。
String _pctRate(int part, int total) {
  if (total == 0) return '0/0';
  return '${_pct(part, total)} (${(part * 100 / total).round()}%)';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final enabled = Platform.environment[_kCompareEnv] == '1';

  test('edge vs color-blob comparison over 51+18 images', () async {
    final images = _collectImages();
    if (images.isEmpty) return;

    final outRoot = Directory(_kOutDir);
    outRoot.createSync(recursive: true);
    final detector = ColorDetector();

    var edgeTotal = 0, blobTotal = 0, blobRawTotal = 0;
    var edgeTwoPlus = 0, blobTwoPlus = 0, blobRawTwoPlus = 0;
    var edgePairFound = 0, blobPairFound = 0;
    var edgeColorKnown = 0, blobColorKnown = 0;
    var edgeColorKnownTwoPlus = 0, blobColorKnownTwoPlus = 0;
    var blobFitSum = 0.0, blobFitCount = 0;

    final rows = <String>[];
    final overlayPaths = <String>[];

    for (final (file, dataset) in images) {
      final path = file.path;
      final bytes = await file.readAsBytes();
      final (rgba, w, h, origW, origH) = await _decodeWorking(bytes);

      final edge = edgeRegions(rgba, w, h);
      // 原始色块候选：仅几何门槛，跳过成对过滤与截断。
      final blobRaw = colorBlobRegions(rgba, w, h, applyPairFilter: false);
      // 过滤后的色块候选：生产默认行为（成对唯一性 + 截断）。
      final blob = colorBlobRegions(rgba, w, h);

      edgeTotal += edge.length;
      blobRawTotal += blobRaw.length;
      blobTotal += blob.length;
      if (edge.length >= 2) edgeTwoPlus++;
      if (blobRaw.length >= 2) blobRawTwoPlus++;
      if (blob.length >= 2) blobTwoPlus++;

      // 几何成对：复用 selectRegionPair 的过滤条件，ocrValid 返回常量，不调用 ML Kit。
      final edgeQuads = edge;
      final blobQuads = <RegionQuad>[
        for (final r in blob)
          RegionQuad(r.polygon, r.area, r.aspect, r.minX, r.minY, r.maxX,
              r.maxY),
      ];
      final edgePaired = await _canPair(edgeQuads);
      final blobPaired = await _canPair(blobQuads);
      if (edgePaired) edgePairFound++;
      if (blobPaired) blobPairFound++;

      // 原图坐标缩放系数。
      final backX = w == 0 ? 1.0 : origW / w;
      final backY = h == 0 ? 1.0 : origH / h;

      final edgeCandidates = <(Rect, List<Offset>)>[
        for (final r in edge.take(2))
          (
            Rect.fromLTRB(r.minX * backX, r.minY * backY, r.maxX * backX,
                r.maxY * backY),
            _scaleCorners(r.quad, backX, backY),
          ),
      ];
      final blobCandidates = <(Rect, List<Offset>)>[
        for (final r in blob.take(2))
          (
            Rect.fromLTRB(r.minX * backX, r.minY * backY, r.maxX * backX,
                r.maxY * backY),
            _scaleCorners(r.minAreaRect, backX, backY),
          ),
      ];
      final edgeKnown = await _firstTwoColorKnown(detector, path, edgeCandidates);
      final blobKnown = await _firstTwoColorKnown(detector, path, blobCandidates);
      if (edgeKnown) {
        edgeColorKnown++;
        if (edge.length >= 2) edgeColorKnownTwoPlus++;
      }
      if (blobKnown) {
        blobColorKnown++;
        if (blob.length >= 2) blobColorKnownTwoPlus++;
      }

      // 贴合度：polygon 面积 / minAreaRect 面积；矩形法固定 1.0。
      for (final r in blob) {
        final rectArea = _polygonArea(r.minAreaRect);
        if (rectArea > 0) {
          blobFitSum += _polygonArea(r.polygon) / rectArea;
          blobFitCount++;
        }
      }

      // 只对色块法画叠加图。
      final original = await _decodeOriginal(bytes);
      overlayPaths.add(await _saveOverlay(path, original, blob, backX, backY));

      rows.add(
          '| ${file.uri.pathSegments.last} | $dataset | ${edge.length} | '
          '${edge.length >= 2} | $edgePaired | $edgeKnown | '
          '${blobRaw.length} | ${blobRaw.length >= 2} | '
          '${blob.length} | ${blob.length >= 2} | $blobPaired | $blobKnown |');
    }

    final total = images.length;
    final blobFitMean = blobFitCount == 0 ? 0.0 : blobFitSum / blobFitCount;

    final buffer = StringBuffer()
      ..writeln('# 色块法 vs 矩形法 对比报告')
      ..writeln()
      ..writeln('样本数：$total（CAP51 + REAL18）')
      ..writeln()
      ..writeln('> 口径说明：`edgeRegions` 与 `色块法（原始）` 均为原始候选；')
      ..writeln('> `色块法（过滤）` 为 `applyPairFilter: true` 的生产返回，'
          '已做成对唯一性过滤与 `maxCandidates` 截断。')
      ..writeln('> 成对与取色指标均使用过滤后的色块候选（locator 实际可用口径）；'
          '原始色块只报告候选数。')
      ..writeln()
      ..writeln('| 指标 | 矩形法 edgeRegions（原始） '
          '| 色块法（原始，applyPairFilter:false） '
          '| 色块法（过滤，applyPairFilter:true） |')
      ..writeln('| --- | --- | --- | --- |')
      ..writeln('| 候选总数 | $edgeTotal | $blobRawTotal | $blobTotal |')
      ..writeln('| 候选 >=2 的图片 | ${_pct(edgeTwoPlus, total)} | '
          '${_pct(blobRawTwoPlus, total)} | ${_pct(blobTwoPlus, total)} |')
      ..writeln('| 几何可成对图片 | ${_pct(edgePairFound, total)} | — | '
          '${_pct(blobPairFound, total)} |')
      ..writeln('| 双色已知 | ${_pct(edgeColorKnown, total)} | — | '
          '${_pct(blobColorKnown, total)} |')
      ..writeln('| 双色已知（>=2 条件） '
          '| ${_pctRate(edgeColorKnownTwoPlus, edgeTwoPlus)} | — '
          '| ${_pctRate(blobColorKnownTwoPlus, blobTwoPlus)} |')
      ..writeln('| polygon/minAreaRect 面积比均值 | 1.000 | — '
          '| ${blobFitMean.toStringAsFixed(3)} |')
      ..writeln()
      ..writeln('## 逐图明细')
      ..writeln()
      ..writeln('| 图片 | 数据集 | edge候选 | edge>=2 | edge成对 | edge双色已知 '
          '| blob原始候选 | blob原始>=2 | blob过滤候选 | blob过滤>=2 '
          '| blob成对 | blob过滤双色已知 |')
      ..writeln('| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- '
          '| --- | --- |')
      ..writeln(rows.join('\n'))
      ..writeln()
      ..writeln('叠加图目录：`${outRoot.path}\\overlays`（共 ${overlayPaths.length} 张）');

    final mdFile = File('${outRoot.path}\\compare.md');
    mdFile.writeAsStringSync(buffer.toString());
    if (overlayPaths.isNotEmpty) {
      // ignore: avoid_print
      print('overlay sample: ${overlayPaths.first}');
    }
    // ignore: avoid_print
    print('compare.md: ${mdFile.path}');

    // 仅断言不变量：候选数非负，计数不超过样本数，指标为有限值。
    expect(edgeTotal, greaterThanOrEqualTo(0));
    expect(blobTotal, greaterThanOrEqualTo(0));
    expect(blobRawTotal, greaterThanOrEqualTo(blobTotal));
    expect(edgeTwoPlus, lessThanOrEqualTo(total));
    expect(blobTwoPlus, lessThanOrEqualTo(total));
    expect(blobRawTwoPlus, greaterThanOrEqualTo(blobTwoPlus));
    expect(edgeColorKnownTwoPlus, lessThanOrEqualTo(edgeTwoPlus));
    expect(blobColorKnownTwoPlus, lessThanOrEqualTo(blobTwoPlus));
    expect(blobFitMean.isFinite, isTrue);
    expect(mdFile.existsSync(), isTrue);
  },
      skip: enabled ? false : '设置 $_kCompareEnv=1 后才运行对比',
      timeout: const Timeout(Duration(minutes: 60)));
}
