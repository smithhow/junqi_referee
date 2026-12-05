import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/edge_hough_fit.dart';

Future<(Uint8List, int, int, int, int)> decode(String path) async {
  final bytes = await File(path).readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  const target = 480;
  final k = target / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final f = await (await ui.instantiateImageCodec(bytes,
          targetWidth: w, targetHeight: h))
      .getNextFrame();
  final bd = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h, ow, oh);
}

void main() {
  const cap = 'junqi_refereeimages';
  const real = '$cap/real_20261102';
  final cases = <(String, List<String>)>[
    ('$cap/CAP2183954375210977305.jpg', ['blue/white', 'yellow/green']),
    ('$cap/CAP390721510020765340.jpg', ['blue/white', 'yellow/green']),
    ('$cap/CAP5402836410673998358.jpg', ['green/yellow', 'yellow/green']),
    ('$cap/CAP2009698698196664344.jpg', ['blue/white', 'white/red']),
    ('$cap/CAP5362457389882348020.jpg', ['green/yellow', 'white/red']),
    ('$cap/CAP8748037553729217090.jpg', ['green/yellow', 'white/red']),
    ('$real/20261102_144518_525_photo0.jpg', ['blue/white', 'green/yellow']),
    ('$real/20261102_144518_525_photo1.jpg', ['blue/white', 'green/yellow']),
    ('$real/20261102_144518_525_photo2.jpg', ['blue/white', 'green/yellow']),
    ('$real/20261102_144625_891_photo1.jpg', ['blue/white', 'yellow/green']),
  ];

  test('quads follow the piece borders', () async {
    for (final (path, want) in cases) {
      final (rgba, w, h, ow, oh) = await decode(path);
      final quads = fitEdgeRansacQuads(rgba, w, h);
      expect(quads.length, 2, reason: path);
      final backX = ow / w, backY = oh / h;
      final got = <String>[];
      for (final q in quads) {
        final xs = q.quad.map((e) => e.$1).toList();
        final ys = q.quad.map((e) => e.$2).toList();
        final box = Rect.fromLTRB(xs.reduce((a, b) => a < b ? a : b) * backX,
            ys.reduce((a, b) => a < b ? a : b) * backY,
            xs.reduce((a, b) => a > b ? a : b) * backX,
            ys.reduce((a, b) => a > b ? a : b) * backY);
        final a = await ColorDetector().analyzeColor(
          path,
          box,
          cornerPoints: [
            for (final p in q.quad)
              Offset(p.$1 * backX, p.$2 * backY),
          ],
          trustedTightQuad: true,
        );
        got.add('${a.bgColor.name}/${a.textColor.name}');
      }
      got.sort();
      expect(got, want, reason: path);
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
