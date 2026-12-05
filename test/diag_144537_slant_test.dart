import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_hough_fit.dart';

const path =
    r'D:\junqi_referee\junqi_refereeimages\real_20261102\20261102_144537_107_photo0.jpg';

Future<(Uint8List, int, int)> load() async {
  final bytes = await File(path).readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  const t = 480;
  final k = t / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final f = await (await ui.instantiateImageCodec(bytes,
          targetWidth: w, targetHeight: h))
      .getNextFrame();
  final bd = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h);
}

void main() {
  test('144537 slant debug', () async {
    final (rgba, w, h) = await load();
    final q = fitEdgeRansacQuads(rgba, w, h, debug: true);
    // ignore: avoid_print
    print('SLANT n=${q.length}');
    for (var i = 0; i < q.length; i++) {
      // ignore: avoid_print
      print('SLANT Q$i ${q[i].quad.map((p) => "(${p.$1.toStringAsFixed(1)},${p.$2.toStringAsFixed(1)})").join(" ")}');
      final s = q[i].quad;
      for (var k = 0; k < 4; k++) {
        final a = s[k], b = s[(k + 1) % 4];
        final ang = (b.$1 - a.$1).abs() < 0.01
            ? 90.0
            : (b.$2 - a.$2) / (b.$1 - a.$1) * 180 / 3.14159265;
        // ignore: avoid_print
        print('SLANT Q$i side$k ${a.toString()} -> ${b.toString()} slopeDeg=${ang.toStringAsFixed(1)}');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
