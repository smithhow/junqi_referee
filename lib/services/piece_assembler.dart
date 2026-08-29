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

    // 2. 组内选最优代表
    // 用投票决定底色/文字色：一次碰吃拍多张照片，同一 rank 可能有多个识别，
    // 个别识别可能错误（如营长被误识别为 green/yellow）。投票取多数，
    // 避免选到错误的代表导致阵营判定反了。
    final uniquePieces = <RecognizedPiece>[];
    for (final entry in grouped.entries) {
      final cluster = entry.value;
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
      sideColor1 = PieceColor.unknown;
      sideColor2 = PieceColor.unknown;
      colorSource = '无法区分';
      log('ColorPair: ❌ 无法区分，设为 unknown => bg=($bg1,$bg2) text=($text1,$text2)');
    }

    final piece1 = Piece(
      chineseChar: rp1.text,
      rank: rp1.rank,
      color: sideColor1,
    );
    final piece2 = Piece(
      chineseChar: rp2.text,
      rank: rp2.rank,
      color: sideColor2,
    );

    log('Pieces: ${piece1.color.label}${piece1.rank.label} vs ${piece2.color.label}${piece2.rank.label} （$colorSource）');

    // 9. 播报文本
    final bool isTextFallback = colorSource == '文字色';
    String announceText;
    if (rp1.rank != Rank.unknown && rp2.rank != Rank.unknown) {
      announceText = isTextFallback
          ? '${piece1.color.label}字体${piece1.rank.label} 对 ${piece2.color.label}字体${piece2.rank.label}'
          : '${piece1.color.label}${piece1.rank.label} 对 ${piece2.color.label}${piece2.rank.label}';
    } else if (debugMode) {
      announceText = '识别 ${rp1.text} 对 ${rp2.text}';
    } else {
      announceText = isTextFallback
          ? '${piece1.color.label}字体${piece1.rank.label} 对 ${piece2.color.label}字体${piece2.rank.label}'
          : '${piece1.color.label}${piece1.rank.label} 对 ${piece2.color.label}${piece2.rank.label}';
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
