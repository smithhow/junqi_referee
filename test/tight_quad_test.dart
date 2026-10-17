import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';
import 'package:junqi_referee/services/piece_locator.dart';

LineSegment seg(
  double normalDeg,
  double rho,
  double ax,
  double ay,
  double bx,
  double by,
) => LineSegment(
  normalDeg: normalDeg,
  rho: rho,
  support: 50,
  ax: ax,
  ay: ay,
  bx: bx,
  by: by,
);

List<RectCandidate> dedupByGeometry(List<RectCandidate> rs) =>
    suppressOverlaps(rs, iouThreshold: 0.8);

List<RectCandidate> uniformScore(List<RectCandidate> rs) => [
  for (final r in rs) r.copyWith(score: 1, edgeSupport: 1),
];

(double, double) center(RectCandidate r) {
  final cs = r.corners();
  var x = 0.0, y = 0.0;
  for (final c in cs) {
    x += c.$1;
    y += c.$2;
  }
  return (x / cs.length, y / cs.length);
}

(double, double) sortedSides(RectCandidate r) {
  final a = r.sideA, b = r.sideB;
  return a < b ? (a, b) : (b, a);
}

bool nearPiece(
  RectCandidate r,
  double ex,
  double ey,
  double shortSide,
  double longSide, {
  double centerTol = 20,
  double sideTol = 0.22,
}) {
  final c = center(r);
  final s = sortedSides(r);
  return (c.$1 - ex).abs() <= centerTol &&
      (c.$2 - ey).abs() <= centerTol &&
      (s.$1 - shortSide).abs() <= shortSide * sideTol &&
      (s.$2 - longSide).abs() <= longSide * sideTol;
}

bool containsPoint(RectCandidate r, double x, double y) {
  final cs = r.corners();
  var inside = false;
  for (var i = 0, j = cs.length - 1; i < cs.length; j = i++) {
    final xi = cs[i].$1, yi = cs[i].$2;
    final xj = cs[j].$1, yj = cs[j].$2;
    if ((yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi) {
      inside = !inside;
    }
  }
  return inside;
}

Future<(int, int, Gradients)> loadGradients(String imagePath) async {
  final bytes = await File(imagePath).readAsBytes();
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
  return (w, h, sobelGradientsColor(bd!.buffer.asUint8List(), w, h));
}

Future<(int, int, Uint8List)> loadRgba(String imagePath) async {
  final bytes = await File(imagePath).readAsBytes();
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
  return (w, h, bd!.buffer.asUint8List());
}

List<RectCandidate> locatorTopCandidates(
  List<LineSegment> lines,
  Gradients grad,
  int w,
  int h,
  Uint8List rgba,
) {
  final minSide = w * 0.04, maxSide = w * 0.60;
  final all = candidateRects(
    selectLinesForRects(lines),
    minSidePx: minSide,
    maxSidePx: maxSide,
  ).map((r) => scoreRect(r, grad, w, h)).where((r) => r.score >= 0.35).toList();
  final selected = selectTightPieceCandidates(all, rgba, w, h);
  if (selected.isNotEmpty) return selected;
  var rs = suppressCompositeRects(all);
  rs = suppressOverlaps(rs)..sort((a, b) => b.score.compareTo(a.score));
  return rs.take(12).toList();
}

void main() {
  group('candidateRects 用线段端点组装紧四边形', () {
    test('两个相邻方块共享中线 -> 两个紧四边形，不是并集', () {
      final lines = [
        seg(90, 50, 50, 50, 150, 50),
        seg(90, 100, 50, 100, 150, 100),
        seg(0, 50, 50, 50, 50, 100),
        seg(0, 100, 100, 50, 100, 100),
        seg(0, 150, 150, 50, 150, 100),
      ];
      final rects = dedupByGeometry(
        suppressCompositeRects(
          uniformScore(candidateRects(lines, minSidePx: 20, maxSidePx: 160)),
        ),
      );
      expect(
        rects.length,
        2,
        reason:
            '应只有左右两个 50x50，实际 ${rects.map((e) => '${e.sideA.toStringAsFixed(0)}x${e.sideB.toStringAsFixed(0)}@(${e.cx.toStringAsFixed(0)},${e.cy.toStringAsFixed(0)})').toList()}',
      );
      final centers = rects.map((r) => center(r)).toList();
      expect(
        centers.any((c) => (c.$1 - 75).abs() < 3 && (c.$2 - 75).abs() < 3),
        isTrue,
      );
      expect(
        centers.any((c) => (c.$1 - 125).abs() < 3 && (c.$2 - 75).abs() < 3),
        isTrue,
      );
      for (final r in rects) {
        expect(r.area, closeTo(2500, 1));
      }
    });

    test('单个方块 -> 一个紧四边形', () {
      final lines = [
        seg(90, 50, 50, 50, 100, 50),
        seg(90, 100, 50, 100, 100, 100),
        seg(0, 50, 50, 50, 50, 100),
        seg(0, 100, 100, 50, 100, 100),
      ];
      final rects = dedupByGeometry(
        candidateRects(lines, minSidePx: 20, maxSidePx: 80),
      );
      expect(rects.length, 1);
      expect(rects.single.area, closeTo(2500, 1));
      final c = center(rects.single);
      expect(c.$1, closeTo(75, 1));
      expect(c.$2, closeTo(75, 1));
    });

    test('平行边相距很远且端点不重叠 -> 不外扩成并集', () {
      final lines = [
        seg(90, 50, 0, 50, 20, 50),
        seg(90, 100, 60, 100, 80, 100),
        seg(0, 0, 0, 50, 0, 100),
        seg(0, 80, 80, 50, 80, 100),
      ];
      final rects = dedupByGeometry(
        candidateRects(lines, minSidePx: 20, maxSidePx: 90),
      );
      expect(rects, isEmpty, reason: '端点在水平方向只覆盖并集宽度的 1/4，不应凭无限直线外扩');
    });
  });

  group('CAP7940/CAP5477 host 候选检查', () {
    test('CAP7940 顶部候选包含两颗紧四边形且无跨两子的并集', () async {
      final (w, h, grad) = await loadGradients(
        r'D:\junqi_referee\junqi_refereeimages\CAP794010058739014263.jpg',
      );
      final (_, _, rgba) = await loadRgba(
        r'D:\junqi_referee\junqi_refereeimages\CAP794010058739014263.jpg',
      );
      final top =
          locatorTopCandidates(detectLines(grad, w, h), grad, w, h, rgba);
      expect(top.length, 2, reason: 'tight selection must return two pieces');
      expect(
        top.any((r) => nearPiece(r, 118.9, 256.7, 78, 112.7, sideTol: 0.10)),
        isTrue,
        reason: '缺蓝色紧四边形，实际 ${top.map((e) => e.toString()).toList()}',
      );
      expect(
        top.any((r) => nearPiece(r, 59.0, 203.5, 82.8, 112.6, sideTol: 0.10)),
        isTrue,
        reason: '缺黄色紧四边形，实际 ${top.map((e) => e.toString()).toList()}',
      );
      expect(
        top.where(
          (r) =>
              r.area > 15000 &&
              containsPoint(r, 118.9, 256.7) &&
              containsPoint(r, 59.0, 203.5),
        ),
        isEmpty,
        reason: '不应把同时包住两颗棋子的并集留在顶部候选',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('CAP5477 顶部候选包含两颗紧四边形且无跨两子的并集', () async {
      final (w, h, grad) = await loadGradients(
        r'D:\junqi_referee\junqi_refereeimages\CAP5477317465201779180.jpg',
      );
      final (_, _, rgba) = await loadRgba(
        r'D:\junqi_referee\junqi_refereeimages\CAP5477317465201779180.jpg',
      );
      final top =
          locatorTopCandidates(detectLines(grad, w, h), grad, w, h, rgba);
      expect(top.length, 2, reason: 'tight selection must return two pieces');
      expect(
        top.any((r) => nearPiece(r, 143.4, 280.0, 75.5, 108.7, sideTol: 0.10)),
        isTrue,
        reason: '缺蓝色紧四边形，实际 ${top.map((e) => e.toString()).toList()}',
      );
      expect(
        top.any((r) => nearPiece(r, 88.4, 229.9, 74.0, 105.6, sideTol: 0.10)),
        isTrue,
        reason: '缺黄色紧四边形，实际 ${top.map((e) => e.toString()).toList()}',
      );
      expect(
        top.where(
          (r) =>
              r.area > 15000 &&
              containsPoint(r, 143.4, 280.0) &&
              containsPoint(r, 88.4, 229.9),
        ),
        isEmpty,
        reason: 'no union box over both pieces',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('CAP3699 top candidates contain two tight quads and no union', () async {
      final (w, h, grad) = await loadGradients(
        r'D:\junqi_referee\junqi_refereeimages\CAP3699463380476713360.jpg',
      );
      final (_, _, rgba) = await loadRgba(
        r'D:\junqi_referee\junqi_refereeimages\CAP3699463380476713360.jpg',
      );
      final top =
          locatorTopCandidates(detectLines(grad, w, h), grad, w, h, rgba);
      expect(top.length, 2, reason: 'tight selection must return two pieces');
      expect(
        top.any((r) => nearPiece(r, 99.2, 267.6, 81.8, 115.4, sideTol: 0.10)),
        isTrue,
        reason: '缺蓝色紧四边形，实际 ${top.map((e) => e.toString()).toList()}',
      );
      expect(
        top.any((r) => nearPiece(r, 40.7, 210.3, 82.0, 114.5, sideTol: 0.10)),
        isTrue,
        reason: '缺黄色紧四边形，实际 ${top.map((e) => e.toString()).toList()}',
      );
      expect(
        top.where(
          (r) =>
              r.area > 15000 &&
              containsPoint(r, 99.2, 267.6) &&
              containsPoint(r, 40.7, 210.3),
        ),
        isEmpty,
        reason: '不应把同时包住两颗棋子的并集留在顶部候选',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}
