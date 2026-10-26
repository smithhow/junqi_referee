import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/blob_quad.dart';

void main() {
  test('blob quads over 51 images: exactly 2 pieces each', () async {
    final dir = Directory(r'D:\junqi_referee\junqi_refereeimages');
    if (!dir.existsSync()) return;
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .where((f) => f.path.toLowerCase().endsWith('.jpg'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    var twoPlus = 0, one = 0, zero = 0;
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
      final quads = colorBlobQuads(rgba, w, h);
      if (quads.length >= 2) {
        twoPlus++;
      } else if (quads.length == 1) {
        one++;
      } else {
        zero++;
      }
    }
    // ignore: avoid_print
    print('SUM51 total=${files.length} twoPlus=$twoPlus one=$one zero=$zero');
    expect(twoPlus, files.length,
        reason: 'twoPlus=$twoPlus one=$one zero=$zero / ${files.length}');
  }, timeout: const Timeout(Duration(minutes: 20)));
}
