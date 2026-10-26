import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/blob_quad.dart';

void main() {
  test('blob quad on CAP5044', () async {
    const path =
        r'D:\junqi_referee\junqi_refereeimages\CAP5044189440407508075.jpg';
    final bytes = await File(path).readAsBytes();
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
    final back = origW / w;
    // ignore: avoid_print
    print('QUADS|n=${quads.length}|w=$w|h=$h|back=$back');
    for (final q in quads) {
      // ignore: avoid_print
      print('BQ|${q.map((c) => '${(c.$1 * back).toStringAsFixed(1)},'
          '${(c.$2 * back).toStringAsFixed(1)}').join(';')}');
    }
  });
}
