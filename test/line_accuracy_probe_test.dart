import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';

/// HOST-ONLY line accuracy probe (diagnostic).
///
/// Mirrors the decode + downscale path of PieceLocator.locate (workingLongSide=480),
/// then runs the EXACT locator pipeline pieces: toGray -> sobelGradients -> detectLines
/// with the production defaults. Prints every detected line in working-resolution coords.
void main() {
  test('probe detectLines on CAP4736614673282129686.jpg', () async {
    const imagePath =
        r'D:\junqi_referee\junqi_refereeimages\CAP4736614673282129686.jpg';
    const workingLongSide = 480;

    final bytes = await File(imagePath).readAsBytes();
    final codec = await instantiateImageCodec(bytes);
    final frame0 = await codec.getNextFrame();
    final origW = frame0.image.width;
    final origH = frame0.image.height;
    final origLong = origW > origH ? origW : origH;

    final target = workingLongSide <= 0 ? origLong : workingLongSide;
    late int w, h;
    var frame = frame0;
    if (origLong != target) {
      final k = target / origLong;
      w = (origW * k).round();
      h = (origH * k).round();
      frame = await (await instantiateImageCodec(bytes,
              targetWidth: w, targetHeight: h))
          .getNextFrame();
    } else {
      w = origW;
      h = origH;
    }
    final back = origW / w;

    final bd = await frame.image.toByteData(format: ImageByteFormat.rawRgba);
    final rgba = bd!.buffer.asUint8List();

    final gray = toGray(rgba, w, h);
    final grad = sobelGradients(gray, w, h);
    final lines = detectLines(grad, w, h);

    print('IMGSIZE|${origW}x$origH');
    print('SCALE|back=$back');
    print('NLINES|${lines.length}');
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      print('LINE|$i|${l.normalDeg.toStringAsFixed(3)}|'
          '${l.rho.toStringAsFixed(3)}|${l.support}');
    }
  });
}
