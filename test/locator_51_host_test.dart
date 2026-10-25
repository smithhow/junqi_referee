import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';
import 'package:junqi_referee/services/piece_locator.dart';

void main() {
  test('51 张真值图：纯定位器管线选出几颗', () async {
    final dir = Directory(r'D:\junqi_referee\junqi_refereeimages');
    if (!dir.existsSync()) return; // 无图集环境（CI/别的机器）跳过
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .where((f) => f.path.toLowerCase().endsWith('.jpg'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    var two = 0, one = 0, zero = 0, other = 0;
    final oneList = <String>[];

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

      final grad = sobelGradientsColor(rgba, w, h);
      final lines =
          mergeLineSegments(detectHoughSegments(grad, w, h), detectLines(grad, w, h));
      final picked = selectLinesForRects(lines, maxLines: 80);
      final scale = (w > h ? w : h) / 480.0;
      final scored = candidateRects(picked,
              minSidePx: 45.0 * scale,
              maxSidePx: 175.0 * scale,
              maxAspectRatio: 3.2)
          .map((r) => scoreRect(r, grad, w, h))
          .where((r) => r.score >= 0.35)
          .toList();
      final sel = selectTightPieceCandidates(scored, rgba, w, h);
      final n = sel.length;
      if (n >= 2) {
        two++;
      } else if (n == 1) {
        one++;
        oneList.add(file.uri.pathSegments.last);
      } else if (n == 0) {
        zero++;
      } else {
        other++;
      }
    }

    // ignore: avoid_print
    print('HOST51 total=${files.length} two=$two one=$one zero=$zero other=$other');
    for (final s in oneList) {
      // ignore: avoid_print
      print('HOST51 one: $s');
    }
    expect(files.length, greaterThan(40));
    // A/B 改动后：51 张真值图应仍全部选出 2 颗棋子（几何/选子未回退）。
    expect(two, files.length,
        reason: '定位器选子回退：two=$two / ${files.length}');
  }, timeout: const Timeout(Duration(minutes: 20)));
}
