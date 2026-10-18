import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/line_detector.dart';
import 'package:junqi_referee/services/piece_locator.dart';

/// A tight quad is trusted only when it is a single, well-filled piece:
/// - one background colour dominates the sampled quad (purity),
/// - its side ratio is piece-like (not a 2:1 union),
/// - it has real edge support,
/// - both pieces of a pair are comparable in size.
///
/// These tests lock the gate so a legacy/union box can never be direct-read.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const root = r'D:\junqi_referee\junqi_refereeimages';

  group('isTrustedTightQuad', () {
    Uint8List synthetic({required bool withSecondPiece}) {
      const w = 240, h = 240;
      final rgba = Uint8List(w * h * 4);
      for (var i = 0; i < w * h; i++) {
        final o = i * 4;
        rgba[o] = 70;
        rgba[o + 1] = 70;
        rgba[o + 2] = 70;
        rgba[o + 3] = 255;
      }
      void fill(int x0, int y0, int x1, int y1, int r, int g, int b) {
        for (var y = y0; y < y1; y++) {
          for (var x = x0; x < x1; x++) {
            final o = (y * w + x) * 4;
            rgba[o] = r;
            rgba[o + 1] = g;
            rgba[o + 2] = b;
          }
        }
      }

      // Painted yellow piece (g/b high) on a dark wooden-ish table.
      fill(20, 40, 120, 160, 205, 168, 28);
      if (withSecondPiece) fill(140, 40, 240, 160, 70, 130, 210);
      return rgba;
    }

    test('single well-filled piece -> trusted', () {
      final rgba = synthetic(withSecondPiece: false);
      const piece = RectCandidate(
        cx: 70,
        cy: 100,
        sideA: 100,
        sideB: 120,
        angleDeg: 0,
        score: 0.9,
        edgeSupport: 0.9,
      );
      expect(isTrustedTightQuad(piece, rgba, 240, 240), isTrue);
    });

    test('union covering two pieces -> not trusted', () {
      final rgba = synthetic(withSecondPiece: true);
      const union = RectCandidate(
        cx: 130,
        cy: 100,
        sideA: 220,
        sideB: 120,
        angleDeg: 0,
        score: 0.9,
        edgeSupport: 0.9,
      );
      expect(isTrustedTightQuad(union, rgba, 240, 240), isFalse);
    });

    test('low edge support / too small relative to its pair -> not trusted', () {
      final rgba = synthetic(withSecondPiece: false);
      const weak = RectCandidate(
        cx: 70,
        cy: 100,
        sideA: 100,
        sideB: 120,
        angleDeg: 0,
        score: 0.30,
        edgeSupport: 0.30,
      );
      expect(isTrustedTightQuad(weak, rgba, 240, 240), isFalse);

      const small = RectCandidate(
        cx: 70,
        cy: 100,
        sideA: 30,
        sideB: 36,
        angleDeg: 0,
        score: 0.9,
        edgeSupport: 0.9,
      );
      // Same piece but only a text-sized crop: area ratio to the trusted
      // pair-max area is far below 0.45.
      expect(
        isTrustedTightQuad(small, rgba, 240, 240, pairMaxArea: 12000),
        isFalse,
      );
    });
  });

  group('real-photo trust', () {
    test('CAP4824 selection rejects the union and keeps the two pieces',
        () async {
      final (w, h, rgba, grad) = await load('$root\\CAP4824980112248730747.jpg');
      final selected = tightSelection(rgba, grad, w, h);
      expect(selected.length, 2);
      expect(
        selected.any((r) => nearCenterArea(r, 77, 258, 8700)),
        isTrue,
        reason: 'missing blue piece: ${selected.map((e) => e.toString())}',
      );
      expect(
        selected.any((r) => nearCenterArea(r, 122, 197, 8100)),
        isTrue,
        reason: 'missing white piece: ${selected.map((e) => e.toString())}',
      );
      expect(
        selected.where((r) => r.area > 20000),
        isEmpty,
        reason: 'the 220x120 union must not be selected as a piece',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('CAP7668 keeps the low-purity green piece (band is green)', () async {
      final (w, h, rgba, grad) =
          await load('$root\\CAP7668362899832965431.jpg');
      final selected = tightSelection(rgba, grad, w, h);
      expect(selected.length, 2);
      final green = selected.firstWhere(
        (r) => (r.cx - 133).abs() < 10 && (r.cy - 258).abs() < 10,
        orElse: () => throw StateError('green piece not selected: '
            '${selected.map((e) => e.toString())}'),
      );
      expect(tightQuadFill(green, rgba, w, h)?.color, PieceColor.green);
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('CAP3588 does not select the 15k two-piece union', () async {
      final (w, h, rgba, grad) =
          await load('$root\\CAP3588541894171389027.jpg');
      final selected = tightSelection(rgba, grad, w, h);
      expect(
        selected.where((r) => r.area > 12000),
        isEmpty,
        reason: 'the union must fall back to the previous path: '
            '${selected.map((e) => e.toString())}',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('CAP1627 both pieces remain trusted against the median size',
        () async {
      final (w, h, rgba, grad) =
          await load('$root\\CAP1627400279334580155.jpg');
      final selected = tightSelection(rgba, grad, w, h);
      expect(selected.length, 2);
      final areas = selected.map((r) => r.area).toList()..sort();
      final median = areas[areas.length ~/ 2].toDouble();
      expect(
        selected.every((r) =>
            isTrustedTightQuad(r, rgba, w, h, pairMaxArea: median)),
        isTrue,
        reason: 'both pieces must stay trusted: '
            '${selected.map((e) => e.toString())}',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('CAP3880 mixed band is not direct-read as green', () async {
      final (w, h, rgba, grad) = await load('$root\\CAP3880746878605066810.jpg');
      final selected = tightSelection(rgba, grad, w, h);
      final white = selected.firstWhere(
        (r) => near(r, 125, 272, 96, 111, sideTol: 0.12),
        orElse: () => throw StateError('white quad not selected: '
            '${selected.map((e) => e.toString())}'),
      );
      final det = ColorDetector()..saveDebugImages = false;
      final quad = [
        for (final c in white.corners()) Offset(c.$1 * 4, c.$2 * 4),
      ];
      final res = await det.analyzeColor(
        '$root\\CAP3880746878605066810.jpg',
        bboxOf(white),
        cornerPoints: quad,
        trustedTightQuad: true,
      );
      expect(
        res.bgColor,
        isNot(PieceColor.green),
        reason: 'the band is white+green (mixed); direct read must fall back',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}

Future<(int, int, Uint8List, Gradients)> load(String path) async {
  final bytes = await File(path).readAsBytes();
  final codec = await instantiateImageCodec(bytes);
  final frame0 = await codec.getNextFrame();
  final origW = frame0.image.width, origH = frame0.image.height;
  final origLong = origW > origH ? origW : origH;
  const target = 480;
  final k = target / origLong;
  final w = (origW * k).round(), h = (origH * k).round();
  final frame = await (await instantiateImageCodec(
    bytes,
    targetWidth: w,
    targetHeight: h,
  )).getNextFrame();
  final bd = await frame.image.toByteData(format: ImageByteFormat.rawRgba);
  return (w, h, bd!.buffer.asUint8List(), sobelGradientsColor(bd.buffer.asUint8List(), w, h));
}

List<RectCandidate> tightSelection(
    Uint8List rgba, Gradients grad, int w, int h) {
  final minSide = w * 0.04, maxSide = w * 0.60;
  final all = candidateRects(
    selectLinesForRects(detectLines(grad, w, h)),
    minSidePx: minSide,
    maxSidePx: maxSide,
  )
      .map((r) => scoreRect(r, grad, w, h))
      .where((r) => r.score >= 0.35)
      .toList();
  return selectTightPieceCandidates(all, rgba, w, h);
}

(double, double) centerOf(RectCandidate r) {
  final cs = r.corners();
  var x = 0.0, y = 0.0;
  for (final c in cs) {
    x += c.$1;
    y += c.$2;
  }
  return (x / cs.length, y / cs.length);
}

bool near(
  RectCandidate r,
  double ex,
  double ey,
  double shortSide,
  double longSide, {
  double sideTol = 0.10,
}) {
  final c = centerOf(r);
  final a = r.sideA < r.sideB ? (r.sideA, r.sideB) : (r.sideB, r.sideA);
  return (c.$1 - ex).abs() <= 10 &&
      (c.$2 - ey).abs() <= 10 &&
      (a.$1 - shortSide).abs() <= shortSide * sideTol &&
      (a.$2 - longSide).abs() <= longSide * sideTol;
}

/// Same piece at the same place, with piece-like area (rotation/axis flip of
/// the tight quad may swap sideA/sideB or change a few percent).
bool nearCenterArea(
  RectCandidate r,
  double ex,
  double ey,
  double area,
) {
  final c = centerOf(r);
  final longSide = math.max(r.sideA, r.sideB);
  final shortSide = math.min(r.sideA, r.sideB);
  return (c.$1 - ex).abs() <= 10 &&
      (c.$2 - ey).abs() <= 10 &&
      (r.area - area).abs() <= area * 0.25 &&
      longSide / shortSide <= 1.85;
}

Rect bboxOf(RectCandidate r) {
  final cs = r.corners();
  var l = double.infinity, t = double.infinity;
  var rr = double.negativeInfinity, b = double.negativeInfinity;
  for (final p in cs) {
    l = math.min(l, p.$1);
    t = math.min(t, p.$2);
    rr = math.max(rr, p.$1);
    b = math.max(b, p.$2);
  }
  return Rect.fromLTRB(l, t, rr, b);
}
