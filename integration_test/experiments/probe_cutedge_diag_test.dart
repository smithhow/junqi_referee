// 探针：出画子（cut-edge）残留失败的证据采集（只诊断，不改行为）。
//
// 对 3 张已知失败照片，走**真实定位器管线**（locate -> processPhoto，
// debugUsePieceLocator=true，与 replay_locator_proc_test.dart 同口径），逐张打印：
//   - locate() 每颗 LocatedPiece 的 rank/rawText、四角（钳制前 / 钳制后）、
//     哪些角被钳、钳了多少、是否触及画面边界；
//   - 走 cutedge 覆盖路径时，ColorDetector.debugSink 吐出的认准输入/输出
//     （bg-class / text-class / 内环带中位 RGB / 中心区中位 RGB）；
//   - 管线最终返回的每颗棋子 color（rank/bg/text）；
//   - 真值；
//   - 3699：复刻定位器漏斗（lines/picked/allRects/scored/suppressed/top/
//     confirmed/bestPair/兜底/返回数）。
//
// 输出行格式：CDG|<photo>|<payload>
// ignore_for_file: avoid_print
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/line_detector.dart';
import 'package:junqi_referee/services/ocr_processor.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';
import 'package:junqi_referee/utils/rank_voting.dart';
import 'dart:ui' as ui;

void _p(Object o) => print(o);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const truth = <String, String>{
    'CAP1252322357370569611.jpg': 'blue/white + yellow/green',
    'CAP794010058739014263.jpg': 'blue/white + yellow/green',
    'CAP3699463380476713360.jpg': 'blue/white + yellow/green',
  };

  testWidgets('出画子诊断转储', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    final ocr = OcrService();
    final color = ColorDetector()..saveDebugImages = false;

    OcrProcessor.debugUsePieceLocator = true;

    for (final entry in truth.entries) {
      final name = entry.key;
      final path = '${inDir.path}/$name';
      _p('CDG|$name|PHOTO');
      _p('CDG|$name|TRUTH|${entry.value}');
      if (!File(path).existsSync()) {
        _p('CDG|$name|MISSING');
        continue;
      }

      final codec = await ui.instantiateImageCodec(await File(path).readAsBytes());
      final frame = await codec.getNextFrame();
      final origW = frame.image.width, origH = frame.image.height;
      _p('CDG|$name|image=${origW}x$origH');

      // === 真实定位器 ===
      final locLogs = <String>[];
      final loc = PieceLocator(ocr: ocr, log: (s) => locLogs.add(s));
      final located = await loc.locate(path);
      for (final l in locLogs) {
        _p('CDG|$name|LOCLOG|$l');
      }
      _p('CDG|$name|located=${located.length}');

      for (var i = 0; i < located.length; i++) {
        final p = located[i];
        // locate() 返回的是钳制后的 rect（minX/maxX/... 已设）；同几何重建一个
        // 无钳制范围的副本，其 corners() 即"钳制前"四角。
        final pre = RectCandidate(
          cx: p.rect.cx,
          cy: p.rect.cy,
          sideA: p.rect.sideA,
          sideB: p.rect.sideB,
          angleDeg: p.rect.angleDeg,
          score: p.rect.score,
          edgeSupport: p.rect.edgeSupport,
        );
        final preC = pre.corners();
        final postC = p.rect.corners();
        _p('CDG|$name|piece$i|${p.rank.label}|rawText=${p.rawText}');
        _p('CDG|$name|piece$i|PRE|${_fmtCorners(preC)}');
        _p('CDG|$name|piece$i|POST|${_fmtCorners(postC)}');
        _p('CDG|$name|piece$i|CLAMP|${_clampInfo(preC, postC)}');
        _p('CDG|$name|piece$i|TOUCHES_BORDER|${_touchesBorder(postC, origW, origH)}');
      }

      // === 真实管线：定位块喂 processPhoto（与 replay_locator_proc_test 同口径）===
      final blocks = located.map((p) {
        final cs = p.rect.corners();
        return RecognizedText(
          text: p.rawText,
          boundingBox: _bboxOf(p.rect),
          cornerPoints: cs.map((c) => ui.Offset(c.$1, c.$2)).toList(),
          confidence: 1.0,
        );
      }).toList();

      final sinkLines = <String>[];
      ColorDetector.debugSink = (s) => sinkLines.add(s);
      final proc = OcrProcessor(colorDetector: color, ocrService: ocr, log: (_) {});
      final res = await proc.processPhoto(
        imagePath: path,
        photoIdx: 0,
        ocrResults: blocks,
        imageWidth: origW,
        imageHeight: origH,
      );
      ColorDetector.debugSink = null;

      for (final s in sinkLines) {
        _p('CDG|$name|SINK|$s');
      }
      _p('CDG|$name|FINAL_n=${res.pieces.length}');
      for (final piece in res.pieces) {
        _p('CDG|$name|FINAL|${piece.rank.label}'
            '|bg=${piece.colorAnalysis.bgColor.name}'
            '|text=${piece.colorAnalysis.textColor.name}');
      }

      // === 对照实验：同一管线，改喂"钳制前"四角（隔离 clamp 的影响）===
      final preBlocks = located.map((p) {
        final pre = RectCandidate(
          cx: p.rect.cx, cy: p.rect.cy, sideA: p.rect.sideA, sideB: p.rect.sideB,
          angleDeg: p.rect.angleDeg, score: p.rect.score, edgeSupport: p.rect.edgeSupport,
        );
        final cs = pre.corners();
        return RecognizedText(
          text: p.rawText,
          boundingBox: _bboxOf(pre),
          cornerPoints: cs.map((c) => ui.Offset(c.$1, c.$2)).toList(),
          confidence: 1.0,
        );
      }).toList();
      final resPre = await proc.processPhoto(
        imagePath: path,
        photoIdx: 0,
        ocrResults: preBlocks,
        imageWidth: origW,
        imageHeight: origH,
      );
      _p('CDG|$name|PRECLAMP_n=${resPre.pieces.length}');
      for (final piece in resPre.pieces) {
        _p('CDG|$name|PRECLAMP|${piece.rank.label}'
            '|bg=${piece.colorAnalysis.bgColor.name}'
            '|text=${piece.colorAnalysis.textColor.name}');
      }

      // 对照实验的 SINK（钳制前四角喂入）——与上面 SINK 比较即可看出 clamps
      // 如何改变下游 analyzeColor 的采样区/seam。
      final sinkPre = <String>[];
      ColorDetector.debugSink = (s) => sinkPre.add(s);
      await proc.processPhoto(
        imagePath: path,
        photoIdx: 0,
        ocrResults: preBlocks,
        imageWidth: origW,
        imageHeight: origH,
      );
      ColorDetector.debugSink = null;
      for (final s in sinkPre) {
        _p('CDG|$name|SINKPRE|$s');
      }

      // === 定位器漏斗（全部 3 张，回答"为何未定位" / 选了哪些候选）===
      await _funnel(name, path, ocr);
    }
    ColorDetector.debugSink = null;
  }, timeout: const Timeout(Duration(minutes: 90)));
}

String _fmtCorners(List<(double, double)> cs) => cs
    .map((c) => '${c.$1.toStringAsFixed(1)},${c.$2.toStringAsFixed(1)}')
    .join(';');

String _clampInfo(
    List<(double, double)> pre, List<(double, double)> post) {
  final sb = StringBuffer();
  for (var i = 0; i < 4; i++) {
    final dx = (pre[i].$1 - post[i].$1).abs();
    final dy = (pre[i].$2 - post[i].$2).abs();
    if (dx > 0.01 || dy > 0.01) {
      sb.write('[c$i: ${pre[i].$1.toStringAsFixed(0)},${pre[i].$2.toStringAsFixed(0)}'
          '->${post[i].$1.toStringAsFixed(0)},${post[i].$2.toStringAsFixed(0)}'
          ' d=${dx.toStringAsFixed(0)},${dy.toStringAsFixed(0)}]');
    }
  }
  return sb.isEmpty ? 'none' : sb.toString();
}

/// 复刻 ColorDetector._quadTouchesImageBorder（判定出画棋子）。
bool _touchesBorder(List<(double, double)> cs, int w, int h) {
  for (final c in cs) {
    if (c.$1 <= 1.0 || c.$2 <= 1.0 || c.$1 >= w - 1.0 || c.$2 >= h - 1.0) {
      return true;
    }
  }
  return false;
}

ui.Rect _bboxOf(RectCandidate r) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final c in cs) {
    if (c.$1 < x0) x0 = c.$1;
    if (c.$1 > x1) x1 = c.$1;
    if (c.$2 < y0) y0 = c.$2;
    if (c.$2 > y1) y1 = c.$2;
  }
  return ui.Rect.fromLTRB(x0, y0, x1, y1);
}

// 复刻 PieceLocator._bboxScaled / _rectScaled（私有，探针本地重写）。
ui.Rect _bboxScaledPub(RectCandidate r, double k) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final c in cs) {
    if (c.$1 < x0) x0 = c.$1;
    if (c.$1 > x1) x1 = c.$1;
    if (c.$2 < y0) y0 = c.$2;
    if (c.$2 > y1) y1 = c.$2;
  }
  return ui.Rect.fromLTRB(x0 * k, y0 * k, x1 * k, y1 * k);
}

RectCandidate _rectScaledPub(RectCandidate r, double k) => RectCandidate(
      cx: r.cx * k,
      cy: r.cy * k,
      sideA: r.sideA * k,
      sideB: r.sideB * k,
      angleDeg: r.angleDeg,
      score: r.score,
      edgeSupport: r.edgeSupport,
    );

double _iou(ui.Rect a, ui.Rect b) {
  final l = math.max(a.left, b.left);
  final t = math.max(a.top, b.top);
  final r = math.min(a.right, b.right);
  final bo = math.min(a.bottom, b.bottom);
  if (r <= l || bo <= t) return 0;
  final inter = (r - l) * (bo - t);
  return inter /
      (a.width * a.height + b.width * b.height - inter);
}

/// 复刻 PieceLocator._topNonOverlapping（兜底，私有）。
List<LocatedPiece> _topNonOverlappingPub(List<LocatedPiece> items,
    {int max = 2, double iouThreshold = 0.5}) {
  final sorted = [...items]
    ..sort((a, b) => b.rect.score.compareTo(a.rect.score));
  final kept = <LocatedPiece>[];
  for (final e in sorted) {
    if (kept.any((k) => _iou(_bboxOf(k.rect), _bboxOf(e.rect)) > iouThreshold)) {
      continue;
    }
    kept.add(e);
    if (kept.length >= max) break;
  }
  return kept;
}

/// 复刻 PieceLocator.locate 的完整漏斗（含 OCR 确认），用于回答"为何未定位"。
Future<void> _funnel(String name, String path, OcrService ocr) async {
  final bytes = await File(path).readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final origW = f0.image.width, origH = f0.image.height;
  final origLong = math.max(origW, origH);
  const target = kWorkingLongSide;
  late final int w, h;
  late final ui.FrameInfo frame;
  if (origLong != target) {
    final k = target / origLong;
    w = (origW * k).round();
    h = (origH * k).round();
    frame = await (await ui.instantiateImageCodec(bytes,
            targetWidth: w, targetHeight: h))
        .getNextFrame();
  } else {
    w = origW;
    h = origH;
    frame = f0;
  }
  final back = origW / w;
  final bd = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final rgba = bd!.buffer.asUint8List();

  final grad = sobelGradientsColor(rgba, w, h);
  final lines = detectLines(grad, w, h);
  final picked = selectLinesForRects(lines);
  final minSide = w * 0.04;
  final maxSide = w * 0.60;
  final allRects =
      candidateRects(picked, minSidePx: minSide, maxSidePx: maxSide);
  final scored = allRects
      .map((r) => scoreRect(r, grad, w, h))
      .where((r) => r.score >= 0.35)
      .toList();
  final suppressed = suppressOverlaps(scored);
  suppressed.sort((a, b) => b.score.compareTo(a.score));
  final top = suppressed.take(12).toList();

  for (var i = 0; i < top.length; i++) {
    final b = _bboxScaledPub(top[i], back);
    _p('CDG|$name|TOP$i|score=${top[i].score.toStringAsFixed(2)}'
        '|bbox=${b.left.round()},${b.top.round()},${b.right.round()},${b.bottom.round()}');
  }

  final confirmed = <LocatedPiece>[];
  for (final r in top) {
    final box = _bboxScaledPub(r, back);
    if (box.width < 8 || box.height < 8) continue;
    final pad = 0.12 * math.max(r.sideA, r.sideB) * back;
    final scan = ui.Rect.fromLTRB(
      (box.left - pad).clamp(0, origW.toDouble()),
      (box.top - pad).clamp(0, origH.toDouble()),
      (box.right + pad).clamp(0, origW.toDouble()),
      (box.bottom + pad).clamp(0, origH.toDouble()),
    );
    final rawTexts = <String>[];
    for (final sh in [0.0, 0.15, 0.25]) {
      List<RecognizedText> out;
      try {
        out = await ocr.processImageRegion(path, scan, shrinkRatio: sh);
      } catch (_) {
        continue;
      }
      for (final o in out) {
        if (PieceLocator.hasValidRank(o.text)) rawTexts.add(o.text);
      }
    }
    final rk = voteRankFromTexts(rawTexts);
    if (rk == Rank.unknown) continue;
    confirmed.add(LocatedPiece(
      rect: _rectScaledPub(r, back).clampedTo(
          origW.toDouble(), origH.toDouble()),
      rawText: bestRawFromTexts(rawTexts, rk),
      rank: rk,
    ));
  }

  final cand = confirmed.map((e) => e.rect).toList();
  final pair = bestPair(cand);
  final fallback = pair == null ? _topNonOverlappingPub(confirmed) : <LocatedPiece>[];
  final pairStr = pair == null
      ? 'null'
      : '@${pair.$1.cx.round()},${pair.$1.cy.round()}'
          '+@${pair.$2.cx.round()},${pair.$2.cy.round()}';
  _p('CDG|$name|FUNNEL|lines=${lines.length}|picked=${picked.length}'
      '|allRects=${allRects.length}|scored=${scored.length}'
      '|suppressed=${suppressed.length}|top=${top.length}'
      '|confirmed=${confirmed.length}|bestPair=$pairStr'
      '|fallback=${pair == null ? fallback.length : "-"}'
      '|returned=${pair != null ? 2 : fallback.length}');
  for (var i = 0; i < confirmed.length; i++) {
    final e = confirmed[i];
    _p('CDG|$name|CONF$i|${e.rank.label}|rawText=${e.rawText}|rect=${e.rect}');
  }
}
