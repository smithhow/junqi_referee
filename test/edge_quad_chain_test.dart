import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart';

void main() {
  test('traceChains follows a horizontal line and drops too-short dots', () {
    const w = 40, h = 20;
    final e = Uint8List(w * h);
    for (var x = 5; x < 35; x++) {
      e[10 * w + x] = 1;
    } // 30px 横线
    e[2 * w + 2] = 1; // 孤立 1px
    final chains = traceChains(e, w, h, minLen: 10);
    expect(chains.length, 1);
    expect(chains.first.px.length, 30);
    // 顺序连续：相邻链像素应 8 邻接
    final px = chains.first.px;
    for (var i = 1; i < px.length; i++) {
      final dx = (px[i] % w - px[i - 1] % w).abs();
      final dy = (px[i] ~/ w - px[i - 1] ~/ w).abs();
      expect(dx <= 1 && dy <= 1, isTrue);
    }
  });

  test('traceChains walks through a cross junction without losing a branch',
      () {
    const w = 40, h = 24;
    final e = Uint8List(w * h);
    final expected = <int>{};
    for (var x = 5; x <= 34; x++) {
      e[12 * w + x] = 1;
      expected.add(12 * w + x);
    }
    for (var y = 2; y <= 22; y++) {
      e[y * w + 20] = 1;
      expected.add(y * w + 20);
    }
    final chains = traceChains(e, w, h, minLen: 12);
    final covered = <int>{};
    for (final c in chains) {
      final px = c.px;
      covered.addAll(px);
      for (var i = 1; i < px.length; i++) {
        final dx = (px[i] % w - px[i - 1] % w).abs();
        final dy = (px[i] ~/ w - px[i - 1] ~/ w).abs();
        expect(dx <= 1 && dy <= 1, isTrue);
      }
    }
    expect(covered, expected);
  });

  test('fitSegments returns one segment for a straight chain', () {
    final px = [for (var x = 5; x < 35; x++) 10 * 40 + x];
    final segs = fitSegments(EdgeChain(px), 40, maxErr: 2.0);
    expect(segs.length, 1);
    expect(segs.first.len, closeTo(29, 2));
    expect(segs.first.angle.abs(), lessThan(0.2));
  });

  test('quadsFromSegments builds a 200x120 axis-aligned rect', () {
    const w = 400, h = 300;
    final segs = [
      const LineSeg(50, 50, 250, 50), // top
      const LineSeg(50, 170, 250, 170), // bottom
      const LineSeg(50, 50, 50, 170), // left
      const LineSeg(250, 50, 250, 170), // right
    ];
    final quads = quadsFromSegments(segs, w, h, minSide: 40);
    expect(quads.length, 1);
    final q = quads.first.corners;
    expect(q.length, 4);
  });

  test('quadsFromSegments drops a smaller quad contained in a larger one', () {
    const w = 400, h = 300;
    final segs = [
      const LineSeg(50, 50, 350, 50), // outer top
      const LineSeg(50, 250, 350, 250), // outer bottom
      const LineSeg(50, 50, 50, 250), // outer left
      const LineSeg(350, 50, 350, 250), // outer right
      const LineSeg(150, 120, 250, 120), // inner top
      const LineSeg(150, 180, 250, 180), // inner bottom
      const LineSeg(150, 120, 150, 180), // inner left
      const LineSeg(250, 120, 250, 180), // inner right
    ];
    final quads = quadsFromSegments(segs, w, h, minSide: 40);
    expect(quads.length, 1);
  });
}
