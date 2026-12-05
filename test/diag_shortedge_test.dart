import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';
import 'package:junqi_referee/services/piece_locator.dart';

void main() {
  test('shortedge line dump', () async {
    final path = r'C:\Users\Administrator\AppData\Local\Temp\opencode\shortedge\20261019_205824_697_photo0.jpg';
    final bytes = await File(path).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final ow = frame.image.width, oh = frame.image.height;
    final target = 480;
    final k = target / (ow > oh ? ow : oh);
    final w = (ow * k).round(), h = (oh * k).round();
    final f2 = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
    final bd = await f2.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final rgba = bd!.buffer.asUint8List();
    final grad = sobelGradientsColor(rgba, w, h);

    void dump(String label, List<LineSegment> ls) {
      // ignore: avoid_print
      print('DGLINE|$label|n=${ls.length}');
      for (final l in ls) {
        // ignore: avoid_print
        print('DGLINE|$label|normal=${l.normalDeg.toStringAsFixed(1)} rho=${l.rho.toStringAsFixed(1)} sup=${l.support} st=${l.straightness.toStringAsFixed(2)} ax=${l.ax?.toStringAsFixed(0)} ay=${l.ay?.toStringAsFixed(0)} bx=${l.bx?.toStringAsFixed(0)} by=${l.by?.toStringAsFixed(0)}');
      }
    }
    dump('default', detectLines(grad, w, h));
    dump('relaxed', detectLines(grad, w, h, maxPerpDevPx: 4.0, minStraightness: 0.3));

    // PRODUCTION path: detectHoughSegments -> candidateRects -> score -> selectTightPieceCandidates
    final hs = detectHoughSegments(grad, w, h);
    // ignore: avoid_print
    print('DGH|n=${hs.length}');
    for (final l in hs) {
      // ignore: avoid_print
      print('DGHSEG|normal=${l.normalDeg.toStringAsFixed(1)} rho=${l.rho.toStringAsFixed(1)} sup=${l.support} ax=${l.ax?.toStringAsFixed(0)} ay=${l.ay?.toStringAsFixed(0)} bx=${l.bx?.toStringAsFixed(0)} by=${l.by?.toStringAsFixed(0)}');
    }
    final picked2 = selectLinesForRects(hs, maxLines: 80);
    final scale = (w > h ? w : h) / 480.0;
    final minSide = 45.0 * scale, maxSide = 175.0 * scale;
    var rects2 = candidateRects(picked2, minSidePx: minSide, maxSidePx: maxSide)
        .map((r) => scoreRect(r, grad, w, h))
        .where((r) => r.score >= 0.35)
        .toList();
    // ignore: avoid_print
    print('DGCAND|scored=${rects2.length}');
    rects2.sort((a, b) => b.score.compareTo(a.score));
    for (final r in rects2.take(12)) {
      final mn = r.sideA < r.sideB ? r.sideA : r.sideB;
      final mx = r.sideA < r.sideB ? r.sideB : r.sideA;
      // ignore: avoid_print
      print('DGCAND|score=${r.score.toStringAsFixed(2)} sideA=${r.sideA.toStringAsFixed(0)} sideB=${r.sideB.toStringAsFixed(0)} aspect=${(mx / (mn <= 0 ? 1 : mn)).toStringAsFixed(2)}');
    }
    final sel = selectTightPieceCandidates(rects2, rgba, w, h);
    // ignore: avoid_print
    print('DGSEL|n=${sel.length}');
  });
}
