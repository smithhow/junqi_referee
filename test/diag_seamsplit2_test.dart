import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_classifier.dart';
import 'package:junqi_referee/services/line_detector.dart';
import 'package:junqi_referee/services/piece_locator.dart';

PieceColor? _bg(HSVColor c) {
  if (c.v > 0.70 && c.s < 0.25) return PieceColor.white;
  if (c.h >= 190 && c.h < 270 && c.b > c.g * 1.1) return PieceColor.blue;
  if (c.h >= 80 && c.h < 190) return PieceColor.green;
  if (c.h < 80 && c.r > c.g * 1.02) return PieceColor.yellow;
  return null;
}

bool _inQuad(double x, double y, List<(double, double)> cs) {
  var inside = false;
  for (var i = 0, j = cs.length - 1; i < cs.length; j = i++) {
    final xi = cs[i].$1, yi = cs[i].$2;
    final xj = cs[j].$1, yj = cs[j].$2;
    if ((yi > y) != (yj > y) &&
        x < (xj - xi) * (y - yi) / (yj - yi) + xi) {
      inside = !inside;
    }
  }
  return inside;
}

Map<PieceColor, int> _sample(RectCandidate r, List<int> rgba, int w, int h) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final p in cs) {
    if (p.$1 < x0) x0 = p.$1;
    if (p.$1 > x1) x1 = p.$1;
    if (p.$2 < y0) y0 = p.$2;
    if (p.$2 > y1) y1 = p.$2;
  }
  final counts = <PieceColor, int>{};
  for (var y = y0.round(); y <= y1.round(); y += 2) {
    for (var x = x0.round(); x <= x1.round(); x += 2) {
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      if (!_inQuad(x.toDouble(), y.toDouble(), cs)) continue;
      final o = (y * w + x) * 4;
      final c = _bg(HSVColor.fromRgb(rgba[o], rgba[o + 1], rgba[o + 2]));
      if (c != null) counts[c] = (counts[c] ?? 0) + 1;
    }
  }
  return counts;
}

Future<void> _run(String tag, String path) async {
  final bytes = await File(path).readAsBytes();
  final codec = await ui.instantiateImageCodec(bytes);
  final f0 = await codec.getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  const target = 480;
  final k = target / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final frame =
      await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h))
          .getNextFrame();
  final bd = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final rgba = bd!.buffer.asUint8List();
  final grad = sobelGradientsColor(rgba, w, h);
  final hough = detectHoughSegments(grad, w, h);
  final oriented = detectLines(grad, w, h);
  final merged = mergeLineSegments(hough, oriented);
  final picked = selectLinesForRects(merged, maxLines: 80);
  final scale = math.max(w, h) / 480.0;
  final scored = candidateRects(
        picked,
        minSidePx: 45.0 * scale,
        maxSidePx: 175.0 * scale,
        maxAspectRatio: 3.2,
      )
          .map((r) => scoreRect(r, grad, w, h))
          .where((r) => r.score >= 0.35)
          .toList();
  final selected = selectTightPieceCandidates(scored, rgba, w, h);
  final out = <RectCandidate>[];
  for (final r in selected) {
    final aspect =
        math.max(r.sideA, r.sideB) / math.max(1e-6, math.min(r.sideA, r.sideB));
    if (aspect > 2.0) {
      final parts = splitUnionQuadBySeam(r, rgba, w, h);
      for (final p in parts) {
        out.add(scoreRect(p, grad, w, h));
      }
    } else {
      out.add(r);
    }
  }
  // ignore: avoid_print
  print('DIAG|$tag|lines=${hough.length}+${oriented.length}->${merged.length} '
      'cand=${scored.length} selected=${selected.length} out=${out.length}');
  for (final p in out) {
    final c = _sample(p, rgba, w, h);
    final sorted = c.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final aspect =
        math.max(p.sideA, p.sideB) / math.max(1e-6, math.min(p.sideA, p.sideB));
    // ignore: avoid_print
    print('DIAG|$tag|piece cx=${p.cx.toStringAsFixed(1)} '
        'cy=${p.cy.toStringAsFixed(1)} '
        'A=${p.sideA.toStringAsFixed(1)} B=${p.sideB.toStringAsFixed(1)} '
        'aspect=${aspect.toStringAsFixed(2)} '
        'colors=${sorted.take(3).map((e) => '${e.key.name}:${e.value}').join(',')}');
  }
}

void main() {
  test('seam split host diagnostic', () async {
    await _run(
      'short',
      r'C:\Users\Administrator\AppData\Local\Temp\opencode\shortedge\20261019_205824_697_photo0.jpg',
    );
    await _run(
      'long',
      r'C:\Users\Administrator\AppData\Local\Temp\opencode\shortedge\20261019_205730_473_photo0.jpg',
    );
  });
}
