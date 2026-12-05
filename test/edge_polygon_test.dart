import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/edge_hough_fit.dart';

Future<(Uint8List, int, int)> _decode(String path) async {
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
  const cap = 'junqi_refereeimages';
  const real = '$cap/real_20261102';
  final cases = <String>[
    '$cap/CAP2009698698196664344.jpg',
    '$cap/CAP5362457389882348020.jpg',
    '$cap/CAP8748037553729217090.jpg',
    '$real/20261102_144518_525_photo2.jpg',
    '$real/20261102_144537_107_photo0.jpg',
  ];

  test('wall polygons are closed, rounded and not four-point quads', () async {
    for (final path in cases) {
      final (rgba, w, h) = await _decode(path);
      final polys = fitEdgePolygons(rgba, w, h);
      expect(polys.length, 2, reason: path);
      for (final p in polys) {
        expect(p.points.length, greaterThan(8), reason: path);
        expect(p.area, greaterThan(0), reason: path);
      }
    }
  });

  test('shared seam uses the same boundary points', () async {
    final (rgba, w, h) = await _decode('$real/20261102_144537_107_photo0.jpg');
    final polys = fitEdgePolygons(rgba, w, h);
    var best = double.infinity;
    for (final a in polys[0].points) {
      for (final b in polys[1].points) {
        final d = (a.$1 - b.$1) * (a.$1 - b.$1) +
            (a.$2 - b.$2) * (a.$2 - b.$2);
        if (d < best) best = d;
      }
    }
    expect(best, lessThan(4.0));
  });

  test('missing-corner pieces still close without sharp over-expansion',
      () async {
    for (final path in cases.skip(1).take(2)) {
      final (rgba, w, h) = await _decode(path);
      final seeds = fitEdgeRansacQuads(rgba, w, h);
      final polys = fitEdgePolygons(rgba, w, h);
      expect(polys.length, 2, reason: path);
      for (var i = 0; i < 2; i++) {
        final ratio = polys[i].area / seeds[i].area;
        expect(ratio, greaterThan(0.55), reason: '$path[$i]');
        expect(ratio, lessThan(1.10), reason: '$path[$i]');
      }
    }
  });

  test('colour reads directly from the wall polygon', () async {
    final path = '$real/20261102_144537_107_photo0.jpg';
    final bytes = await File(path).readAsBytes();
    final frame = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
    final ow = frame.image.width, oh = frame.image.height;
    final (rgba, w, h) = await _decode(path);
    final polys = fitEdgePolygons(rgba, w, h);
    expect(polys.length, 2);
    final got = <String>[];
    for (final p in polys) {
      final a = await ColorDetector().analyzeColor(
        path,
        Rect.fromLTRB(p.minX * ow / w, p.minY * oh / h,
            p.maxX * ow / w, p.maxY * oh / h),
        cornerPoints: [
          for (final q in p.points)
            Offset(q.$1 * ow / w, q.$2 * oh / h),
        ],
        trustedTightQuad: true,
      );
      got.add('${a.bgColor.name}/${a.textColor.name}');
    }
    got.sort();
    expect(got, ['blue/white', 'white/red']);
  });

  test('fitEdgePolygons uses keep segments', () async {
    final (rgba, w, h) = await _decode('junqi_refereeimages/CAP2009698698196664344.jpg');
    final polys = fitEdgePolygons(rgba, w, h);
    expect(polys.length, greaterThan(0));
  });
}
