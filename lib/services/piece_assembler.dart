import 'dart:io';
import 'package:flutter/rendering.dart';
import 'package:path_provider/path_provider.dart';
import '../models/debug_overlay.dart';
import '../models/piece.dart';
import '../models/piece_color.dart';
import '../models/rank.dart';
import '../models/recognized_piece.dart';
import '../services/color_detector.dart';

/// 棋子装配结果：包含阵营判定后的两个 Piece 对象及播报文本。
class PieceAssemblyResult {
  final Piece piece1;
  final Piece piece2;
  final String announceText;
  final List<DebugOverlay> overlays;
  final List<String> debugPhotoPaths;
  final bool isTextFallback;

  PieceAssemblyResult({
    required this.piece1,
    required this.piece2,
    required this.announceText,
    required this.overlays,
    required this.debugPhotoPaths,
    required this.isTextFallback,
  });
}

/// 棋子装配器：对 OCR + 颜色分析后的棋子列表做分组去重、尺寸校验、阵营判定。
///
/// 职责：
/// 1. 按 rank 分组，组内选最优代表（精确匹配 > 颜色完整度 > 低反光）
/// 2. 位置排序（左到右），取前两个
/// 3. 尺寸校验：若两棋子宽/高比 > 1.3，用大棋子的 box 重采色
/// 4. 阵营判定：底色不同→底色，底色相同→文字色
/// 5. 生成播报文本
///
/// 不涉及 UI 状态管理，纯数据处理。
class PieceAssembler {
  PieceAssembler._();

  /// 装配棋子，返回 [PieceAssemblyResult]；若唯一棋子数 < 2 则返回 null。
  static Future<PieceAssemblyResult?> assemble({
    required List<RecognizedPiece> allPieces,
    required ColorDetector colorDetector,
    required bool debugMode,
    required void Function(String) log,
  }) async {
    // 调试：文件日志，记录收到的棋子
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/assembler_log.txt');
      final sb = StringBuffer('${DateTime.now().toIso8601String()} allPieces=${allPieces.length}\n');
      for (final p in allPieces) {
        final b = p.boundingBox;
        final bstr = b != null ? 'bx=${b.center.dx.round()} by=${b.center.dy.round()} w=${b.width.round()} h=${b.height.round()}' : 'null';
        sb.writeln('  rank=${p.rank.label} text="${p.text}" t=${p.colorAnalysis.textColor} bg=${p.colorAnalysis.bgColor} $bstr');
      }
      await f.writeAsString(sb.toString(), mode: FileMode.append);
    } catch (_) {}

    if (allPieces.length < 2) {
      log('PieceAssembler: insufficient pieces (${allPieces.length})');
      return null;
    }

    // 1. 按 rank 分组
    final grouped = <Rank, List<RecognizedPiece>>{};
    for (final p in allPieces) {
      grouped.putIfAbsent(p.rank, () => []).add(p);
    }

    // 1.5 同军衔两颗棋子（如"排长 vs 排长"）：cluster 内棋子 box 中心若明显
    // 分成两个位置簇（左右/上下分开），说明是两颗同军衔棋子，需保留两个代表。
    // 正常情况下同 rank 多棋子是同一颗棋子的多次识别（box 中心接近），应合并。
    // 注意：拆分后必须按"簇"保留——每个簇各选一个代表，
    // 不能合并回同一个列表（否则第2步每组只选1个，同军衔对永远无法装配）。
    final clustersByRank = <Rank, List<List<RecognizedPiece>>>{};
    for (final entry in grouped.entries) {
      final cluster = entry.value;
      if (cluster.length < 2) {
        clustersByRank[entry.key] = [cluster];
        continue;
      }
      // 有 box 的棋子按中心位置聚类（k-means k=2），无 box 的（颜色块方案）单独处理
      final withBox = cluster.where((p) => p.boundingBox != null).toList();
      final noBox = cluster.where((p) => p.boundingBox == null).toList();
      if (withBox.length < 2) {
        clustersByRank[entry.key] = [cluster];
        continue;
      }
      // 计算所有 box 中心，判断是否分成两组（两簇距离远）
      final centers = withBox.map((p) => p.boundingBox!.center).toList();
      final c0 = centers[0];
      double maxD = -1;
      int i1 = 0;
      for (int i = 1; i < centers.length; i++) {
        final d = (centers[i].dx - c0.dx).abs() + (centers[i].dy - c0.dy).abs();
        if (d > maxD) { maxD = d; i1 = i; }
      }
      final c1 = centers[i1];
      // 两簇中心的曼哈顿距离（像素）
      final dist = (c0.dx - c1.dx).abs() + (c0.dy - c1.dy).abs();
      // 同 rank 的多次识别大多是"同一颗棋子拍了多张"——两框高度重叠。
      // 只有位置相距够远 **且** 两框基本不重叠时，才是两颗同军衔棋子。
      // （实测同一颗棋子跨两张照片 box 中心可差 200+px 但仍高度重叠；
      //  只按 200px 距离会把它拆成两颗，截断时挤掉另一颗不同军衔的棋子 → 判平。）
      final boxA = withBox[0].boundingBox!;
      final boxB = withBox[i1].boundingBox!;
      final iou = _boxIoU(boxA, boxB);
      if (dist > 200 && iou < 0.25) {
        final g0 = <RecognizedPiece>[];
        final g1 = <RecognizedPiece>[];
        for (int i = 0; i < withBox.length; i++) {
          final p = withBox[i];
          final c = centers[i];
          final d0 = (c.dx - c0.dx).abs() + (c.dy - c0.dy).abs();
          final d1 = (c.dx - c1.dx).abs() + (c.dy - c1.dy).abs();
          (d0 <= d1 ? g0 : g1).add(p);
        }
        // 无 box 的颜色块棋子按数量补充分配
        for (int i = 0; i < noBox.length; i++) {
          (i % 2 == 0 ? g0 : g1).add(noBox[i]);
        }
        // 两个位置簇各保留为一个独立组（各自产出一个代表）
        final clusters = <List<RecognizedPiece>>[];
        if (g0.isNotEmpty) clusters.add(g0);
        if (g1.isNotEmpty) clusters.add(g1);
        clustersByRank[entry.key] = clusters.isNotEmpty
            ? clusters
            : [cluster];
      } else {
        clustersByRank[entry.key] = [cluster];
      }
    }

    // 2. 每个簇内选最优代表（同军衔拆分出的两个簇会各自产出一个代表）
    // 用投票决定底色/文字色：一次碰吃拍多张照片，同一 rank 可能有多个识别，
    // 个别识别可能错误（如营长被误识别为 green/yellow）。投票取多数，
    // 避免选到错误的代表导致阵营判定反了。
    final uniquePieces = <RecognizedPiece>[];
    for (final entry in clustersByRank.entries) {
      for (final cluster in entry.value) {
      if (cluster.length <= 1) {
        uniquePieces.add(cluster.first);
        continue;
      }
      // 颜色块方案产出的棋子（boundingBox==null）基于物理真实颜色块，
      // 底色/文字色可靠；Normal processing 的（有box）在短边相接时可能
      // 因 OCR box 跨子产生错误颜色。
      // 优先：若存在颜色块方案结果（box==null），直接采用它（它最可靠）。
      final colorBlockPieces = cluster.where((p) => p.boundingBox == null).toList();
      if (colorBlockPieces.isNotEmpty) {
        // 颜色块结果可能有多个（跨照片），选 textColor/bgColor 最完整的
        RecognizedPiece? best;
        for (final p in colorBlockPieces) {
          if (best == null) { best = p; continue; }
          final pCompleteness = (p.colorAnalysis.bgColor != PieceColor.unknown ? 1 : 0) +
              (p.colorAnalysis.textColor != PieceColor.unknown ? 1 : 0);
          final bCompleteness = (best.colorAnalysis.bgColor != PieceColor.unknown ? 1 : 0) +
              (best.colorAnalysis.textColor != PieceColor.unknown ? 1 : 0);
          if (pCompleteness > bCompleteness) best = p;
        }
        uniquePieces.add(best ?? cluster.first);
        continue;
      }
      // 无颜色块结果，退化为普通投票
      // 投票
      final bgVotes = <PieceColor, int>{};
      final textVotes = <PieceColor, int>{};
      for (final p in cluster) {
        if (p.colorAnalysis.bgColor != PieceColor.unknown) {
          bgVotes[p.colorAnalysis.bgColor] = (bgVotes[p.colorAnalysis.bgColor] ?? 0) + 1;
        }
        if (p.colorAnalysis.textColor != PieceColor.unknown) {
          textVotes[p.colorAnalysis.textColor] = (textVotes[p.colorAnalysis.textColor] ?? 0) + 1;
        }
      }
      PieceColor voteWinner(Map<PieceColor, int> votes) {
        if (votes.isEmpty) return PieceColor.unknown;
        return votes.entries.reduce((a, b) => a.value > b.value ? a : b).key;
      }
      final bgWinner = voteWinner(bgVotes);
      final textWinner = voteWinner(textVotes);
      // 选最匹配投票结果的代表
      RecognizedPiece? best;
      for (final p in cluster) {
        if (best == null) { best = p; continue; }
        final pScore = (p.colorAnalysis.bgColor == bgWinner ? 1 : 0) +
            (p.colorAnalysis.textColor == textWinner ? 1 : 0);
        final bScore = (best.colorAnalysis.bgColor == bgWinner ? 1 : 0) +
            (best.colorAnalysis.textColor == textWinner ? 1 : 0);
        if (pScore > bScore) best = p;
      }
      uniquePieces.add(best ?? cluster.first);
      }
    }

    // 3. 位置排序
    uniquePieces.sort((a, b) {
      final ax = a.boundingBox?.center.dx ?? 0;
      final bx = b.boundingBox?.center.dx ?? 0;
      return ax.compareTo(bx);
    });

    // 4. 过滤假阳性
    if (uniquePieces.length > 2) {
      uniquePieces.removeWhere((p) => p.text != p.rank.label);
      if (uniquePieces.length > 2) uniquePieces.length = 2;
    }

    if (uniquePieces.length < 2) return null;

    var rp1 = uniquePieces[0];
    var rp2 = uniquePieces[1];

    // 5. 调试输出
    void debugPieceInfo(String label, RecognizedPiece p) {
      final box = p.boundingBox;
      final boxStr = box != null
          ? 'box=(${box.left.toInt()},${box.top.toInt()}) ${box.width.toInt()}x${box.height.toInt()} cx=${box.center.dx.toInt()} cy=${box.center.dy.toInt()}'
          : 'box=null';
      log('  $label: text="${p.text}" rank=${p.rank.label} '
          'textColor=${p.colorAnalysis.textColor} bgColor=${p.colorAnalysis.bgColor} $boxStr');
    }
    log('====== ColorPair DEBUG ======');
    debugPieceInfo('rp1', rp1);
    debugPieceInfo('rp2', rp2);

    // 6. 收集兄弟 rect（用于缝隙采样）
    final siblingRects = <Rect>[];
    for (final p in allPieces) {
      if (p.boundingBox != null) siblingRects.add(p.boundingBox!);
    }

    final overlays = <DebugOverlay>[];
    final debugPhotoPaths = <String>[];

    // 7. 尺寸校验
    if (rp1.boundingBox != null && rp2.boundingBox != null) {
      final b1 = rp1.boundingBox!;
      final b2 = rp2.boundingBox!;
      final dx = (b2.center.dx - b1.center.dx).abs();
      final dy = (b2.center.dy - b1.center.dy).abs();
      final overlapX = (b1.width / 2 + b2.width / 2) - dx;
      final overlapY = (b1.height / 2 + b2.height / 2) - dy;
      log('  spacing: dx=$dx dy=$dy overlapX=${overlapX.toStringAsFixed(0)} overlapY=${overlapY.toStringAsFixed(0)}');

      final wRatio = b1.width > b2.width ? b1.width / b2.width : b2.width / b1.width;
      final hRatio = b1.height > b2.height ? b1.height / b2.height : b2.height / b1.height;

      if (wRatio > 1.3 || hRatio > 1.3) {
        final rp2TooWide = wRatio > 1.3 && b2.width > b1.width;
        final rp2TooTall = hRatio > 1.3 && b2.height > b1.height;
        final anomalyIsRp2 = rp2TooWide || rp2TooTall;
        final anomPiece = anomalyIsRp2 ? rp2 : rp1;
        final refPiece = anomalyIsRp2 ? rp1 : rp2;
        final anomBox = anomPiece.boundingBox!;
        final refBox = refPiece.boundingBox!;
        log('[SizeValidation] wRatio=${wRatio.toStringAsFixed(2)} hRatio=${hRatio.toStringAsFixed(2)} anomaly ${anomBox.width.toInt()}x${anomBox.height.toInt()} adjust to ${refBox.width.toInt()}x${refBox.height.toInt()}');

        final correctedBox = Rect.fromCenter(
          center: anomBox.center,
          width: refBox.width,
          height: refBox.height,
        );

        final newColor = await colorDetector.analyzeColor(
          anomPiece.imagePath, correctedBox,
          siblingTextRegions: siblingRects.isNotEmpty ? siblingRects : null,
        );
        if (newColor.debugImagePath != null) {
          debugPhotoPaths.add(newColor.debugImagePath!);
          overlays.add(DebugOverlay(newColor.debugImagePath!, '校正-${anomPiece.rank.label}'));
        }

        final updatedPiece = RecognizedPiece(
          text: anomPiece.text,
          rank: anomPiece.rank,
          colorAnalysis: newColor,
          imagePath: anomPiece.imagePath,
          boundingBox: correctedBox,
        );

        if (anomPiece == rp2) {
          uniquePieces[1] = updatedPiece;
        } else {
          uniquePieces[0] = updatedPiece;
        }
        rp1 = uniquePieces[0];
        rp2 = uniquePieces[1];

        log('[SizeValidation] Done - corrected ${anomPiece.text} box');
      } else {
        log('[SizeValidation] OK: wRatio=${wRatio.toStringAsFixed(2)} hRatio=${hRatio.toStringAsFixed(2)}');
      }
    }

    // 8. 阵营判定
    final bg1 = rp1.colorAnalysis.bgColor;
    final bg2 = rp2.colorAnalysis.bgColor;
    final text1 = rp1.colorAnalysis.textColor;
    final text2 = rp2.colorAnalysis.textColor;

    log('阵营判定: rp1=${rp1.text} bg1=$bg1 text1=$text1');
    log('阵营判定: rp2=${rp2.text} bg2=$bg2 text2=$text2');

    PieceColor sideColor1, sideColor2;
    String colorSource;

    if (bg1 != PieceColor.unknown && bg2 != PieceColor.unknown && bg1 != bg2) {
      sideColor1 = bg1;
      sideColor2 = bg2;
      colorSource = '底色';
      log('ColorPair: 底色区分 => $bg1 vs $bg2');
    } else if (text1 != PieceColor.unknown && text2 != PieceColor.unknown && text1 != text2) {
      sideColor1 = text1;
      sideColor2 = text2;
      colorSource = '文字色';
      log('ColorPair: 文字色区分 => $text1 vs $text2');
    } else {
      // 无法区分阵营时，优先用底色，其次文字色
      sideColor1 = bg1 != PieceColor.unknown ? bg1 : text1;
      sideColor2 = bg2 != PieceColor.unknown ? bg2 : text2;
      colorSource = '颜色相同';
      log('ColorPair: ⚠️ 颜色相同，使用检测到的颜色 => $sideColor1 vs $sideColor2');
    }

    final piece1 = Piece(
      chineseChar: rp1.text,
      rank: rp1.rank,
      color: sideColor1,
      textColor: text1,
      bgColor: bg1,
    );
    final piece2 = Piece(
      chineseChar: rp2.text,
      rank: rp2.rank,
      color: sideColor2,
      textColor: text2,
      bgColor: bg2,
    );

    log('Pieces: ${piece1.color.label}${piece1.rank.label} vs ${piece2.color.label}${piece2.rank.label} （$colorSource）');

    // 9. 播报文本（如实记录识别的颜色，调试用）
    final bool isTextFallback = colorSource == '文字色';
    String announceText;
    if (rp1.rank != Rank.unknown && rp2.rank != Rank.unknown) {
      if (isTextFallback) {
        // 文字色区分：记录"X字Y"
        announceText = '${text1.label}字${rp1.rank.label} 对 ${text2.label}字${rp2.rank.label}';
      } else if (bg1 != bg2) {
        // 底色区分：记录"X底Y"
        announceText = '${bg1.label}${rp1.rank.label} 对 ${bg2.label}${rp2.rank.label}';
      } else {
        // 颜色相同/无法区分：播报与复盘记录统一使用阵营色（sideColor），
        // 避免"听到红字、记录却是白底"的不一致（2026-09-06 夜间案例：
        // 双白底红字排长，播报以文字色"红色字"开头，记录按阵营色记"白色"）。
        announceText = '${sideColor1.label}${rp1.rank.label} 对 ${sideColor2.label}${rp2.rank.label}';
      }
    } else if (debugMode) {
      announceText = '识别 ${rp1.text} 对 ${rp2.text}';
    } else {
      announceText = '识别结果：${rp1.text} 对 ${rp2.text}';
    }

    return PieceAssemblyResult(
      piece1: piece1,
      piece2: piece2,
      announceText: announceText,
      overlays: overlays,
      debugPhotoPaths: debugPhotoPaths,
      isTextFallback: isTextFallback,
    );
  }
}

/// 两个矩形框的 IoU（交并比）。用于判断同 rank 的两次识别是不是同一颗棋子：
/// 同一颗棋子跨照片的框高度重叠；两颗不同棋子的框基本不重叠。
double _boxIoU(Rect a, Rect b) {
  final inter = a.intersect(b);
  if (inter.width <= 0 || inter.height <= 0) return 0;
  final i = inter.width * inter.height;
  final u = a.width * a.height + b.width * b.height - i;
  return u <= 0 ? 0 : i / u;
}
