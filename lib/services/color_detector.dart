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

  const PieceColorAnalysis({
    required this.textColor,
    required this.bgColor,
  });

  /// 有效颜色（优先用底色，因为底色通常是区分阵营的特征）
  ///
  /// 规则：
  /// 1. 如果底色和文字色都检测到且不同 → 用底色（底色比文字色更可靠）
  /// 2. 如果底色已知 → 用底色
  /// 3. 否则 fallback 到文字色
  PieceColor get sideColor {
    if (bgColor != PieceColor.unknown && textColor != PieceColor.unknown && bgColor != textColor) {
      return bgColor; // 背景和字体颜色都不一样 → 以背景色命名
    }
    if (bgColor != PieceColor.unknown) return bgColor;
    if (textColor != PieceColor.unknown) return textColor;
    return PieceColor.unknown;
  }

  bool get isValid => textColor != PieceColor.unknown || bgColor != PieceColor.unknown;

  String get debugString => '文字色=$textColor, 底色=$bgColor';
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
      for (int py = ty; py < ty + th; py += 2) {
        for (int px = tx; px < tx + tw; px += 2) {
          final idx = (py * width + px) * 4;
          if (idx + 3 >= buffer.length) continue;

          final r = buffer[idx];
          final g = buffer[idx + 1];
          final b = buffer[idx + 2];
          final brightness = (r + g + b) / 3;

          // 文字像素：较暗（墨色/彩色字体）或高饱和度
          // 阈值从90放宽到110，避免因闪灯光线导致文字像素过少（如细体字+强光）
          if (brightness < 110) {
            textPixels.add(HSVColor.fromRgb(r, g, b));
          } else if (brightness < 160) {
            // 中等亮度区域：高饱和度的可能是彩色字体
            final hsv = HSVColor.fromRgb(r, g, b);
            if (hsv.s > 0.35) {
              textPixels.add(hsv);
            }
          }
        }
      }

      // ========== 2. 棋子底色区域（文字区域展开2.5倍） ==========
      final cx = textRegion.center.dx;
      final cy = textRegion.center.dy;
      // 注意：clamp(lower, upper) 要求 lower <= upper。当 OCR 返回超宽区域
      // （如两个短边相接的棋子被识别为一个文本块）时，textRegion.width * 1.5
      // 可能超过 width * 0.8。此时用 width * 0.8 作为展开上限。
      final maxW = width * 0.8;
      final minW = textRegion.width * 1.5;
      final expandW = (textRegion.width * 2.5)
          .clamp(minW <= maxW ? minW : 0.0, maxW);
      final maxH = height * 0.8;
      final minH = textRegion.height * 1.5;
      final expandH = (textRegion.height * 3.0)
          .clamp(minH <= maxH ? minH : 0.0, maxH);

      final bx = (cx - expandW / 2).clamp(0, width - 1).toInt();
      final by = (cy - expandH / 2).clamp(0, height - 1).toInt();
      final bw = expandW.clamp(1, width - bx).toInt();
      final bh = expandH.clamp(1, height - by).toInt();

      final bgPixels = <HSVColor>[];
      for (int py = by; py < by + bh; py += 2) {
        for (int px = bx; px < bx + bw; px += 2) {
          final idx = (py * width + px) * 4;
          if (idx + 3 >= buffer.length) continue;

          final r = buffer[idx];
          final g = buffer[idx + 1];
          final b = buffer[idx + 2];
          final brightness = (r + g + b) / 3;
          final hsv = HSVColor.fromRgb(r, g, b);

          // 底色像素：高亮度、低饱和度的像素（排除深色文字和噪点）
          if (brightness > 140 && hsv.s < 0.25) {
            bgPixels.add(hsv);
          }
        }
      }

      debugPrint('ColorDetector: textPixels=${textPixels.length}, bgPixels=${bgPixels.length}');

      // ========== 3. 分类 ==========
      // 文字颜色：如果像素太少，可能采集到全背景，用展开区域结果补充
      PieceColor textColor = textPixels.length > 10
          ? _classifyColors(textPixels)
          : PieceColor.unknown;

      // 如果文字区域太暗/太少像素，尝试从展开区域中采样深色像素
      if (textColor == PieceColor.unknown) {
        final darkPixels = <HSVColor>[];
        for (int py = by; py < by + bh; py += 2) {
          for (int px = bx; px < bx + bw; px += 2) {
            final idx = (py * width + px) * 4;
            if (idx + 3 >= buffer.length) continue;
            final r = buffer[idx];
            final g = buffer[idx + 1];
            final b = buffer[idx + 2];
            final brightness = (r + g + b) / 3;
            if (brightness < 80) {
              darkPixels.add(HSVColor.fromRgb(r, g, b));
            }
          }
        }
        if (darkPixels.length > 5) {
          textColor = _classifyColors(darkPixels);
          debugPrint('ColorDetector: text from expanded region: ${darkPixels.length} pixels → $textColor');
        }
      }

      final bgColor = bgPixels.length > 10
          ? _classifyColors(bgPixels)
          : PieceColor.unknown;

      debugPrint('ColorDetector: result text=$textColor, bg=$bgColor');
      return PieceColorAnalysis(textColor: textColor, bgColor: bgColor);
    } catch (e, st) {
      debugPrint('ColorDetector.analyzeColor error: $e\n$st');
      return const PieceColorAnalysis(textColor: PieceColor.unknown, bgColor: PieceColor.unknown);
    }
  }

  /// 分类一组HSV颜色样本。支持颜色：红、蓝、绿、黄、黑、白。
  PieceColor _classifyColors(List<HSVColor> colors) {
    if (colors.isEmpty) return PieceColor.unknown;

    int red = 0, blue = 0, green = 0, yellow = 0, black = 0, white = 0;

    for (final hsv in colors) {
      final h = hsv.h;
      final s = hsv.s;
      final v = hsv.v;

      // 黑色：很低的明度
      if (v < 0.30) {
        black++;
        continue;
      }

      // 深灰色算黑色
      if (v < 0.50 && s < 0.15) {
        black++;
        continue;
      }

      // 白色：高明度 + 低饱和度
      if (s < 0.08 && v > 0.80) {
        white++;
        continue;
      }

      // 浅灰色跳过（可能是噪点或过渡区域）
      if (s < 0.10) continue;

      // 偏暗的像素不能再分类为彩色，防止闪关灯下暖色调背景误判为黄色
      if (v < 0.55) continue;

      // 按色相分类
      if ((h >= 340 || h < 25) || (h >= 320 && s > 0.35)) {
        red++;
      } else if (h >= 190 && h < 270) {
        blue++;
      } else if (h >= 80 && h < 160) {
        green++;
      } else if (h >= 30 && h < 80) {
        yellow++;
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

    // 得票率超过30%才认定
    if (totalVotes > 0 && maxVotes > totalVotes * 0.3) {
      return best;
    }
    return PieceColor.unknown;
  }
}

/// Simple HSV color representation
class HSVColor {
  final double h; // 0-360
  final double s; // 0-1
  final double v; // 0-1

  HSVColor._({required this.h, required this.s, required this.v});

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

    return HSVColor._(h: h, s: s, v: v);
  }
}
