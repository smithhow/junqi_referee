import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';
import 'package:junqi_referee/services/piece_locator.dart';

Uint8List _canvas(int w, int h, int r, int g, int b) {
  final px = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    px[i * 4] = r;
    px[i * 4 + 1] = g;
    px[i * 4 + 2] = b;
    px[i * 4 + 3] = 255;
  }
  return px;
}

void _fill(Uint8List px, int w, int x0, int y0, int x1, int y1, int r, int g,
    int b) {
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      final i = (y * w + x) * 4;
      px[i] = r;
      px[i + 1] = g;
      px[i + 2] = b;
    }
  }
}

void main() {
  group('mergeLineSegments', () {
    test('near duplicate keeps the longer segment', () {
      const short = LineSegment(
        normalDeg: 45,
        rho: 100,
        support: 50,
        ax: 0,
        ay: 0,
        bx: 50,
        by: 0,
      );
      const long = LineSegment(
        normalDeg: 47,
        rho: 102,
        support: 120,
        ax: 0,
        ay: 0,
        bx: 120,
        by: 0,
      );
      final merged = mergeLineSegments([short], [long]);
      expect(merged.length, 1);
      expect(merged.single.support, 120);
    });

    test('different angle and rho are both kept', () {
      const a = LineSegment(
        normalDeg: 45,
        rho: 100,
        support: 50,
        ax: 0,
        ay: 0,
        bx: 50,
        by: 0,
      );
      const b = LineSegment(
        normalDeg: 90,
        rho: 120,
        support: 50,
        ax: 0,
        ay: 0,
        bx: 50,
        by: 0,
      );
      final merged = mergeLineSegments([a], [b]);
      expect(merged.length, 2);
    });
  });

  group('splitUnionQuadBySeam', () {
    test('two colours split at the actual colour transition', () {
      const w = 300, h = 200;
      final px = _canvas(w, h, 100, 100, 100);
      _fill(px, w, 60, 60, 180, 140, 40, 90, 200);
      _fill(px, w, 180, 60, 240, 140, 60, 160, 90);
      const union = RectCandidate(
        cx: 150,
        cy: 100,
        sideA: 180,
        sideB: 80,
        angleDeg: 0,
        score: 0.8,
        edgeSupport: 0.8,
      );
      final parts = splitUnionQuadBySeam(union, px, w, h);
      expect(parts.length, 2);
      final centers = parts.map((p) => p.cx).toList()..sort();
      expect(centers[0], closeTo(120, 6));
      expect(centers[1], closeTo(210, 6));
      final splitLengths = parts.map((p) => p.sideA).toList()..sort();
      expect(splitLengths[0], closeTo(60, 8));
      expect(splitLengths[1], closeTo(120, 8));
      for (final p in parts) {
        expect(p.sideB, closeTo(80, 3));
        expect(p.angleDeg, closeTo(0, 1));
      }
    });

    test('same colour falls back to the strongest internal edge', () {
      const w = 300, h = 200;
      final px = _canvas(w, h, 100, 100, 100);
      _fill(px, w, 60, 60, 240, 140, 60, 160, 90);
      // Dark seam line inside the union, parallel to the short sides.
      _fill(px, w, 179, 60, 181, 140, 20, 40, 20);
      const union = RectCandidate(
        cx: 150,
        cy: 100,
        sideA: 180,
        sideB: 80,
        angleDeg: 0,
        score: 0.8,
        edgeSupport: 0.8,
      );
      final parts = splitUnionQuadBySeam(union, px, w, h);
      expect(parts.length, 2);
      final centers = parts.map((p) => p.cx).toList()..sort();
      expect(centers[0], closeTo(120, 10));
      expect(centers[1], closeTo(210, 10));
    });

    test('uniform colour falls back to the midpoint', () {
      const w = 300, h = 200;
      final px = _canvas(w, h, 100, 100, 100);
      _fill(px, w, 60, 60, 240, 140, 60, 160, 90);
      const union = RectCandidate(
        cx: 150,
        cy: 100,
        sideA: 180,
        sideB: 80,
        angleDeg: 0,
        score: 0.8,
        edgeSupport: 0.8,
      );
      final parts = splitUnionQuadBySeam(union, px, w, h);
      expect(parts.length, 2);
      final centers = parts.map((p) => p.cx).toList()..sort();
      expect(centers[0], closeTo(105, 5));
      expect(centers[1], closeTo(195, 5));
    });

    test('single-piece aspect is returned unchanged', () {
      const w = 300, h = 200;
      final px = _canvas(w, h, 100, 100, 100);
      _fill(px, w, 90, 60, 210, 140, 60, 160, 90);
      const single = RectCandidate(
        cx: 150,
        cy: 100,
        sideA: 120,
        sideB: 80,
        angleDeg: 0,
        score: 0.8,
        edgeSupport: 0.8,
      );
      final parts = splitUnionQuadBySeam(single, px, w, h);
      expect(parts.length, 1);
      expect(parts.single, same(single));
    });
  });

  group('trusted aspect bound', () {
    test('a 2.8-aspect pure quad is trusted', () {
      const w = 300, h = 200;
      final px = _canvas(w, h, 100, 100, 100);
      _fill(px, w, 60, 20, 240, 180, 60, 160, 90);
      const union = RectCandidate(
        cx: 150,
        cy: 100,
        sideA: 180,
        sideB: 64,
        angleDeg: 0,
        score: 0.9,
        edgeSupport: 0.9,
      );
      expect(isTrustedTightQuad(union, px, w, h), isTrue);
    });
  });
}
