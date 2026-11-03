import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/region_quad.dart';

void main() {
  test('edge regions over 51 images: at least 2 pieces each', () async {
    final dir = Directory(r'D:\junqi_referee\junqi_refereeimages');
    if (!dir.existsSync()) return;
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .where((f) => f.path.toLowerCase().endsWith('.jpg'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    // 图像目录缺失/为空时不能因为 0 == 0 而空过。
    expect(files.length, 51, reason: 'SUM51 样本数应为 51');

    var twoPlus = 0, one = 0, zero = 0;
    final failing = <String>[];
    for (final file in files) {
      final bytes = await file.readAsBytes();
      final c0 = await ui.instantiateImageCodec(bytes);
      final f0 = await c0.getNextFrame();
      final origW = f0.image.width, origH = f0.image.height;
      const target = 480;
      final k = target / (origW > origH ? origW : origH);
      final w = (origW * k).round(), h = (origH * k).round();
      final f = await (await ui.instantiateImageCodec(bytes,
              targetWidth: w, targetHeight: h))
          .getNextFrame();
      final bd = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rgba = bd!.buffer.asUint8List();
      final regions = edgeRegions(rgba, w, h);
      if (regions.length >= 2) {
        twoPlus++;
      } else if (regions.length == 1) {
        one++;
      } else {
        zero++;
      }
      if (regions.length < 2) failing.add(file.uri.pathSegments.last);
    }
    // ignore: avoid_print
    print('SUM51 total=${files.length} twoPlus=$twoPlus one=$one zero=$zero');
    if (failing.isNotEmpty) {
      // ignore: avoid_print
      print('SUM51 failing=${failing.join(',')}');
    }
    expect(twoPlus, files.length,
        reason: 'twoPlus=$twoPlus one=$one zero=$zero / ${files.length}');
  }, timeout: const Timeout(Duration(minutes: 20)));

  test('edge regions over real_20261102: at least 2 pieces each', () async {
    final dir = Directory(
        r'D:\junqi_referee\junqi_refereeimages\real_20261102');
    if (!dir.existsSync()) return;
    final files = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) {
          final name = f.uri.pathSegments.last.toLowerCase();
          return name.contains('_photo') && name.endsWith('.jpg');
        })
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    // 图像目录缺失/为空时不能因为 0 == 0 而空过。
    expect(files.length, 18, reason: 'REAL18 样本数应为 18');

    var twoPlus = 0, one = 0, zero = 0;
    final failing = <String>[];
    for (final file in files) {
      final bytes = await file.readAsBytes();
      final c0 = await ui.instantiateImageCodec(bytes);
      final f0 = await c0.getNextFrame();
      final origW = f0.image.width, origH = f0.image.height;
      const target = 480;
      final k = target / (origW > origH ? origW : origH);
      final w = (origW * k).round(), h = (origH * k).round();
      final f = await (await ui.instantiateImageCodec(bytes,
              targetWidth: w, targetHeight: h))
          .getNextFrame();
      final bd = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rgba = bd!.buffer.asUint8List();
      final regions = edgeRegions(rgba, w, h);
      if (regions.length >= 2) {
        twoPlus++;
      } else if (regions.length == 1) {
        one++;
      } else {
        zero++;
      }
      if (regions.length < 2) failing.add(file.uri.pathSegments.last);
    }
    // ignore: avoid_print
    print('REAL18 total=${files.length} twoPlus=$twoPlus one=$one zero=$zero');
    if (failing.isNotEmpty) {
      // ignore: avoid_print
      print('REAL18 failing=${failing.join(',')}');
    }
    expect(twoPlus, files.length,
        reason: 'twoPlus=$twoPlus one=$one zero=$zero / ${files.length}');
  }, timeout: const Timeout(Duration(minutes: 20)));
}
