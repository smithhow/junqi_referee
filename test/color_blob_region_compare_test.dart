import 'dart:io';
import 'dart:math' as math;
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

/// 独立几何配对判定：直接按原始色块候选的几何条件判断能否成对，
/// 不依赖生产成对过滤的结果。
bool _rawGeometricPair(List<BlobRegion> blobs) {
  for (var i = 0; i < blobs.length; i++) {
    for (var j = i + 1; j < blobs.length; j++) {
      final a = blobs[i], b = blobs[j];
      if (a.colorCluster == b.colorCluster) continue;
      final mn = math.min(a.area, b.area);
      final mx = math.max(a.area, b.area);
      if (mx <= 0 || mn / mx < 1 / 1.3) continue;
      if ((a.aspect - b.aspect).abs() > 0.4) continue;
      final dx = math.max(0, math.max(a.minX - b.maxX, b.minX - a.maxX));
      final dy = math.max(0, math.max(a.minY - b.maxY, b.minY - a.maxY));
      if (math.sqrt(dx * dx + dy * dy) >= 10) continue;
      if ((a.vertexCount - b.vertexCount).abs() > 2) continue;
      return true;
    }
  }
  return false;
}

/// 对 [selectRegionPair] 选中的一对执行取色；任一区域底/字色未知即视为未知。
Future<bool> _pairColorKnown(
  ColorDetector detector,
  String path,
  RegionPair? pair,
  double backX,
  double backY,
) async {
  if (pair == null) return false;
  for (final r in [pair.a, pair.b]) {
    final bbox = Rect.fromLTRB(r.minX * backX, r.minY * backY,
        r.maxX * backX, r.maxY * backY);
    final corners = _scaleCorners(r.quad, backX, backY);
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

/// 保存叠加图：原始色块多边形（橙）+ 过滤后多边形（蓝）+ minAreaRect（红）。
Future<String> _saveOverlay(
  String path,
  ui.Image image,
  List<BlobRegion> rawRegions,
  List<BlobRegion> filteredRegions,
  double backX,
  double backY,
) async {
  final w = image.width.toDouble(), h = image.height.toDouble();
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder, ui.Rect.fromLTWH(0, 0, w, h));
  canvas.drawImage(image, ui.Offset.zero, ui.Paint());

  final orange = ui.Paint()
    ..style = ui.PaintingStyle.stroke
    ..strokeWidth = 2
    ..color = const ui.Color(0xFFFF9800);
  final blue = ui.Paint()
    ..style = ui.PaintingStyle.stroke
    ..strokeWidth = 3
    ..color = const ui.Color(0xFF2196F3);
  final red = ui.Paint()
    ..style = ui.PaintingStyle.stroke
    ..strokeWidth = 2
    ..color = const ui.Color(0xFFF44336);

  void drawPolygons(List<BlobRegion> regions, ui.Paint paint) {
    for (final r in regions) {
      final polyPath = ui.Path();
      final poly = _scaleCorners(r.polygon, backX, backY);
      polyPath.moveTo(poly.first.dx, poly.first.dy);
      for (var i = 1; i < poly.length; i++) {
        polyPath.lineTo(poly[i].dx, poly[i].dy);
      }
      polyPath.close();
      canvas.drawPath(polyPath, paint);
    }
  }

  // 原始候选（橙）先画，过滤后候选（蓝）覆盖在上层。
  drawPolygons(rawRegions, orange);
  drawPolygons(filteredRegions, blue);

  for (final r in filteredRegions) {
    // 过滤后候选的最小外接矩形（红）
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

/// 条件比例：分母为该方法由 selectRegionPair 选中成对的图片数。
String _pctRate(int part, int total) {
  if (total == 0) return '0/0';
  return '${_pct(part, total)} (${(part * 100 / total).round()}%)';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final enabled = Platform.environment[_kCompareEnv] == '1';

  test('edge vs color-blob offline proxy over collected images', () async {
    final images = _collectImages();
    if (images.isEmpty) return;

    final outRoot = Directory(_kOutDir);
    outRoot.createSync(recursive: true);
    final detector = ColorDetector();

    var edgeTotal = 0, blobTotal = 0, blobRawTotal = 0;
    var edgeTwoPlus = 0, blobTwoPlus = 0, blobRawTwoPlus = 0;
    var edgePairSelected = 0, blobPairSelected = 0;
    var blobRawGeomPair = 0;
    var edgePairColorKnown = 0, blobPairColorKnown = 0;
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

      // 几何/selected-pair 取色：selectRegionPair 的 ocrValid 返回常量，
      // 不调用 ML Kit / OCR；色块侧使用 minAreaRect 作为选中四边形。
      final edgeQuads = edge;
      final blobQuads = <RegionQuad>[
        for (final r in blob)
          RegionQuad(r.minAreaRect, r.matchArea.round(), r.aspect, r.minX,
              r.minY, r.maxX, r.maxY),
      ];
      final edgePair = await selectRegionPair(edgeQuads, (_) async => 'X');
      final blobPair = await selectRegionPair(blobQuads, (_) async => 'X');
      if (edgePair != null) edgePairSelected++;
      if (blobPair != null) blobPairSelected++;

      // 原始色块独立几何成对：本地复现条件，不依赖过滤结果。
      final blobRawPaired = _rawGeometricPair(blobRaw);
      if (blobRawPaired) blobRawGeomPair++;

      // 原图坐标缩放系数。
      final backX = w == 0 ? 1.0 : origW / w;
      final backY = h == 0 ? 1.0 : origH / h;

      final edgeKnown =
          await _pairColorKnown(detector, path, edgePair, backX, backY);
      final blobKnown =
          await _pairColorKnown(detector, path, blobPair, backX, backY);
      if (edgeKnown) edgePairColorKnown++;
      if (blobKnown) blobPairColorKnown++;

      // 贴合度：polygon 面积 / minAreaRect 面积；矩形法固定 1.0。
      for (final r in blob) {
        final rectArea = _polygonArea(r.minAreaRect);
        if (rectArea > 0) {
          blobFitSum += _polygonArea(r.polygon) / rectArea;
          blobFitCount++;
        }
      }

      // 只对色块法画叠加图：原始候选（橙）+ 过滤后候选（蓝/红）。
      final original = await _decodeOriginal(bytes);
      overlayPaths.add(
          await _saveOverlay(path, original, blobRaw, blob, backX, backY));

      rows.add(
          '| ${file.uri.pathSegments.last} | $dataset | ${edge.length} | '
          '${edge.length >= 2} | ${edgePair != null} | $edgeKnown | '
          '${blobRaw.length} | ${blobRaw.length >= 2} | $blobRawPaired | '
          '${blob.length} | ${blob.length >= 2} | ${blobPair != null} | '
          '$blobKnown |');
    }

    final total = images.length;
    final capCount = images.where((e) => e.$2 == 'CAP51').length;
    final realCount = images.where((e) => e.$2 == 'REAL18').length;
    final blobFitMean = blobFitCount == 0 ? 0.0 : blobFitSum / blobFitCount;

    final buffer = StringBuffer()
      ..writeln('# 色块法 vs 矩形法 对比报告')
      ..writeln()
      ..writeln('样本数：$total（CAP$capCount + REAL$realCount）')
      ..writeln()
      ..writeln('> 口径说明：本报告是离线候选/几何/取色代理，'
          '不运行 PieceLocator/_confirmRect/OCR 排名确认。')
      ..writeln('> `edgeRegions` 与 `色块法（原始）` 均为原始候选；')
      ..writeln('> `色块法（过滤）` 为 `applyPairFilter: true` 的生产默认返回，'
          '已做包含过滤、成对唯一性过滤与整对截断。')
      ..writeln('> 几何成对：edge 用 `selectRegionPair`（ocrValid 返回常量）；'
          '原始色块用本地独立几何判定；过滤后色块行是按构造成立（post-filter），'
          '不作为独立指标。')
      ..writeln('> 取色：对每种方法由 `selectRegionPair` 选中的那一对的两个区域调用 '
          '`ColorDetector`；任一块底/字色未知即记为未知。'
          '条件分母为该方法选中成对的图片数。')
      ..writeln()
      ..writeln('| 指标 | 矩形法 edgeRegions（原始） '
          '| 色块法（原始，applyPairFilter:false） '
          '| 色块法（过滤，applyPairFilter:true） |')
      ..writeln('| --- | --- | --- | --- |')
      ..writeln('| 候选总数 | $edgeTotal | $blobRawTotal | $blobTotal |')
      ..writeln('| 候选 >=2 的图片 | ${_pct(edgeTwoPlus, total)} | '
          '${_pct(blobRawTwoPlus, total)} | ${_pct(blobTwoPlus, total)} |')
      ..writeln('| 独立几何可成对图片 | ${_pct(edgePairSelected, total)} | '
          '${_pct(blobRawGeomPair, total)} | — |')
      ..writeln('| 成对过滤后仍可成对（按构造成立，post-filter） | — | — | '
          '${_pct(blobPairSelected, total)} |')
      ..writeln('| selectRegionPair 选中成对图片 | '
          '${_pct(edgePairSelected, total)} | — | '
          '${_pct(blobPairSelected, total)} |')
      ..writeln('| 选中对取色已知（绝对） | ${_pct(edgePairColorKnown, total)} '
          '| — | ${_pct(blobPairColorKnown, total)} |')
      ..writeln('| 选中对取色已知（条件：选中成对） | '
          '${_pctRate(edgePairColorKnown, edgePairSelected)} | — '
          '| ${_pctRate(blobPairColorKnown, blobPairSelected)} |')
      ..writeln('| polygon/minAreaRect 面积比均值 | 1.000 | — '
          '| ${blobFitMean.toStringAsFixed(3)} |')
      ..writeln()
      ..writeln('> 叠加图：橙色 = 原始候选多边形，蓝色 = 过滤后候选多边形，'
          '红色 = 过滤后候选 minAreaRect；未标注逐块剔除原因。')
      ..writeln()
      ..writeln('## 逐图明细')
      ..writeln()
      ..writeln('| 图片 | 数据集 | edge候选 | edge>=2 | edge选中成对 '
          '| edge选中对取色已知 | blob原始候选 | blob原始>=2 | blob原始独立成对 '
          '| blob过滤候选 | blob过滤>=2 | blob过滤成对(构造) '
          '| blob选中对取色已知 |')
      ..writeln('| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- '
          '| --- | --- | --- |')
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
    expect(blobRawGeomPair, lessThanOrEqualTo(total));
    expect(edgePairSelected, lessThanOrEqualTo(total));
    expect(blobPairSelected, lessThanOrEqualTo(total));
    expect(edgePairColorKnown, lessThanOrEqualTo(edgePairSelected));
    expect(blobPairColorKnown, lessThanOrEqualTo(blobPairSelected));
    expect(blobFitMean.isFinite, isTrue);
    expect(mdFile.existsSync(), isTrue);
  },
      skip: enabled ? false : '设置 $_kCompareEnv=1 后才运行对比',
      timeout: const Timeout(Duration(minutes: 60)));
}
