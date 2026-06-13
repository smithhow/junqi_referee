import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import '../models/piece_color.dart';

/// 颜色分析结果：同时包含文字颜色和棋子底色
class PieceColorAnalysis {
  /// 文字颜色（红字/黑字/蓝字等）
  final PieceColor textColor;

  /// 棋子底色（木纹/白底/蓝底/绿底等）
  final PieceColor bgColor;

  /// 底色像素的投票分布（各色得票数），用于区分白底棋子（受闪光灯影响呈黄色）和真正的黄底棋子
  final Map<PieceColor, int>? bgVotes;

  /// OCR 文字区域内反光像素占比（0~1）。
  /// 反光定义：v > 0.85 && s < 0.15。
  /// 值越高说明文字区域被反光污染越严重，颜色分析越不可信。
  final double glareRatio;

  const PieceColorAnalysis({
    required this.textColor,
    required this.bgColor,
    this.bgVotes,
    this.glareRatio = 0.0,
  });

  /// 用于阵营命名的颜色
  ///
  /// 规则（优先级从高到低）：
  /// 1. 底色可靠（非黄/非未知）→ 用底色
  /// 2. 底色为黄色 → 检查底色投票分布
  ///    a. 白票>黄票 → 暖光伪影（白底受闪光灯影响呈黄色）
  ///       - 配合蓝/绿文字 → 蓝/绿方
  ///       - 配合红文字 → 白方
  ///    b. 否则 → 保留黄色（真黄底或无法判断）
  /// 3. Fallback 到底色 → 文字色 → 未知
  PieceColor get sideColor {
    // 1. 底色可靠（非黄/非未知）→ 用底色
    if (bgColor != PieceColor.unknown && bgColor != PieceColor.yellow) {
      return bgColor;
    }

    // 2. 底色为黄色 → 用投票分布判断是暖光伪影还是真黄底
    if (bgColor == PieceColor.yellow && textColor != PieceColor.unknown) {
      final whiteVotes = bgVotes?[PieceColor.white] ?? 0;
      final yellowVotes = bgVotes?[PieceColor.yellow] ?? 0;
      final bool isWarmArtifact = whiteVotes > yellowVotes && whiteVotes > 0;

      if (isWarmArtifact) {
        // 暖光伪影被确认：用文字色推断阵营
        if (textColor == PieceColor.blue || textColor == PieceColor.green) {
          return textColor;
        }
        if (textColor == PieceColor.red) {
          return PieceColor.white;
        }
      }

      // 3. 真正黄底棋子（或无法判断），保留黄色
      return PieceColor.yellow;
    }

    // 4. Fallback
    if (bgColor != PieceColor.unknown) return bgColor;
    if (textColor != PieceColor.unknown) return textColor;
    return PieceColor.unknown;
  }

  /// 当底色为黄色、文字色为阵营色（红/蓝/绿）且无法确认是暖光伪影时，
  /// sideColor 不确定（无法区分"白底+闪光伪影"和"真黄底"）。
  ///
  /// 此时命名应降级使用 textColor（如"红色字体师长"），
  /// 而非猜测白底或保留黄色，以确保通用性不受特定棋具配色影响。
  bool get isSideColorUncertain {
    if (bgColor != PieceColor.yellow) return false;
    if (textColor == PieceColor.unknown ||
        textColor == PieceColor.white ||
        textColor == PieceColor.black ||
        textColor == PieceColor.yellow) {
      return false;
    }

    // 如果有投票数据，用投票结果判断：
    final whiteVotes = bgVotes?[PieceColor.white] ?? 0;
    final yellowVotes = bgVotes?[PieceColor.yellow] ?? 0;
    if (whiteVotes > 0 || yellowVotes > 0) {
      // 白票>黄票 → 暖光伪影已被确认，sideColor 已有正确结果
      if (whiteVotes > yellowVotes) return false;
      // 黄票>=白票 → 黄底已被投票确认（真黄底），sideColor 可靠
      if (yellowVotes >= whiteVotes) return false;
    }

    // 无投票数据 → 保守策略：不确定（降级用文字色）
    return true;
  }

  bool get isValid => textColor != PieceColor.unknown || bgColor != PieceColor.unknown;

  String get debugString {
    String s = '文字色=$textColor, 底色=$bgColor';
    if (glareRatio > 0) {
      s += ' glare=${(glareRatio * 100).toStringAsFixed(0)}%';
    }
    if (bgVotes != null && bgVotes!.isNotEmpty) {
      s += ' bg投票={';
      final parts = <String>[];
      for (final entry in bgVotes!.entries) {
        if (entry.value > 0) {
          parts.add('${entry.key.label}=${entry.value}');
        }
      }
      s += parts.join(',');
      s += '}';
    }
    return s;
  }
}

/// 颜色分类投票结果
class _ColorVoteResult {
  final PieceColor winner;
  final Map<PieceColor, int> votes;

  const _ColorVoteResult({required this.winner, required this.votes});
}

/// 检测棋子颜色。
///
/// 军棋棋子有两种常见设计：
/// 1. 底色相同（如木纹），字体颜色不同（红 vs 蓝/黑）→ 靠字体颜色区分
/// 2. 字体颜色相同（如红字），底色不同（白底 vs 蓝底）→ 靠底色区分
///
/// 策略：同时分析文字区域和展开区域，分别提取文字色和底色。
class ColorDetector {
  /// 分析棋子颜色。
  /// [imagePath] - 完整图像路径
  /// [textRegion] - OCR识别出的文字区域
  /// 返回文字颜色和底色分析结果。
  Future<PieceColorAnalysis> analyzeColor(
    String imagePath,
    Rect textRegion,
  ) async {
    debugPrint('ColorDetector: analyzing $imagePath at $textRegion');
    try {
      final file = File(imagePath);
      if (!await file.exists()) {
        debugPrint('ColorDetector: file not exists: $imagePath');
        return const PieceColorAnalysis(textColor: PieceColor.unknown, bgColor: PieceColor.unknown);
      }

      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;

      final byteData = await image.toByteData(
        format: ImageByteFormat.rawRgba,
      );
      if (byteData == null) {
        debugPrint('ColorDetector: byteData is null');
        return const PieceColorAnalysis(textColor: PieceColor.unknown, bgColor: PieceColor.unknown);
      }

      final buffer = byteData.buffer.asUint8List();
      final width = image.width;
      final height = image.height;

      // ========== 1. 文字区域（OCR识别的精确区域） ==========
      final tx = textRegion.left.clamp(0, width - 1).toInt();
      final ty = textRegion.top.clamp(0, height - 1).toInt();
      final tw = textRegion.width.clamp(1, width - tx).toInt();
      final th = textRegion.height.clamp(1, height - ty).toInt();

      final textPixels = <HSVColor>[];
      final bgPixels = <HSVColor>[];
      int glarePixelCount = 0;
      int textRegionPixelCount = 0;

      // ========== 1a. 文字区域 → 采集文字像素 ==========
      // 只采集文字像素，不再从文字区域内采集底色。
      // 底色改用"内边环采样"（见步骤 1b），彻底避免彩色字体漏入底色投票。
      //
      // 采集策略（三层递进）：
      // 1. 亮度 < 110：传统暗墨水（黑字、深蓝字等）
      // 2. 亮度 110-180 + 饱和度 > 0.20：闪光灯下的彩色字体（绿/红/蓝/黄）
      //    绿色字体在闪光灯下饱和度可降到 0.2-0.4，亮度升至 120-180，
      //    0.45 的旧阈值会漏掉它们。
      // 3. 只有过曝（亮度 > 180 + 低饱和度）和纯白点才会被跳过。
      //
      // 同时统计反光像素数，用于评估颜色分析可信度。
      for (int py = ty; py < ty + th; py += 2) {
        for (int px = tx; px < tx + tw; px += 2) {
          final idx = (py * width + px) * 4;
          if (idx + 3 >= buffer.length) continue;

          final r = buffer[idx];
          final g = buffer[idx + 1];
          final b = buffer[idx + 2];
          final brightness = (r + g + b) / 3;
          final hsv = HSVColor.fromRgb(r, g, b);
          textRegionPixelCount++;

          // 反光像素计数（v > 0.85 && s < 0.15 = 白色镜面反射光斑）
          if (hsv.v > 0.85 && hsv.s < 0.15) {
            glarePixelCount++;
            continue; // 不进入文字像素池
          }

          // 跳过过曝/纯白
          if (hsv.v > 0.92) continue;
          if (brightness > 220 && hsv.s < 0.10) continue;

          // 文字像素采集
          if (brightness < 110) {
            // 暗像素：传统墨水/深色字体
            textPixels.add(hsv);
          } else if (brightness < 180 && hsv.s > 0.20) {
            // 中等亮度 + 可见色相：闪光灯下漂白的彩色字体
            // 绿色字体在闪光灯下饱和度可降到 0.2-0.4
            textPixels.add(hsv);
          }
        }
      }
      final double glareRatio = textRegionPixelCount > 0
          ? glarePixelCount / textRegionPixelCount
          : 0.0;

      // ========== 1b. 底色采样：OCR框四角（棋子表面）+ 外边环（后备） ==========
      //
      // 四角采样：从 OCR 框的四个角落各取 16x16 区域。
      // 优势：四角在棋子表面（非桌面）、远离文字区域、远离闪光热点。
      // 实测说明：外环采样在亮桌面场景下实际采到的是桌面颜色（暖黄色），
      // 而非棋子底色，导致绿底棋子被误判为黄色。四角采样保证采到棋子表面。
      //
      // 外边环（后备）：仅当四角像素不足时启用。
      // 四角采样使用 40x40 区域（原16px），更大区域更抗 OCR 框位置抖动。
      // 40px 在 2x stride 下每角约 400 像素，4角共1600+，足以抵抗局部反光干扰。
      const double cornerSize = 40.0;
      final double txD = tx.toDouble();
      final double tyD = ty.toDouble();
      final double twD = tw.toDouble();
      final double thD = th.toDouble();
      // 四角区域：top-left, top-right, bottom-left, bottom-right
      final corners = [
        Rect.fromLTWH(txD, tyD, cornerSize, cornerSize),
        Rect.fromLTWH(txD + twD - cornerSize, tyD, cornerSize, cornerSize),
        Rect.fromLTWH(txD, tyD + thD - cornerSize, cornerSize, cornerSize),
        Rect.fromLTWH(txD + twD - cornerSize, tyD + thD - cornerSize, cornerSize, cornerSize),
      ];

      // 按角分别采集（用于后续独立投票 + 多数决）
      final cornerPixelLists = <List<HSVColor>>[
        <HSVColor>[],
        <HSVColor>[],
        <HSVColor>[],
        <HSVColor>[],
      ];

      for (int ci = 0; ci < corners.length; ci++) {
        final corner = corners[ci];
        final cx = corner.left.toInt();
        final cy = corner.top.toInt();
        final cw = corner.width.toInt();
        final ch = corner.height.toInt();
        final thisCorner = cornerPixelLists[ci];
        for (int py = cy; py < cy + ch; py += 2) {
          for (int px = cx; px < cx + cw; px += 2) {
            if (px < 0 || px >= width || py < 0 || py >= height) continue;
            final idx = (py * width + px) * 4;
            if (idx + 3 >= buffer.length) continue;

            final r = buffer[idx];
            final g = buffer[idx + 1];
            final b = buffer[idx + 2];
            final brightness = (r + g + b) / 3;
            final hsv = HSVColor.fromRgb(r, g, b);

            // 排除过暗像素（阴影/文字残影）
            if (brightness < 70) continue;
            // 排除反光/过曝（闪光灯光斑）
            if (hsv.v > 0.90 && hsv.s < 0.15) continue;
            if (hsv.v > 0.92) continue;
            // 排除极高亮度+极低饱和度（纯白）
            if (brightness > 220 && hsv.s < 0.10) continue;

            thisCorner.add(hsv);
            bgPixels.add(hsv);
          }
        }
        debugPrint('ColorDetector: corner[$ci] pixels=${thisCorner.length}');
      }

      debugPrint('ColorDetector: corner bgPixels=${bgPixels.length}');

      // 四角像素不足时，用外边环补充
      if (bgPixels.length < 20) {
        const int outerPadding = 6;
        final outerLeft = (tx - outerPadding).clamp(0, width - 1);
        final outerTop = (ty - outerPadding).clamp(0, height - 1);
        final outerRight = (tx + tw + outerPadding).clamp(0, width - 1);
        final outerBottom = (ty + th + outerPadding).clamp(0, height - 1);

        for (int py = outerTop; py < outerBottom; py += 2) {
          for (int px = outerLeft; px < outerRight; px += 2) {
            if (px >= tx && px < tx + tw && py >= ty && py < ty + th) {
              continue;
            }
            final idx = (py * width + px) * 4;
            if (idx + 3 >= buffer.length) continue;

            final r = buffer[idx];
            final g = buffer[idx + 1];
            final b = buffer[idx + 2];
            final brightness = (r + g + b) / 3;
            final hsv = HSVColor.fromRgb(r, g, b);

            if (brightness < 70) continue;
            if (hsv.v > 0.90 && hsv.s < 0.15) continue;
            if (hsv.v > 0.92) continue;
            if (brightness > 220 && hsv.s < 0.10) continue;

            bgPixels.add(hsv);
          }
        }
        debugPrint('ColorDetector: corners insufficient (${bgPixels.length} before), '
            'supplemented with outer ring');
      }

      // ========== 2. 底色补充（后备展开区域） ==========
      // 边环采样为底色主策略。如果边环像素仍不足（< 10），
      // 用1.3x展开区域补充。展开倍率从1.8x降低到1.3x：
      // 即使后备也要尽量减少桌面污染。
      final cx = textRegion.center.dx;
      final cy = textRegion.center.dy;
      final maxW = width * 0.8;
      final minW = textRegion.width * 1.0;
      final expandW = (textRegion.width * 1.3)
          .clamp(minW <= maxW ? minW : 0.0, maxW);
      final maxH = height * 0.8;
      final minH = textRegion.height * 1.0;
      final expandH = (textRegion.height * 1.3)
          .clamp(minH <= maxH ? minH : 0.0, maxH);

      final bx = (cx - expandW / 2).clamp(0, width - 1).toInt();
      final by = (cy - expandH / 2).clamp(0, height - 1).toInt();
      final bw = expandW.clamp(1, width - bx).toInt();
      final bh = expandH.clamp(1, height - by).toInt();

      if (bgPixels.length < 10) {
        debugPrint('ColorDetector: ring bgPixels only ${bgPixels.length}, falling back to expansion (1.3x)');

        for (int py = by; py < by + bh; py += 2) {
          for (int px = bx; px < bx + bw; px += 2) {
            final idx = (py * width + px) * 4;
            if (idx + 3 >= buffer.length) continue;

            final r = buffer[idx];
            final g = buffer[idx + 1];
            final b = buffer[idx + 2];
            final brightness = (r + g + b) / 3;
            final hsv = HSVColor.fromRgb(r, g, b);

            if (brightness < 95) continue;
            if (hsv.v > 0.90 && hsv.s < 0.15) continue;
            if (hsv.v > 0.92) continue;
            if (brightness > 220 && hsv.s < 0.10) continue;
            bgPixels.add(hsv);
          }
        }
        debugPrint('ColorDetector: after expansion fallback, bgPixels=${bgPixels.length}');
      }

      debugPrint('ColorDetector: textPixels=${textPixels.length}, bgPixels=${bgPixels.length}');

      // ========== 3. 分类 ==========
      // 文字颜色：如果像素太少，可能采集到全背景，用展开区域结果补充
      PieceColor textColor;
      if (textPixels.length > 10) {
        final textResult = _classifyColors(textPixels);
        textColor = textResult.winner;
      } else {
        textColor = PieceColor.unknown;
      }

      // ---- 文字色/底色污染检查 ----
      // 如果文字色和底色相同（且底色不是黑白灰），说明文字区域内
      // 采集到的像素实际上是底色泄漏，而非真正的字体颜色。
      // 降级为 unknown，触发后备检测重新采样。
      if (textColor != PieceColor.unknown) {
        final bgTemp = bgPixels.length > 10
            ? _classifyColors(bgPixels).winner
            : PieceColor.unknown;
        if (bgTemp != PieceColor.unknown &&
            bgTemp != PieceColor.white &&
            bgTemp != PieceColor.black &&
            textColor == bgTemp) {
          debugPrint('ColorDetector: textColor($textColor) == bgColor, '
              'likely contaminated → fallback');
          textColor = PieceColor.unknown;
        }
      }

      // 如果文字色未被确定（含被污染降级的情况），
      // 聚焦 OCR 文字框内搜索暗而有色相的像素（真正的墨水）
      if (textColor == PieceColor.unknown) {
        final darkPixels = <HSVColor>[];
        for (int py = ty; py < ty + th; py += 2) {
          for (int px = tx; px < tx + tw; px += 2) {
            final idx = (py * width + px) * 4;
            if (idx + 3 >= buffer.length) continue;
            final r = buffer[idx];
            final g = buffer[idx + 1];
            final b = buffer[idx + 2];
            final brightness = (r + g + b) / 3;
            // 暗像素 + 可见色相 → 真正的墨水（跳过底色阴影噪音）
            if (brightness < 100) {
              darkPixels.add(HSVColor.fromRgb(r, g, b));
            }
          }
        }
        if (darkPixels.length > 5) {
          final textResult = _classifyColors(darkPixels);
          textColor = textResult.winner;
          debugPrint('ColorDetector: text fallback from OCR box: '
              '${darkPixels.length} pixels → $textColor');
        }
      }

      // ---- 底色分类：每角独立投票 + 多数决 ----
      // 4角分别分类取胜出者，3+一致才用。避免了单个角采样到
      // 反光/桌面/阴影时拉偏整体投票的问题。
      // 当4角采样不足时（后备展开路径），回退到传统总投票。
      final PieceColor bgWinner;
      final Map<PieceColor, int> bgVotesMap;
      if (bgPixels.length > 10) {
        // 判断是否由4角提供的数据（角均>10像素）
        final cornerOk = cornerPixelLists.every((l) => l.length >= 10);
        if (cornerOk) {
          // 每角独立分类
          final cornerWinners = cornerPixelLists
              .map((l) => _classifyColors(l).winner)
              .toList();
          // 各色在几角获胜
          final count = <PieceColor, int>{};
          for (final w in cornerWinners) {
            count[w] = (count[w] ?? 0) + 1;
          }
          final bestEntry = count.entries.fold<MapEntry<PieceColor, int>?>(
            null,
            (best, e) => best == null || e.value > best.value ? e : best,
          );
          // 3+角一致 → 采纳；2-2平局 → 回退总投票
          if (bestEntry != null && bestEntry.value >= 3) {
            bgWinner = bestEntry.key;
          } else {
            bgWinner = _classifyColors(bgPixels).winner;
          }
          final combined = _classifyColors(bgPixels);
          bgVotesMap = combined.votes;
          debugPrint('ColorDetector: cornerWinners=$cornerWinners → '
              'consensus=$bgWinner (全局投票=${combined.winner})');
        } else {
          // 后备路径：外环/展开区域，不走角独立投票
          final combined = _classifyColors(bgPixels);
          bgWinner = combined.winner;
          bgVotesMap = combined.votes;
        }
      } else {
        bgWinner = PieceColor.unknown;
        bgVotesMap = const {};
      }

      debugPrint('ColorDetector: result text=$textColor, bg=$bgWinner '
          'glare=${(glareRatio * 100).toStringAsFixed(0)}%');
      return PieceColorAnalysis(
        textColor: textColor,
        bgColor: bgWinner,
        bgVotes: bgVotesMap,
        glareRatio: glareRatio,
      );
    } catch (e, st) {
      debugPrint('ColorDetector.analyzeColor error: $e\n$st');
      return const PieceColorAnalysis(textColor: PieceColor.unknown, bgColor: PieceColor.unknown);
    }
  }

  /// 分类一组HSV颜色样本。支持颜色：红、蓝、绿、黄、黑、白。
  /// 返回投票结果（含每色得票数）。
  ///
  /// 关键设计（修正）：
  /// - 之前用 `v < 0.30 → 黑色` 和 `v < 0.55 → 跳过` 两条硬规则。
  ///   这两条规则把所有深色墨水（绿、红、蓝）都过滤掉了，导致：
  ///   - 深绿墨水（v < 0.30）被错误归为黑色
  ///   - 中等亮度绿墨水（v 0.30-0.55）被直接跳过
  ///   结果：绿色文字几乎永远识别不出。
  /// - 新逻辑：只要像素有明确色相（s ≥ 0.12）+ 落在色相分类区间，就按色相分类。
  ///   只有"低饱和度 + 任意亮度"的像素才算黑色/灰色/白色噪点。
  /// - 红/蓝墨水在常规光照下 v 较高（> 0.5），原本就走通了色相分支，行为不变。
  _ColorVoteResult _classifyColors(List<HSVColor> colors) {
    if (colors.isEmpty) {
      return _ColorVoteResult(
        winner: PieceColor.unknown,
        votes: const {},
      );
    }

    int red = 0, blue = 0, green = 0, yellow = 0, black = 0, white = 0;

    for (final hsv in colors) {
      final h = hsv.h;
      final s = hsv.s;
      final v = hsv.v;
      final r = hsv.r;
      final g = hsv.g;
      final b = hsv.b;

      // ===== 反光/过曝像素过滤 =====
      // 闪光灯在棋子釉面形成镜面反射，产生极高亮度+极低饱和度的白色光斑。
      // 这些像素不包含有效颜色信息，必须排除，否则会严重拉偏投票结果。
      // 条件：亮度 > 85% 且 饱和度 < 15% → 白亮反光点
      if (v > 0.85 && s < 0.15) continue;
      // 条件：亮度 > 92% → 任何接近纯白的过曝像素都跳过
      if (v > 0.92) continue;

      // ===== 极低明度 + 低饱和度 → 真正的黑色 =====
      // 暗墨水（绿/红/蓝）通常 v 较低但 s 较高，应按色相分类。
      // 只有"低亮度 + 低饱和度"的像素才是真正的黑色/深灰。
      if (v < 0.20 && s < 0.25) {
        black++;
        continue;
      }

      // ===== 白色：高明度 + 低饱和度 =====
      if (v > 0.80 && s < 0.12) {
        white++;
        continue;
      }

      // ===== 低饱和度噪点/浅灰 → 跳过 =====
      // 过滤掉反光、噪点、过渡区域等无色彩信息的像素
      if (s < 0.12) continue;

      // ===== 彩色分类（按色相，不再用 v 阈值跳过） =====
      // 关键改动：移除"v < 0.55 → 跳过"规则
      // 暗色墨水（v 在 0.2-0.55 之间）只要色相鲜明就应被识别

      if ((h >= 340 || h < 15) || (h >= 320 && s > 0.35)) {
        // 红色：收紧边界到 h<15（原 h<25），避免闪光灯下黄色底色色相
        // 漂移被误判为红色。实测黄色底色在闪光灯下部分像素色相降至 15-25，
        // 这些像素应归为黄色而非红色。
        red++;
      } else if (h >= 190 && h < 270) {
        // 蓝色
        blue++;
      } else if (h >= 55 && h < 160) {
        // 绿色：色相下限从 60 放宽到 55，捕捉闪光灯下色相漂移的绿底
        // 棋子。实测黄色底色色相集中在 42-48，极少达到 55+，安全。
        green++;
      } else if (h >= 15 && h < 80) {
        // ===== 黄绿重叠区（色相漂移涵盖范围 = 15-80） =====
        // 闪光灯下两方面色相漂移：
        //   1. 绿色底色/文字 色相从 80-160 漂移到 25-80（黄色区间）
        //   2. 黄色底色 色相漂移到 15-25（暖黄/浅橙区间）
        //
        // 区分策略：在重叠区内用 RGB 通道比值分离"真黄"和"闪光漂绿的假黄"。
        // 闪光灯给所有通道等量加白，但绿色塑料的 G 通道天然高于 R。
        // 闪光后 R 赶上 G，但 R > G * 1.05 才说明是真黄（红显著高于绿）；
        // R ≤ G * 1.05 说明是闪光漂白的绿（R 虽接近 G 但未显著超越）。
        // G > B 要求：无论真黄漂绿，G 都应高于 B。
        if (g > b && r < g * 1.05) {
          green++;
        } else {
          yellow++;
        }
      }
    }

    final votes = <PieceColor, int>{
      PieceColor.red: red,
      PieceColor.blue: blue,
      PieceColor.green: green,
      PieceColor.yellow: yellow,
      PieceColor.black: black,
      PieceColor.white: white,
    };

    PieceColor best = PieceColor.unknown;
    int maxVotes = 0;
    int totalVotes = 0;

    for (final entry in votes.entries) {
      totalVotes += entry.value;
      if (entry.value > maxVotes) {
        maxVotes = entry.value;
        best = entry.key;
      }
    }

    // ---- 结构化调试日志：[ColorVote] ----
    if (totalVotes > 0) {
      double sumH = 0, sumS = 0, sumV = 0;
      double minH = 360, maxH = 0;
      for (final c in colors) {
        // 跳过被上面过滤规则跳过的像素（我们统计所有传入的样本）
        sumH += c.h; sumS += c.s; sumV += c.v;
        if (c.h < minH) minH = c.h;
        if (c.h > maxH) maxH = c.h;
      }
      final n = colors.length;
      debugPrint('[ColorVote] 样本=$n '
          '得票(红=$red 蓝=$blue 绿=$green 黄=$yellow 黑=$black 白=$white) '
          '胜出=${best.label} '
          'avgH=${(sumH/n).toStringAsFixed(1)} '
          'avgS=${(sumS/n).toStringAsFixed(3)} '
          'avgV=${(sumV/n).toStringAsFixed(3)} '
          '色相范围=${minH.toStringAsFixed(1)}~${maxH.toStringAsFixed(1)}');
    }

    // 得票率超过30%才认定
    if (totalVotes > 0 && maxVotes > totalVotes * 0.3) {
      return _ColorVoteResult(winner: best, votes: votes);
    }
    return _ColorVoteResult(winner: PieceColor.unknown, votes: votes);
  }
}

/// Simple HSV color representation with original RGB values retained.
///
/// 保留原始 RGB 是为了在 HSV 色相漂移时（如闪光灯下绿色→黄色），
/// 能用 RGB 通道比值做二次判别。
class HSVColor {
  final double h; // 0-360
  final double s; // 0-1
  final double v; // 0-1
  final int r; // 原始 R 0-255
  final int g; // 原始 G 0-255
  final int b; // 原始 B 0-255

  HSVColor._({
    required this.h,
    required this.s,
    required this.v,
    required this.r,
    required this.g,
    required this.b,
  });

  factory HSVColor.fromRgb(int r, int g, int b) {
    final double rd = r / 255.0;
    final double gd = g / 255.0;
    final double bd = b / 255.0;

    final double max = [rd, gd, bd].reduce((a, b) => a > b ? a : b);
    final double min = [rd, gd, bd].reduce((a, b) => a < b ? a : b);
    final double delta = max - min;

    // Hue
    double h = 0;
    if (delta > 0) {
      if (max == rd) {
        h = 60 * (((gd - bd) / delta) % 6);
      } else if (max == gd) {
        h = 60 * (((bd - rd) / delta) + 2);
      } else {
        h = 60 * ((rd - gd) / delta + 4);
      }
    }
    if (h < 0) h += 360;

    // Saturation
    final double s = max == 0 ? 0 : delta / max;

    // Value
    final double v = max;

    return HSVColor._(h: h, s: s, v: v, r: r, g: g, b: b);
  }
}
