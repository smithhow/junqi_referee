import 'dart:io';
import 'dart:ui';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';
import '../models/debug_overlay.dart';
import '../models/piece_color.dart';
import '../models/rank.dart';
import '../models/recognized_piece.dart';
import '../services/color_detector.dart';
import '../services/ocr_service.dart';
import '../services/piece_detector.dart';
import '../services/seam_detector.dart';
import '../utils/char_knowledge.dart';
import '../utils/rank_mapping.dart';
import '../utils/text_region_utils.dart';

/// 单张照片的 OCR + 颜色分析结果
class PhotoProcessingResult {
  final List<RecognizedPiece> pieces;
  final List<DebugOverlay> overlays;
  final List<String> debugPhotoPaths;

  PhotoProcessingResult({
    required this.pieces,
    required this.overlays,
    required this.debugPhotoPaths,
  });
}

/// OCR 管线处理器：对单张照片的 OCR 结果进行合并、文字清理、跨棋子检测、颜色分析。
///
/// 职责：
/// 1. 空间邻近合并（"司""令" → "司令"）
/// 2. 文字清理（过滤非军棋字）
/// 3. 跨棋子检测和分割
/// 4. 计算紧边框并做颜色分析
///
/// 不涉及 UI 状态管理，纯数据处理。
class OcrProcessor {
  /// 用结构化定位器（直线→矩形）替换"整图 OCR → 分割"的取块步骤。
  ///
  /// 默认 false = 生产行为完全不变。**仅用于定位器 A/B 台架**
  /// （integration_test/experiments/replay_locator_test.dart）。
  /// 取值依据见 docs/superpowers/specs/2026-10-06-piece-recognition-diagnosis-and-direction.md §6.5。
  /// **不得在没有新实测的情况下改动。**
  static bool debugUsePieceLocator = false;

  /// 是否允许用"最近的物理颜色块"的底色覆盖 [ColorDetector] 自己的判定。
  ///
  /// 【D2b】这个覆盖原本是**无条件**的，但它的设计意图（见调用处注释）是
  /// "同军衔相邻/斜排时 OCR 框常跨子采样（夜间案例：**黄底被旁边白底污染成
  /// white**）" —— 也就是只用来修"底色被判成白"这一种污染。
  ///
  /// 2026-10-02 实测（`Screenshot_2026-06-28-18-45-05-40`）：`analyzeColor`
  /// 正确给出 `bg=yellow`，却被最近物理区的 `dominantColor` 覆盖成 `blue`，
  /// 一颗黄底营长就这么变成了蓝底。因为跨子采样同样会把"黄底"污染成"绿底"
  /// 或"蓝底"，无条件覆盖会把正确结果一起毁掉。
  ///
  /// 因此限定：**只有主判定是 white / unknown（也就是被污染了）时才覆盖。**
  static bool shouldOverrideBgWithRegion({
    required PieceColor primaryBg,
    required PieceColor candidateBg,
  }) {
    if (candidateBg == PieceColor.unknown) return false;
    if (candidateBg == primaryBg) return false;
    // 主判定已经是一个明确的彩色/黑/白？只有 white 算"被污染"
    return primaryBg == PieceColor.white || primaryBg == PieceColor.unknown;
  }

  OcrProcessor({
    required ColorDetector colorDetector,
    required OcrService ocrService,
    required void Function(String) log,
  })  : _colorDetector = colorDetector,
        _ocrService = ocrService,
        _log = log;

  final ColorDetector _colorDetector;
  final OcrService _ocrService;
  final void Function(String) _log;

  /// 当前照片的颜色块→军衔分析结果映射（在 processPhoto 开头构建）。
  /// 仅当识别到多颗棋子时填充；单棋子时保持 null。
  Map<Rank, PieceColorAnalysis>? _blockColorAnalysisByRank;

  /// 当前照片的物理棋子区域（PieceDetector 连通块结果）。
  /// 用于同军衔相邻/斜排场景：按"块中心落在哪个物理区域"就近修正底色，
  /// 不依赖军衔键（同军衔对无法用 rank-keyed map 区分）。
  List<PieceRegion> _pieceRegionsForPhoto = [];

  /// 写颜色块调试日志到文件（logcat 抓不到 print）
  Future<void> _writeColorBlockLog(String msg) async {
    try {
      final logDir = await getApplicationDocumentsDirectory();
      final logFile = File('${logDir.path}/colorblock_log.txt');
      await logFile.writeAsString(
        '${DateTime.now().toIso8601String()} $msg\n',
        mode: FileMode.append,
      );
    } catch (_) {}
  }

  /// 用 PieceDetector 的颜色连通块修正底色。
  ///
  /// 短边相接时 ML Kit 的 OCR box 可能覆盖两颗棋子，导致 analyzeColor
  /// 在采样时跨到相邻棋子、底色识别反转（如营长被识别成绿字黄底）。
  /// 颜色连通块的位置是物理真实的（绿底=营长、黄底=司令），
  /// 用文字中心匹配最近的底色块，用 dominantColor 覆盖 bgColor。
  /// 只有检测到相邻棋子（adjacentPieceCenter 已传）时才修正，
  /// 单颗棋子独立识别时不做（避免误伤正常长边场景）。
  Future<PieceColorAnalysis> _matchPieceColor(
    String imagePath, int imageWidth, int imageHeight, {
    required int photoIdx,
    required Rank rank,
    required Offset myCenter,
    required PieceColorAnalysis analysis,
    bool hasAdjacent = false,
  }) async {
    // 用"颜色块→军衔"分析结果直接覆盖。
    // 该结果是对颜色块区域单独 analyzeColor + 块内 OCR 得到，
    // 块内只有一颗棋子，底色/文字色分离可靠，不受 OCR box 跨子污染。
    // 映射只在检测到 ≥2 个颜色块时构建，本身就是多棋子信号，
    // 因此不依赖 hasAdjacent（OCR box 的 gap 判断不可靠）。
    final map = _blockColorAnalysisByRank;
    if (map != null) {
      final blockColor = map[rank];
      if (blockColor != null) {
        _log('_matchPieceColor[$photoIdx]: ${rank.label} -> '
            'color block result text=${blockColor.textColor} '
            'bg=${blockColor.bgColor} (from rank map)');
        await _writeColorBlockLog('MATCH: ${rank.label} -> '
            'text=${blockColor.textColor} bg=${blockColor.bgColor} (from map)');
        return blockColor;
      } else {
        await _writeColorBlockLog('MATCH-MISS: ${rank.label} not in map '
            '(map has ${map.keys.map((k) => k.label).join(",")})');
      }
    } else {
      await _writeColorBlockLog('MATCH-NOMAP: ${rank.label} (no color block map)');
    }
    return analysis;
  }

  /// 提取一个 OCR 块的字符中心列表（elementCorners 各元素四角均值）。
  List<Offset> _charCentersOf(dynamic block) {
    final list = block?.elementCorners as List<List<Offset>>?;
    if (list == null || list.isEmpty) return const [];
    final centers = <Offset>[];
    for (final quad in list) {
      if (quad.isEmpty) continue;
      double x = 0, y = 0;
      for (final c in quad) {
        x += c.dx;
        y += c.dy;
      }
      centers.add(Offset(x / quad.length, y / quad.length));
    }
    return centers;
  }

  /// 选取"跨缝同头"字符锚点：两块各自的字符中心中，跨块距离最近的一对。
  /// 两子长边相接时，这一对字跨缝位置对称，连线中点即接缝锚点——
  /// 即使一侧只认出一个字（缺字），几何关系依然成立。
  /// 任一块无 elementCorners 时退回 (null, null)，由 detect 回退框中心。
  (Offset?, Offset?) _sameHeadAnchors(dynamic blockA, dynamic blockB) {
    final ca = _charCentersOf(blockA);
    final cb = _charCentersOf(blockB);
    if (ca.isEmpty || cb.isEmpty) return (null, null);
    Offset? best1;
    Offset? best2;
    double bestD = double.infinity;
    for (final c1 in ca) {
      for (final c2 in cb) {
        final d = (c1 - c2).distance;
        if (d < bestD) {
          bestD = d;
          best1 = c1;
          best2 = c2;
        }
      }
    }
    // 同块内两字间距通常 > 跨缝同头对距离，最近对即同头对；
    // 但若两块框几乎完全重叠（ML Kit 重复块），最近对可能来自同侧，
    // 此时退回框中心更安全。
    final boxA = blockA?.boundingBox as Rect?;
    final boxB = blockB?.boundingBox as Rect?;
    if (boxA != null && boxB != null) {
      final minSide = boxA.longestSide < boxB.longestSide
          ? boxA.longestSide
          : boxB.longestSide;
      final overlapRatio = boxA.intersect(boxB).longestSide / minSide;
      if (overlapRatio > 0.9) return (null, null);
    }
    return (best1, best2);
  }

  /// 几何兜底接缝：两中心连线的垂直平分线，按主导轴生成轴对齐 SeamLine。
  /// 仅用于轴对齐堆叠（明显左右/上下）场景，保证裁剪链路始终生效。
  SeamLine? _geometricSeam(Offset c1, Offset c2) {
    final dx = (c2.dx - c1.dx).abs();
    final dy = (c2.dy - c1.dy).abs();
    if (dx < 1 && dy < 1) return null;
    final mid = Offset((c1.dx + c2.dx) / 2, (c1.dy + c2.dy) / 2);
    if (dy >= dx) {
      // 上下排列：水平缝
      return SeamLine(
        start: Offset(mid.dx - 3000, mid.dy),
        end: Offset(mid.dx + 3000, mid.dy),
        isHorizontal: true,
      );
    }
    // 左右排列：垂直缝
    return SeamLine(
      start: Offset(mid.dx, mid.dy - 3000),
      end: Offset(mid.dx, mid.dy + 3000),
      isHorizontal: false,
    );
  }

  /// 空间邻近合并：将 ML Kit 拆分的两字棋子合并回一个 TextLine
  List<dynamic> mergeSpatial(List<dynamic> ocrResults) {
    final mergedResults = <dynamic>[];
    final used = List<bool>.filled(ocrResults.length, false);

    for (int i = 0; i < ocrResults.length; i++) {
      if (used[i]) continue;
      final ri = ocrResults[i];

      double bestDist = double.infinity;
      int bestJ = -1;
      for (int j = i + 1; j < ocrResults.length; j++) {
        if (used[j]) continue;
        final rj = ocrResults[j];
        if (!likelySamePiece(ri.boundingBox, rj.boundingBox)) continue;
        // 只有合并后是有效军衔（如"司"+"令"→"司令"）才合并。
        // 避免把两颗相邻棋子（"司令"+"营长"）误合并成"司令营长"，
        // 导致后续 CrossPiece 分割和接缝检测混乱。
        final mergedText = ri.text + rj.text;
        final mergedTextRev = rj.text + ri.text;
        final isSamePieceText = CharDeduction.isValidTextForAnyRank(mergedText) ||
            CharDeduction.isValidTextForAnyRank(mergedTextRev);
        if (!isSamePieceText) continue;
        final dist = (ri.boundingBox.center.dx - rj.boundingBox.center.dx).abs();
        if (dist < bestDist) {
          bestDist = dist;
          bestJ = j;
        }
      }

      if (bestJ >= 0) {
        final rj = ocrResults[bestJ];
        final combinedText = ri.text + rj.text;
        final combinedBox = ri.boundingBox.expandToInclude(rj.boundingBox);
        final allCorners = <Offset>[];
        if (ri.cornerPoints != null) allCorners.addAll(ri.cornerPoints!);
        if (rj.cornerPoints != null) allCorners.addAll(rj.cornerPoints!);

        final allElementCorners = <List<Offset>>[];
        if (ri.elementCorners != null) allElementCorners.addAll(ri.elementCorners!);
        if (rj.elementCorners != null) allElementCorners.addAll(rj.elementCorners!);

        mergedResults.add(RecognizedText(
          text: combinedText,
          boundingBox: combinedBox,
          cornerPoints: allCorners.isNotEmpty ? allCorners : null,
          confidence: ri.confidence > rj.confidence ? ri.confidence : rj.confidence,
          elementCorners: allElementCorners.isNotEmpty ? allElementCorners : null,
        ));
        used[i] = true;
        used[bestJ] = true;
      } else {
        used[i] = true;
        mergedResults.add(ri);
      }
    }

    _log('SpatialMerge: ${mergedResults.length} results after merge');
    return mergedResults;
  }

  /// 处理单张照片的 OCR 结果，返回识别出的棋子列表和调试信息
  Future<PhotoProcessingResult> processPhoto({
    required String imagePath,
    required int photoIdx,
    required List<dynamic> ocrResults,
    required int imageWidth,
    required int imageHeight,
  }) async {
    final pieces = <RecognizedPiece>[];
    final overlays = <DebugOverlay>[];
    final debugPhotoPaths = <String>[];

    // 定位器模式：外部（定位器）已给出两颗棋子的框，本方法只做"颜色 + 军衔"，
    // 必须跳过整图 PieceDetector 取块与 WideBlock 二次拆分，否则会叠加出
    // 与喂入的两块无关的额外棋子（Task 8b 根因）。
    final locatorMode = debugUsePieceLocator;

    // 调试：输出 OCR 结果概览（用 print 确保进入 logcat）
    // ignore: avoid_print
    print('OCRPROC: photo=$photoIdx blocks=${ocrResults.length} image=${imageWidth}x$imageHeight');
    for (final b in ocrResults) {
      final bbox = b.boundingBox as Rect;
      // ignore: avoid_print
      print('OCRPROC:   block text="${b.text}" box=(${bbox.left.round()},${bbox.top.round()})-(${bbox.right.round()},${bbox.bottom.round()}) '
          'cx=${bbox.center.dx.round()} cy=${bbox.center.dy.round()}');
    }

    // ===== 颜色块 → 军衔 映射 =====
    // 短边相接时，ML Kit 返回的 OCR box 位置/尺寸不可靠（一个块可能覆盖两子），
    // 且部分棋子常被 OCR 读错（"量长"/"費長"等被过滤），导致 OCR 只识别出部分棋子。
    // 颜色块方案只在"明确短边相接"时触发：
    //   - OCR 存在合并文字（CrossPiece，两子文字被 ML Kit 合成一个块）
    //   - 或存在异常大的 OCR box（覆盖两子）
    // 长边相接（ML Kit 返回两个独立正常 box）不触发，走纯 Normal processing，
    // 保护长边的高成功率（文字框内取色 + 色相分离，已验证可靠）。
    bool hasShortEdgeFeature = false;
    for (final b in ocrResults) {
      final cleaned = CharDeduction.filterToKnownChars(b.text as String);
      if (cleaned.isNotEmpty && !CharDeduction.isValidTextForAnyRank(cleaned)) {
        hasShortEdgeFeature = true; // CrossPiece 合并文字
        break;
      }
      final bb = b.boundingBox as Rect;
      // 异常大的 box（覆盖两子）：宽度或高度超过图像尺寸的 35%
      if (bb.width > imageWidth * 0.35 || bb.height > imageHeight * 0.35) {
        hasShortEdgeFeature = true;
        break;
      }
    }
    if (!hasShortEdgeFeature) {
      _blockColorAnalysisByRank = null;
      await _writeColorBlockLog('== photo=$photoIdx no short-edge feature, use Normal only');
    }
    final blockRanks = <Rank>{};
    for (final b in ocrResults) {
      final cleaned = CharDeduction.filterToKnownChars(b.text as String);
      if (cleaned.isNotEmpty && CharDeduction.isValidTextForAnyRank(cleaned)) {
        blockRanks.add(RankMapping.fromText(cleaned));
      }
    }
    Map<Rank, PieceColorAnalysis>? colorAnalysisByRank;
    await _writeColorBlockLog(
        '== photo=$photoIdx OCR ranks=${blockRanks.map((r) => r.label).join(",")}');
    try {
    // 搜索区域：整图中央区域（棋子总在画面中央，整图搜索避免 OCR box 漏棋）。
    // 触发条件：短边特征（跨子文字/异常大框），或两个块紧贴/重叠
    // （斜排、同军衔相邻时 OCR 框常跨子采样，同样需要物理区域修正）。
    bool hasAdjacentBlocks = false;
    for (int i = 0; i < ocrResults.length && !hasAdjacentBlocks; i++) {
      for (int j = i + 1; j < ocrResults.length; j++) {
        final a = ocrResults[i].boundingBox as Rect;
        final b = ocrResults[j].boundingBox as Rect;
        final gap = (a.center - b.center).distance - (a.width + b.width) / 2;
        if (gap < imageWidth * 0.05) {
          hasAdjacentBlocks = true;
          break;
        }
      }
    }
    _pieceRegionsForPhoto = [];
    if (!locatorMode && (hasShortEdgeFeature || hasAdjacentBlocks)) {
        final detector = PieceDetector(log: _log);
        final searchRegion = Rect.fromLTWH(
            imageWidth * 0.1, imageHeight * 0.1,
            imageWidth * 0.8, imageHeight * 0.8);
        final regions = await detector.detectPieceRegions(imagePath, searchRegion);
        await _writeColorBlockLog('PieceDetector: found ${regions.length} regions '
            '(${regions.map((r) => "${r.dominantColor.label}@${r.boundingBox}").join(",")})');
        // 无论区域数量多少都保存，供 Normal 处理按就近区域修正底色
        _pieceRegionsForPhoto = regions;
        // 军衔绑定（每区域 3裁剪×3通道=9 次 OCR，非常昂贵）仅在
        // OCR 识别出 ≥2 个不同军衔时才有意义。同军衔对（排长 vs 排长）
        // 无法用 rank-keyed map 区分，直接跳过绑定，只保留区域就近修正。
        if (regions.length >= 2 && blockRanks.toSet().length >= 2) {
        final map = <Rank, PieceColorAnalysis>{};
        // 第一步：用块内 OCR 绑定军衔
        for (final r in regions) {
          // 对同一颜色块尝试 原bbox / 内缩15% / 内缩25% 三种裁剪，
          // 每种裁剪都做多通道OCR，收集所有候选军衔，投票聚合。
          // 绿块识别营长常不稳定（有时只读出"营"/"长"单字或"司长"误读），
          // 投票聚合能选出多数一致的结果，避免被最长文本误导。
          final shrinkResults = <String>[];
          final rankVotes = <Rank, int>{};
          final rankScore = <Rank, int>{};
          for (final trial in [
            (region: r.boundingBox, label: 'full'),
            (region: r.boundingBox, label: 's15'),
            (region: r.boundingBox, label: 's25'),
          ]) {
            final double shrink = trial.label == 's15' ? 0.15 : (trial.label == 's25' ? 0.25 : 0);
            final ocrInBlock = await _ocrService.processImageRegion(
              imagePath, trial.region,
              shrinkRatio: shrink,
            );
            String t = '';
            for (final o in ocrInBlock) {
              final cleaned = CharDeduction.filterToKnownChars(o.text);
              if (cleaned.isNotEmpty) {
                t += cleaned;
                // 每个候选文本独立投票
                final rk = cleaned.isNotEmpty
                    ? RankMapping.fromText(cleaned)
                    : Rank.unknown;
                if (rk != Rank.unknown) {
                  rankVotes[rk] = (rankVotes[rk] ?? 0) + 1;
                  // 精确匹配（cleaned==rank.label）权重更高
                  if (cleaned == rk.label) {
                    rankScore[rk] = (rankScore[rk] ?? 0) + 3;
                  } else {
                    rankScore[rk] = (rankScore[rk] ?? 0) + 1;
                  }
                }
              }
            }
            shrinkResults.add('${trial.label}="$t"');
          }
          // 投票选出军衔：优先精确匹配权重，其次票数
          Rank? votedRank;
          int bestScore = 0;
          for (final entry in rankScore.entries) {
            if (entry.value > bestScore) { bestScore = entry.value; votedRank = entry.key; }
          }
          if (votedRank == null) {
            for (final entry in rankVotes.entries) {
              if (entry.value > bestScore) { bestScore = entry.value; votedRank = entry.key; }
            }
          }
          await _writeColorBlockLog('block[${r.dominantColor.label}] ${r.boundingBox} '
              'trials=${shrinkResults.join(",")} '
              'votes=${rankVotes.entries.map((e) => "${e.key.label}:${e.value}").join(",")} '
              '-> ${votedRank?.label ?? "未知"}');
          if (votedRank == null || map.containsKey(votedRank)) continue;
          final blockRank = votedRank;
          final blockText = r.dominantColor.label;

          final blockColor = await _colorDetector.analyzeColorBlock(
            imagePath, r.boundingBox, r.dominantColor,
          );
          _log('ColorBlock[${r.dominantColor}]: ${r.boundingBox} '
              'ocr="$blockText" -> ${blockRank.label} '
              'color(text=${blockColor.textColor} bg=${blockColor.bgColor})');
          final finalBg = r.dominantColor != PieceColor.unknown
              ? r.dominantColor
              : blockColor.bgColor;
          map[blockRank] = PieceColorAnalysis(
            textColor: blockColor.textColor,
            bgColor: finalBg,
            bgVotes: blockColor.bgVotes,
            glareRatio: blockColor.glareRatio,
            debugImagePath: blockColor.debugImagePath,
          );
        }
        // 第二步：若有颜色块未绑定军衔（块内 OCR 失败），
        // 用整图 OCR 识别出的、尚未绑定的 rank，按位置匹配到最近的未绑定块。
        final boundRankSet = map.keys.toSet();
        final unboundRanks = blockRanks.where((rk) => !boundRankSet.contains(rk)).toList();
        // 记录已绑定军衔的颜色块（避免把另一个 rank 再绑定到同一块）
        final usedBlockColors = <PieceColor>{};
        for (final entry in map.entries) {
          final bg = entry.value.bgColor;
          if (bg != PieceColor.unknown) usedBlockColors.add(bg);
        }
        if (unboundRanks.isNotEmpty) {
          for (final r in regions) {
            if (map.length >= blockRanks.length) break;
            // 跳过已绑定军衔的颜色块
            if (usedBlockColors.contains(r.dominantColor)) continue;
            // 块中心
            final blockCenter = r.boundingBox.center;
            // 找最近的未绑定 rank 的 OCR 文字中心
            Rank? nearestRank;
            double bestDist = double.infinity;
            for (final b in ocrResults) {
              final cleaned = CharDeduction.filterToKnownChars(b.text as String);
              final rk = cleaned.isNotEmpty ? RankMapping.fromText(cleaned) : Rank.unknown;
              if (rk == Rank.unknown || map.containsKey(rk)) continue;
              final d = (b.boundingBox.center.dx - blockCenter.dx).abs() +
                  (b.boundingBox.center.dy - blockCenter.dy).abs();
              if (d < bestDist) { bestDist = d; nearestRank = rk; }
            }
            if (nearestRank == null) break;

            final blockColor = await _colorDetector.analyzeColorBlock(
              imagePath, r.boundingBox, r.dominantColor,
            );
            final finalBg = r.dominantColor != PieceColor.unknown
                ? r.dominantColor : blockColor.bgColor;
            map[nearestRank] = PieceColorAnalysis(
              textColor: blockColor.textColor,
              bgColor: finalBg,
              bgVotes: blockColor.bgVotes,
              glareRatio: blockColor.glareRatio,
              debugImagePath: blockColor.debugImagePath,
            );
            usedBlockColors.add(r.dominantColor);
            _log('ColorBlock[${r.dominantColor}] matched by OCR rank: '
                '${nearestRank.label}');
          }
        }
        // 军衔键映射仅在 OCR 识别出 ≥2 个不同军衔时建立。
        // 同军衔对（如 排长 vs 排长）不能用 rank-keyed map——
        // 两个物理区域颜色不同，按军衔合并会把两颗判成同色。
        if (map.length >= 2 && blockRanks.toSet().length >= 2) {
          colorAnalysisByRank = map;
          _log('ColorBlock: established rank->color map (${map.length} blocks)');
          await _writeColorBlockLog('ESTABLISHED map: '
              '${map.entries.map((e) => "${e.key.label}(text=${e.value.textColor} bg=${e.value.bgColor})").join(",")}');
        }
        } // end if (regions.length >= 2)
      } // end if (hasShortEdgeFeature)
    } catch (e) {
      _log('ColorBlock build error: $e');
      await _writeColorBlockLog('ERROR: $e');
    }
    // 定位器模式下显式保持 null：Path A（颜色块映射）与区域就近修正都靠它触发，
    // 必须保证不触发。
    _blockColorAnalysisByRank = locatorMode ? null : colorAnalysisByRank;

    // 颜色块映射（map）是对每个物理颜色块单独 analyzeColor + 块内 OCR
    // 得到的权威结果。map 建立后，主循环对 map 内的军衔会 SKIP-NORMAL
    // （见下方 blockMap 判断），因此这些军衔必须由这里产出棋子。
    // 旧逻辑只补"OCR 没识别到"的军衔，导致 OCR 识别到但读错的军衔
    // （Normal 被 SKIP + 此处又跳过）两颗路都不产出——正确结果被丢弃，
    // 只能退回其它照片误读的 Normal 棋子（2026-09-27 连长/营长互换根因）。
    final map = _blockColorAnalysisByRank;
    if (map != null) {
      for (final entry in map.entries) {
        final rk = entry.key;
        if (rk == Rank.unknown) continue;
        final color = entry.value;
        _log('ColorBlock: adding ${rk.label} from color block '
            'text=${color.textColor} bg=${color.bgColor}');
        await _writeColorBlockLog('ADD-PIECE from color block: ${rk.label} '
            'text=${color.textColor} bg=${color.bgColor}');
        pieces.add(RecognizedPiece(
          text: rk.label,
          rank: rk,
          colorAnalysis: color,
          imagePath: imagePath,
          boundingBox: null,
        ));
      }
    }

    for (final block in ocrResults) {
      try {
        var text = block.text as String;
        final box = block.boundingBox as Rect;
        final cornerPoints = (block.cornerPoints as List<Offset>?);
        final confidence = (block.confidence as double?) ?? 0.0;

        // Clean text: remove OCR noise (non-17-set chars)
        final rawText = text;
        text = CharDeduction.filterToKnownChars(text);
        // 调试：写入文件日志，记录每个 block 的处理流程（含置信度）
        try {
          final logDir = await getApplicationDocumentsDirectory();
          final logFile = File('${logDir.path}/ocrproc_log.txt');
          final validRank = text.isEmpty ? 'SKIP(empty)' : (CharDeduction.isValidTextForAnyRank(text)
              ? 'valid' : 'crosspiece');
          await logFile.writeAsString(
            '${DateTime.now().toIso8601String()} raw="$rawText" cleaned="$text" '
            'boxW=${box.width.round()} boxH=${box.height.round()} '
            'cx=${box.center.dx.round()} cy=${box.center.dy.round()} '
            'conf=${confidence.toStringAsFixed(2)} $validRank\n',
            mode: FileMode.append,
          );
        } catch (_) {}
        if (text.isEmpty) {
          _log('Cleaned[$photoIdx]: $rawText -> EMPTY, skipping');
          continue;
        }
        if (text != rawText) {
          _log('Cleaned[$photoIdx]: $rawText -> $text');
        }

        // ===== Cross-piece merge detection =====
        if (!CharDeduction.isValidTextForAnyRank(text)) {
          _log('CrossPiece[$photoIdx]: $text is not valid rank, splitting...');
          final splitTexts = CharDeduction.splitMergedText(text);

          if (splitTexts.length >= 2) {
            final elementCornersList = block.elementCorners;

            // 计算两个子块的文字中心，用于接缝检测
            final subBoxes = <Rect>[];
            if (elementCornersList != null && elementCornersList.length >= 2) {
              int idx = 0;
              for (int si2 = 0; si2 < splitTexts.length; si2++) {
                final n = splitTexts[si2].length;
                double minX = double.infinity, minY = double.infinity;
                double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
                int cnt = 0;
                for (int ei = idx; ei < idx + n && ei < elementCornersList.length; ei++) {
                  for (final c in elementCornersList[ei]) {
                    if (c.dx < minX) minX = c.dx; if (c.dy < minY) minY = c.dy;
                    if (c.dx > maxX) maxX = c.dx; if (c.dy > maxY) maxY = c.dy;
                    cnt++;
                  }
                }
                if (cnt > 0) {
                  subBoxes.add(Rect.fromLTRB(minX, minY, maxX, maxY));
                } else {
                  subBoxes.add(box);
                }
                idx += n;
              }
            } else {
              // 无 elementCorners，回退到按文本长度等分
              final halfW = box.width / splitTexts.length;
              for (int si2 = 0; si2 < splitTexts.length; si2++) {
                subBoxes.add(Rect.fromLTRB(
                  box.left + si2 * halfW, box.top,
                  box.left + (si2 + 1) * halfW, box.bottom,
                ));
              }
            }

            // 用颜色分割找真实分界线（优先，两颗棋子颜色不同，颜色边界即真实接缝），
            // 失败则回退 SeamDetector / 几何中点。
            SeamLine? seamLine;
            double splitX;
            if (subBoxes.length >= 2) {
              seamLine = await _colorDetector.findColorSeam(imagePath, box);
              if (seamLine != null) {
                splitX = seamLine.splitValue;
                _log('CrossPiece: color seam found at $seamLine');
              } else {
                final seamDetector = SeamDetector();
                seamLine = await seamDetector.detect(
                  imagePath: imagePath,
                  box1: subBoxes[0],
                  box2: subBoxes[1],
                  fullScanArea: box,
                );
                if (seamLine != null) {
                  splitX = seamLine.splitValue;
                  _log('CrossPiece: physical seam found at $seamLine');
                } else {
                  // 回退到两个子块中心的几何中点
                  splitX = (subBoxes[0].center.dx + subBoxes[1].center.dx) / 2;
                  _log('CrossPiece: no seam found, fallback to geometric splitX=$splitX');
                }
              }
            } else {
              splitX = box.left + box.width / 2;
            }

            // 用颜色分割检测两颗棋子的实际区域（独立于OCR位置），
            // 得到每颗棋子的紧贴边界区域，用于颜色采样。
            // 如果检测成功（2个区域），用棋子区域替代基于OCR位置的scanArea。
            final pieceDetector = PieceDetector(log: _log);
            final pieceRegions = await pieceDetector.detectPieceRegions(imagePath, box);
            final bool usePieceRegions = pieceRegions.length >= 2;
            if (usePieceRegions) {
              _log('CrossPiece: using piece regions for color sampling');
            }

            int elemIdx = 0;
            for (int si = 0; si < splitTexts.length; si++) {
              final subText = splitTexts[si];
              final subRank = RankMapping.fromText(subText);
              if (subRank == Rank.unknown) continue;

              List<Offset>? subCorners;
              Offset? subCharCenter1;
              Offset? subCharCenter2;

              if (elementCornersList != null &&
                  elemIdx + subText.length <= elementCornersList.length) {
                subCorners = <Offset>[];
                for (int ei = elemIdx; ei < elemIdx + subText.length; ei++) {
                  subCorners.addAll(elementCornersList[ei]);
                }
                if (subCorners.length >= 2) {
                  subCharCenter1 = subCorners.first;
                  subCharCenter2 = subCorners.last;
                }
              } else {
                subCorners = cornerPoints;
              }

              // 用棋子区域做颜色采样，或回退到基于OCR位置的scanArea
              final Rect scanArea;
              final Offset subMyCenter = subCharCenter2 != null
                  ? Offset((subCharCenter1!.dx + subCharCenter2.dx) / 2,
                      (subCharCenter1.dy + subCharCenter2.dy) / 2)
                  : (subCharCenter1 ?? subBoxes[si].center);

              int bestIdx = 0;

              if (usePieceRegions) {
                // 找离本文字中心最近的棋子区域
                double minDist = double.infinity;
                bestIdx = 0;
                for (int pi = 0; pi < pieceRegions.length; pi++) {
                  final pc = pieceRegions[pi].boundingBox.center;
                  final d = (subMyCenter.dx - pc.dx).abs() + (subMyCenter.dy - pc.dy).abs();
                  if (d < minDist) { minDist = d; bestIdx = pi; }
                }
                scanArea = pieceRegions[bestIdx].boundingBox;
                _log('CrossPiece[$photoIdx][$si]: $subText -> piece region ${pieceRegions[bestIdx].dominantColor} $scanArea');
              } else {
                // 回退到原有逻辑：用中点分割
                final Offset otherCenter = subBoxes.length > 1
                    ? subBoxes[1 - si].center
                    : subBoxes[si].center;
                final double midX = (subMyCenter.dx + otherCenter.dx) / 2;
                final double midY = (subMyCenter.dy + otherCenter.dy) / 2;
                final bool isVertical = (otherCenter.dy - subMyCenter.dy).abs() <=
                    (otherCenter.dx - subMyCenter.dx).abs();
                if (isVertical) {
                  if (subMyCenter.dx > otherCenter.dx) {
                    scanArea = Rect.fromLTRB(midX, box.top, box.right, box.bottom);
                  } else {
                    scanArea = Rect.fromLTRB(box.left, box.top, midX, box.bottom);
                  }
                } else {
                  if (subMyCenter.dy > otherCenter.dy) {
                    scanArea = Rect.fromLTRB(box.left, midY, box.right, box.bottom);
                  } else {
                    scanArea = Rect.fromLTRB(box.left, box.top, box.right, midY);
                  }
                }
              }

              // 调试：记录实际采样区域和文字中心
              try {
                final logDir = await getApplicationDocumentsDirectory();
                final logFile = File('${logDir.path}/scan_log.txt');
                await logFile.writeAsString(
                  '${DateTime.now().toIso8601String()} rank=${subRank.label} '
                  'subMyCenter=(${subMyCenter.dx.round()},${subMyCenter.dy.round()}) '
                  'scanArea=${scanArea.left.round()},${scanArea.top.round()},'
                  '${scanArea.width.round()}x${scanArea.height.round()} box=${box.width.round()}x${box.height.round()}\n',
                  mode: FileMode.append,
                );
              } catch (_) {}

              // 跨棋子：直接用子块的完整 OCR 角点（subCorners），不裁剪。
              // 之前用 _subPieceQuad 裁剪到 scanArea 导致角点退化（红框缺失）。
              // 完整角点让 analyzeColor 能在橙色框全区域采样底色。
              final subColor = await _colorDetector.analyzeColor(
                imagePath, scanArea,
                cornerPoints: subCorners,
                splitX: splitX,
                seamLine: seamLine,
                thisPieceCenter: subMyCenter,
                charCenter1: subCharCenter1,
                charCenter2: subCharCenter2,
              );
              // 用 PieceDetector 检测到的棋子底色修正 bgColor。
              // PieceDetector 基于颜色连通块分离，底色（绿/黄）是可靠确定的；
              // analyzeColor 内部的色相分离可能在 bbox 混入相邻棋子时反转。
              final PieceColorAnalysis finalColor;
              if (usePieceRegions) {
                final pc = pieceRegions[bestIdx].dominantColor;
                finalColor = PieceColorAnalysis(
                  textColor: subColor.textColor,
                  bgColor: pc != PieceColor.unknown ? pc : subColor.bgColor,
                  bgVotes: subColor.bgVotes,
                  glareRatio: subColor.glareRatio,
                  debugImagePath: subColor.debugImagePath,
                );
                _log('CrossPiece[$photoIdx][$si]: override bgColor '
                    '${subColor.bgColor} -> $pc (piece region dominant)');
              } else {
                finalColor = subColor;
              }
              if (finalColor.debugImagePath != null) {
                debugPhotoPaths.add(finalColor.debugImagePath!);
                overlays.add(DebugOverlay(
                  finalColor.debugImagePath!,
                  '${si == 0 ? "左" : "右"}-${subRank.label}',
                ));
              }
              pieces.add(RecognizedPiece(
                text: subText,
                rank: subRank,
                colorAnalysis: finalColor,
                imagePath: imagePath,
                boundingBox: scanArea,
              ));
              _log('CrossPiece[$photoIdx][$si]: $subText -> ${subRank.label} box=$scanArea');

              elemIdx += subText.length;
            }
            continue;
          } else {
            _log('CrossPiece[$photoIdx]: $text could not be split');
          }
        }

        // Collect sibling rects and adjacent piece info
        final siblingRects = <Rect>[];
        Offset? adjCenter;
        Offset? myCenter;
        Rect? adjBox;
        dynamic adjBlock;
        for (final other in ocrResults) {
          if (identical(other, block)) continue;
          // 判断是否为"同一颗棋子的两个字"（如"司"+"令"→"司令"）。
          // 必须同时满足：空间接近 + 文字合并后是有效军衔。
          // 避免把两颗相邻棋子（"司令"+"营长"）误判为同一颗，
          // 导致采样区横跨两颗棋子、颜色识别失败。
          final mergedText = block.text + other.text;
          final mergedTextRev = other.text + block.text;
          final isSamePieceText = CharDeduction.isValidTextForAnyRank(mergedText) ||
              CharDeduction.isValidTextForAnyRank(mergedTextRev);
          if (likelySamePiece(block.boundingBox, other.boundingBox) && isSamePieceText) {
            // ignore: avoid_print
            print('OCRPROC:   sibling same-piece: "${block.text}" + "${other.text}"');
            siblingRects.add(other.boundingBox);
          } else {
            // 仅在水平间隙较小（确实是相邻两颗棋子）时才视为相邻，画接缝线
            final gap = (block.boundingBox.center.dx - other.boundingBox.center.dx).abs()
                - (block.boundingBox.width + other.boundingBox.width) / 2;
            // ignore: avoid_print
            print('OCRPROC:   gap("${block.text}","${other.text}")=${gap.round()} '
                'threshold=${(imageWidth * 0.25).round()} -> ${gap < imageWidth * 0.25 ? "ADJACENT" : "far"}');
            if (gap < imageWidth * 0.25) {
              if (adjCenter == null) {
                adjCenter = other.boundingBox.center;
                adjBox = other.boundingBox;
                adjBlock = other;
                myCenter = block.boundingBox.center;
              }
            }
          }
        }
        // 两颗相邻棋子相接处的接缝线（splitX），用于调试图绘制对比线
        double? adjSplitX;
        SeamLine? adjSeamLine;
        if (adjBox != null && myCenter != null && adjCenter != null && adjBlock != null) {
          final left = myCenter.dx <= adjCenter.dx ? block.boundingBox : adjBox;
          final right = myCenter.dx <= adjCenter.dx ? adjBox : block.boundingBox;
          adjSplitX = (left.right + right.left) / 2;

          // "跨缝同头"字符锚点：两块各自的 elementCorners 字符中心中，
          // 取跨块距离最近的一对——它们跨缝位置对称，连线中点即接缝锚点。
          // 单字缺字场景（一侧只认出一个字）由此自然修正。
          // 扫描沿 ±V 对称进行，锚点先后顺序不影响结果。
          final (a1, a2) = _sameHeadAnchors(block, adjBlock);

          // 用物理接缝检测优化 splitX（任意角度扫描）
          final seamDetector = SeamDetector();
          adjSeamLine = await seamDetector.detect(
            imagePath: imagePath,
            box1: block.boundingBox,
            box2: adjBox,
            fullScanArea: block.boundingBox.expandToInclude(adjBox),
            anchor1: a1,
            anchor2: a2,
          );
          if (adjSeamLine != null) {
            adjSplitX = adjSeamLine.splitValue;
            _log('Normal: physical seam found at $adjSeamLine');
          } else {
            // 物理接缝失败：轴对齐堆叠（明显左右或上下）时用几何兜底接缝，
            // 强制裁剪生效，堵住"静默不裁"漏洞。
            // 斜排时轴对齐切割可能误伤本子文字，交由物理区域就近修正兜底。
            final dx = (adjCenter.dx - myCenter.dx).abs();
            final dy = (adjCenter.dy - myCenter.dy).abs();
            if (dx >= dy * 2 || dy >= dx * 2) {
              adjSeamLine = _geometricSeam(myCenter, adjCenter);
              if (adjSeamLine != null) {
                adjSplitX = adjSeamLine.splitValue;
                _log('Normal: geometric fallback seam at $adjSeamLine');
              }
            }
          }
        }

        // ===== Normal processing =====
        final rank = RankMapping.fromText(text);
        if (rank == Rank.unknown) continue;

        // 若颜色块映射已为该 rank 建立了可靠结果，则跳过 Normal processing。
        // 短边相接时 Normal processing 的 analyzeColor 常因 OCR box 跨子产生
        // 错误颜色（如营长被识别成绿字黄底），这些错误结果会污染装配投票，
        // 盖过颜色块方案的正确结果。颜色块映射基于物理真实颜色块，更可靠。
        final blockMap = _blockColorAnalysisByRank;
        if (blockMap != null && blockMap.containsKey(rank)) {
          await _writeColorBlockLog('SKIP-NORMAL: ${rank.label} (already in color block map)');
          continue;
        }

        final (scanArea: tightBox, :charCenter1, :charCenter2) = computeTextRegionFromGeometry(box, cornerPoints,
            siblingTextRegions: siblingRects.isNotEmpty ? siblingRects : null,
            imageSize: Size(imageWidth.toDouble(), imageHeight.toDouble()));
        myCenter = charCenter2 != null
            ? Offset((charCenter1!.dx + charCenter2.dx) / 2, (charCenter1.dy + charCenter2.dy) / 2)
            : tightBox.center;
        final bool isWideBlock =
            !locatorMode && imageWidth > 0 && tightBox.width > imageWidth * 0.35;

        if (isWideBlock) {
          _log('WideBlock[$photoIdx]: ${tightBox.width.toInt()}px > ${(imageWidth * 0.35).toInt()}px');
          
          Rect leftRect, rightRect;
          
          // 通用分割：基于两字中心的中垂线（支持任意角度：左右、上下、斜向）
          if (charCenter1 != null && charCenter2 != null) {
            final midPoint = Offset((charCenter1.dx + charCenter2.dx) / 2, (charCenter1.dy + charCenter2.dy) / 2);
            
            // 使用 clipToOwnSide 进行自适应裁剪
            leftRect = clipToOwnSide(tightBox, charCenter1, midPoint, imageSize: Size(imageWidth.toDouble(), imageHeight.toDouble()));
            rightRect = clipToOwnSide(tightBox, charCenter2, midPoint, imageSize: Size(imageWidth.toDouble(), imageHeight.toDouble()));
          } else {
            // 兜底：只有一个中心或无中心信息，退化为宽度二等分
            final halfW = tightBox.width / 2;
            leftRect = Rect.fromLTRB(tightBox.left, tightBox.top, tightBox.left + halfW, tightBox.bottom);
            rightRect = Rect.fromLTRB(tightBox.left + halfW, tightBox.top, tightBox.right, tightBox.bottom);
          }

          final leftColor0 = await _colorDetector.analyzeColor(
            imagePath, leftRect,
            siblingTextRegions: siblingRects.isNotEmpty ? siblingRects : null,
            adjacentPieceCenter: adjCenter,
            thisPieceCenter: charCenter1 ?? tightBox.center,
            charCenter1: charCenter1,
            charCenter2: charCenter2,
            splitX: adjSplitX,
            seamLine: adjSeamLine,
          );
          final rightColor0 = await _colorDetector.analyzeColor(
            imagePath, rightRect,
            siblingTextRegions: siblingRects.isNotEmpty ? siblingRects : null,
            adjacentPieceCenter: adjCenter,
            thisPieceCenter: charCenter2 ?? tightBox.center,
            charCenter1: charCenter1,
            charCenter2: charCenter2,
            splitX: adjSplitX,
            seamLine: adjSeamLine,
          );

          // 用 PieceDetector 颜色块修正左右两半的底色
          final leftColor = await _matchPieceColor(
            imagePath, imageWidth, imageHeight,
            photoIdx: photoIdx,
            rank: rank,
            myCenter: leftRect.center,
            analysis: leftColor0,
            hasAdjacent: adjCenter != null,
          );
          final rightColor = await _matchPieceColor(
            imagePath, imageWidth, imageHeight,
            photoIdx: photoIdx,
            rank: rank,
            myCenter: rightRect.center,
            analysis: rightColor0,
            hasAdjacent: adjCenter != null,
          );

          if (leftColor.debugImagePath != null) {
            debugPhotoPaths.add(leftColor.debugImagePath!);
            overlays.add(DebugOverlay(leftColor.debugImagePath!, '左-${rank.label}'));
          }
          if (rightColor.debugImagePath != null) {
            debugPhotoPaths.add(rightColor.debugImagePath!);
            overlays.add(DebugOverlay(rightColor.debugImagePath!, '右-${rank.label}'));
          }

          pieces.add(RecognizedPiece(
            text: text, rank: rank, colorAnalysis: leftColor,
            imagePath: imagePath, boundingBox: leftRect,
          ));
          pieces.add(RecognizedPiece(
            text: text, rank: rank, colorAnalysis: rightColor,
            imagePath: imagePath, boundingBox: rightRect,
          ));
          _log('Piece[$photoIdx](L): ${rank.label} ${leftColor.debugString}');
          _log('Piece[$photoIdx](R): ${rank.label} ${rightColor.debugString}');
        } else {
          final colorAnalysis = await _colorDetector.analyzeColor(
            imagePath, tightBox,
            cornerPoints: cornerPoints,
            siblingTextRegions: siblingRects.isNotEmpty ? siblingRects : null,
            adjacentPieceCenter: adjCenter,
            thisPieceCenter: myCenter,
            charCenter1: charCenter1,
            charCenter2: charCenter2,
            splitX: adjSplitX,
            seamLine: adjSeamLine,
          );

          // 短边相接时 ML Kit 返回的 OCR box 可能覆盖两颗棋子，
          // analyzeColor 采样跨子导致底色识别反转（营长被识别成绿字黄底）。
          // 用 PieceDetector 的颜色连通块修正底色：文字中心离哪个底色块最近，
          // 就用该底色块的 dominantColor 作为底色（颜色块位置是物理真实的）。
          final PieceColorAnalysis finalColor = await _matchPieceColor(
            imagePath, imageWidth, imageHeight,
            photoIdx: photoIdx,
            rank: rank,
            myCenter: myCenter,
            analysis: colorAnalysis,
            hasAdjacent: adjCenter != null,
          );

          // 物理颜色块就近修正底色：同军衔相邻/斜排时 OCR 框常跨子采样
          // （夜间案例：黄底被旁边白底污染成 white）。
          // 块文字中心落在哪个物理区域内，就采信该区域的 dominantColor。
          PieceColorAnalysis regionColor = finalColor;
          if (_pieceRegionsForPhoto.length >= 2) {
            PieceRegion? nearest;
            double bestD = double.infinity;
            for (final r in _pieceRegionsForPhoto) {
              final d = (myCenter - r.boundingBox.center).distance;
              if (d < bestD) {
                bestD = d;
                nearest = r;
              }
            }
            final inside = nearest != null &&
                nearest.boundingBox
                    .inflate(nearest.boundingBox.longestSide * 0.35)
                    .contains(myCenter);
            if (inside && shouldOverrideBgWithRegion(
                primaryBg: finalColor.bgColor,
                candidateBg: nearest.dominantColor)) {
              regionColor = PieceColorAnalysis(
                textColor: finalColor.textColor,
                bgColor: nearest.dominantColor,
                bgVotes: finalColor.bgVotes,
                glareRatio: finalColor.glareRatio,
                debugImagePath: finalColor.debugImagePath,
              );
              _log('RegionFix[$photoIdx]: ${rank.label} bg '
                  '${finalColor.bgColor} -> ${nearest.dominantColor} '
                  '(nearest physical region)');
            }
          }

          if (regionColor.debugImagePath != null) {
            debugPhotoPaths.add(regionColor.debugImagePath!);
            overlays.add(DebugOverlay(regionColor.debugImagePath!, rank.label));
          }
          pieces.add(RecognizedPiece(
            text: text, rank: rank, colorAnalysis: regionColor,
            imagePath: imagePath, boundingBox: tightBox,
          ));
          _log('Piece[$photoIdx]: ${rank.label} ${regionColor.debugString}');
        }
      } catch (e) {
        _log('Color detect error: $e');
      }
    }

    return PhotoProcessingResult(
      pieces: pieces,
      overlays: overlays,
      debugPhotoPaths: debugPhotoPaths,
    );
  }
}
