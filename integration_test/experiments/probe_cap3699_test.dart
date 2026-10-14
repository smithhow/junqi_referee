import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/services/line_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';
import 'package:junqi_referee/utils/rank_voting.dart';

/// 诊断探针（有界版）：CAP3699 的**第二颗**棋子为何没通过 OCR 军衔门。
///
/// 复刻 `PieceLocator.locate` 的漏斗（同一批参数）并逐候选打印：
///   - 漏斗计数：lines / picked / candidateRects / afterScore / afterSuppress / topTaken
///   - 每个 top 候选的 (cx,cy,sideA,sideB,angle,score)
///   - OCR 确认：每个候选的 scan 裁剪框 + 3 个试次 (shrink 0/0.15/0.25)
///     每次识别出的全部 text、是否过 `PieceLocator.hasValidRank`
///
/// **有界保证**：top 硬上限 [kMaxTop]=12；OCR 调用硬上限 12×3=36；
/// 每次 OCR 单调用 60s 超时；每步打印 stage 心跳，卡住即可定位。
///
/// 目的：判定问题属于 (a) 只有 1 个候选到达 OCR（几何）/ (b) 2 个到达但第 2 个
/// 的裁剪没读出有效军衔（识别）/ (c) 2 个都确认但 bestPair/suppress 丢了一个。
const int kMaxTop = 12;
const int kMaxOcrCalls = kMaxTop * 3;
const List<double> kTrials = [0.0, 0.15, 0.25];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('探针：CAP3699 第二颗棋子 OCR 门', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    const fname = 'CAP3699463380476713360.jpg';
    final candidates = <String>[
      '${dir.path}/replay_in/$fname',
      '/data/local/tmp/replay_in/$fname',
    ];
    String? path;
    for (final c in candidates) {
      if (File(c).existsSync()) {
        path = c;
        break;
      }
    }
    // ignore: avoid_print
    print('PROBE|path|candidates=${candidates.join(",")}');
    if (path == null) {
      // ignore: avoid_print
      print('PROBE|result|NOFILE');
      return;
    }
    // ignore: avoid_print
    print('PROBE|path|using=$path');

    final ocr = OcrService();

    // ---- 复刻 locate 的解码 + 工作分辨率 ----
    final bytes = await File(path).readAsBytes();
    final codec = await instantiateImageCodec(bytes);
    final frame0 = await codec.getNextFrame();
    final origW = frame0.image.width;
    final origH = frame0.image.height;
    final origLong = origW > origH ? origW : origH;
    const workingLongSide = kWorkingLongSide;
    final k = workingLongSide / origLong;
    final w = (origW * k).round();
    final h = (origH * k).round();
    final frame = await (await instantiateImageCodec(bytes,
            targetWidth: w, targetHeight: h))
        .getNextFrame();
    final back = origW / w;
    final bd = await frame.image.toByteData(format: ImageByteFormat.rawRgba);
    final rgba = bd!.buffer.asUint8List();
    // ignore: avoid_print
    print('PROBE|stage|decoded orig=${origW}x$origH work=${w}x$h');

    // ---- 漏斗（与 locate 同参数）----
    final grad = sobelGradientsColor(rgba, w, h);
    // ignore: avoid_print
    print('PROBE|stage|sobel done');
    final lines = detectLines(grad, w, h);
    // ignore: avoid_print
    print('PROBE|stage|detectLines done lines=${lines.length}');
    final picked = selectLinesForRects(lines);
    final minSide = w * 0.04;
    final maxSide = w * 0.60;
    final allRects = candidateRects(picked, minSidePx: minSide, maxSidePx: maxSide);
    // ignore: avoid_print
    print('PROBE|stage|candidateRects done allRects=${allRects.length}');
    final scored = allRects.map((r) => scoreRect(r, grad, w, h)).toList();
    // ignore: avoid_print
    print('PROBE|stage|scoring done scored=${scored.length}');
    final afterScore = scored.where((r) => r.score >= 0.35).toList();
    final kept = suppressOverlaps(afterScore);
    kept.sort((a, b) => b.score.compareTo(a.score));
    // 硬上限：locate 取 12，这里同样限 12（防呆，绝不放大）
    final top = kept.take(kMaxTop).toList();

    // ignore: avoid_print
    print('PROBE|funnel|orig=${origW}x$origH work=${w}x$h back=${back.toStringAsFixed(3)} '
        'lines=${lines.length} picked=${picked.length} candidateRects=${allRects.length} '
        'afterScore=${afterScore.length} afterSuppress=${kept.length} topTaken=${top.length}');
    for (var i = 0; i < top.length; i++) {
      final r = top[i];
      // ignore: avoid_print
      print('PROBE|top[$i]|cx=${r.cx.toStringAsFixed(1)} cy=${r.cy.toStringAsFixed(1)} '
          'sideA=${r.sideA.toStringAsFixed(1)} sideB=${r.sideB.toStringAsFixed(1)} '
          'angle=${r.angleDeg.toStringAsFixed(1)} score=${r.score.toStringAsFixed(3)} '
          'support=${r.edgeSupport.toStringAsFixed(3)}');
    }

    // ---- OCR 确认（与 locate 同一循环）----
    final confirmed = <LocatedPiece>[];
    var reachedOcr = 0;
    var ocrCalls = 0;
    for (var i = 0; i < top.length && i < kMaxTop; i++) {
      final r = top[i];
      final box = _bboxScaled(r, back);
      if (box.width < 8 || box.height < 8) {
        // ignore: avoid_print
        print('PROBE|ocr[$i]|SKIP smallBox '
            '${box.width.toStringAsFixed(1)}x${box.height.toStringAsFixed(1)}');
        continue;
      }
      reachedOcr++;
      final pad = 0.12 * math.max(r.sideA, r.sideB) * back;
      final scan = Rect.fromLTRB(
        (box.left - pad).clamp(0, origW.toDouble()),
        (box.top - pad).clamp(0, origH.toDouble()),
        (box.right + pad).clamp(0, origW.toDouble()),
        (box.bottom + pad).clamp(0, origH.toDouble()),
      );
      // ignore: avoid_print
      print('PROBE|ocr[$i]|scan=L${scan.left.round()},T${scan.top.round()},'
          'R${scan.right.round()},B${scan.bottom.round()}');
      final rawTexts = <String>[];
      for (final sh in kTrials) {
        if (ocrCalls >= kMaxOcrCalls) {
          // ignore: avoid_print
          print('PROBE|ocr[$i]|shrink=$sh|ABORT callBudget=$kMaxOcrCalls');
          break;
        }
        ocrCalls++;
        List<RecognizedText> out;
        try {
          // 单次调用硬超时：ML Kit 一旦卡死也不会拖垮整轮
          out = await ocr
              .processImageRegion(path, scan, shrinkRatio: sh)
              .timeout(const Duration(seconds: 60));
        } catch (e) {
          // ignore: avoid_print
          print('PROBE|ocr[$i]|shrink=$sh|ERROR $e');
          continue;
        }
        final parts = <String>[];
        for (final o in out) {
          final v = PieceLocator.hasValidRank(o.text) ? 'V' : '-';
          parts.add('"${o.text}"($v,conf=${o.confidence.toStringAsFixed(2)})');
        }
        // ignore: avoid_print
        print('PROBE|ocr[$i]|shrink=$sh|n=${out.length}|texts=[${parts.join(", ")}]');
        for (final o in out) {
          if (PieceLocator.hasValidRank(o.text)) rawTexts.add(o.text);
        }
      }
      final rk = voteRankFromTexts(rawTexts);
      // ignore: avoid_print
      print('PROBE|ocr[$i]|scan=L${scan.left.round()},T${scan.top.round()},'
          'R${scan.right.round()},B${scan.bottom.round()}|validRaw=$rawTexts|'
          'vote=${rk.name}');
      if (rk == Rank.unknown) continue;
      confirmed.add(LocatedPiece(
        rect: _rectScaled(r, back)
            .clampedTo(origW.toDouble(), origH.toDouble()),
        rawText: bestRawFromTexts(rawTexts, rk),
        rank: rk,
      ));
    }
    // ignore: avoid_print
    print('PROBE|reachedOcr|count=$reachedOcr ocrCalls=$ocrCalls');
    // ignore: avoid_print
    print('PROBE|confirmed|count=${confirmed.length} '
        'ranks=${confirmed.map((e) => e.rank.name).join(",")}');

    // ---- bestPair / 兜底 ----
    final cand = confirmed.map((e) => e.rect).toList();
    final pair = bestPair(cand);
    if (pair == null) {
      final fb = _topNonOverlappingLocal(confirmed);
      // ignore: avoid_print
      print('PROBE|pair|NULL fallback=${fb.length} '
          'ranks=${fb.map((e) => e.rank.name).join(",")}');
    } else {
      final matched = confirmed
          .where((e) => identical(e.rect, pair.$1) || identical(e.rect, pair.$2))
          .toList();
      // ignore: avoid_print
      print('PROBE|pair|found n=${matched.length} '
          'ranks=${matched.map((e) => e.rank.name).join(",")}');
    }
    // ignore: avoid_print
    print('PROBE|result|DONE');
  }, timeout: const Timeout(Duration(minutes: 20)));
}

// ---- 与 piece_locator 内部实现等价的本地副本（私有函数不可见）----

Rect _bboxScaled(RectCandidate r, double k) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final c in cs) {
    if (c.$1 < x0) x0 = c.$1;
    if (c.$1 > x1) x1 = c.$1;
    if (c.$2 < y0) y0 = c.$2;
    if (c.$2 > y1) y1 = c.$2;
  }
  return Rect.fromLTRB(x0 * k, y0 * k, x1 * k, y1 * k);
}

RectCandidate _rectScaled(RectCandidate r, double k) => RectCandidate(
      cx: r.cx * k,
      cy: r.cy * k,
      sideA: r.sideA * k,
      sideB: r.sideB * k,
      angleDeg: r.angleDeg,
      score: r.score,
      edgeSupport: r.edgeSupport,
    );

List<double> _bbox(RectCandidate r) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final c in cs) {
    if (c.$1 < x0) x0 = c.$1;
    if (c.$1 > x1) x1 = c.$1;
    if (c.$2 < y0) y0 = c.$2;
    if (c.$2 > y1) y1 = c.$2;
  }
  return [x0, y0, x1, y1];
}

double _rectIou(RectCandidate a, RectCandidate b) {
  final A = _bbox(a), B = _bbox(b);
  final l = math.max(A[0], B[0]);
  final t = math.max(A[1], B[1]);
  final r = math.min(A[2], B[2]);
  final bo = math.min(A[3], B[3]);
  if (r <= l || bo <= t) return 0;
  final inter = (r - l) * (bo - t);
  final ua = (A[2] - A[0]) * (A[3] - A[1]);
  final ub = (B[2] - B[0]) * (B[3] - B[1]);
  return inter / (ua + ub - inter);
}

List<LocatedPiece> _topNonOverlappingLocal(
  List<LocatedPiece> items, {
  int max = 2,
  double iouThreshold = 0.5,
}) {
  final sorted = [...items]
    ..sort((a, b) => b.rect.score.compareTo(a.rect.score));
  final keptLocal = <LocatedPiece>[];
  for (final e in sorted) {
    if (keptLocal.any((k) => _rectIou(k.rect, e.rect) > iouThreshold)) continue;
    keptLocal.add(e);
    if (keptLocal.length >= max) break;
  }
  return keptLocal;
}
