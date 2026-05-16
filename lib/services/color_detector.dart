import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import '../models/piece_color.dart';

/// Detects the color of text on a chess piece from an image region.
/// Uses HSV color space analysis on text pixels.
class ColorDetector {
  /// Analyze the dominant color of text in the given image region.
  /// [imagePath] - path to the full image file
  /// [textRegion] - bounding rectangle of the text (from OCR)
  Future<PieceColor> analyzeColor(
    String imagePath,
    Rect textRegion,
  ) async {
    debugPrint('ColorDetector: analyzing $imagePath at $textRegion');
    try {
      // 检查文件是否存在
      final file = File(imagePath);
      if (!await file.exists()) {
        debugPrint('ColorDetector: file not exists: $imagePath');
        return PieceColor.unknown;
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
        return PieceColor.unknown;
      }

      final buffer = byteData.buffer.asUint8List();
      final width = image.width;
      final height = image.height;

      // Clamp region to image bounds
      final x = (textRegion.left).clamp(0, width - 1).toInt();
      final y = (textRegion.top).clamp(0, height - 1).toInt();
      final rw = (textRegion.width).clamp(1, width - x).toInt();
      final rh = (textRegion.height).clamp(1, height - y).toInt();

      // Sample pixels from the text region
      final hsvColors = <HSVColor>[];
      final step = 2; // Sample every 2nd pixel for performance

      for (int py = y; py < y + rh; py += step) {
        for (int px = x; px < x + rw; px += step) {
          final idx = (py * width + px) * 4;
          if (idx + 3 >= buffer.length) continue;

          final r = buffer[idx];
          final g = buffer[idx + 1];
          final b = buffer[idx + 2];

          // Skip very light (white/background) and very dark pixels
          final brightness = (r + g + b) / 3;
          if (brightness > 230 || brightness < 20) continue;

          hsvColors.add(HSVColor.fromRgb(r, g, b));
        }
      }

      if (hsvColors.isEmpty) {
        debugPrint('ColorDetector: no valid pixels found');
        return PieceColor.unknown;
      }

      return _classifyColors(hsvColors);
    } catch (e, st) {
      debugPrint('ColorDetector.analyzeColor error: $e\n$st');
      return PieceColor.red; // 返回默认值避免崩溃
    }
  }

  /// Classify a list of HSV color samples into a PieceColor
  PieceColor _classifyColors(List<HSVColor> colors) {
    // Count votes for each color category
    int red = 0, blue = 0, green = 0, yellow = 0, black = 0, white = 0;

    for (final hsv in colors) {
      final h = hsv.h;
      final s = hsv.s;
      final v = hsv.v;

      // Black: very low value (dark) - 军棋红黑，黑色棋子
      if (v < 0.45) {
        black++;
        continue;
      }

      // White: 更严格的高亮度白色判断
      if (s < 0.05 && v > 0.9) {
        white++;
        continue;
      }

      // Skip very low saturation (gray-ish) - 降低阈值
      if (s < 0.08) continue;

      // Classify by hue - 红黑军棋，更宽松的红色范围
      if ((h >= 340 || h < 25) || (h >= 320 && s > 0.4)) {
        // 红色棋子（军棋通常是红色）
        red++;
      } else if (h >= 190 && h < 270) {
        // 蓝色棋子 - 扩大范围
        blue++;
      } else if (h >= 80 && h < 160) {
        green++;
      } else if (h >= 40 && h < 80) {
        yellow++;
      }
    }

    // Find the color with the most votes
    final votes = {
      PieceColor.red: red,
      PieceColor.blue: blue,
      PieceColor.green: green,
      PieceColor.yellow: yellow,
      PieceColor.black: black,
      PieceColor.white: white,
    };

    PieceColor best = PieceColor.unknown;
    int maxVotes = 0;

    for (final entry in votes.entries) {
      if (entry.value > maxVotes) {
        maxVotes = entry.value;
        best = entry.key;
      }
    }

    return maxVotes > 0 ? best : PieceColor.unknown;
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