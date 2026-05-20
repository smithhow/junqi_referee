import 'dart:typed_data';
import 'package:flutter/foundation.dart';

/// 图像预处理工具，用于提升 OCR 识别准确率。
///
/// 军棋棋子上的字通常是红色/黑色，背景偏浅色木纹。
/// ML Kit 对手写/雕刻风格的中文汉字识别不稳定，
/// 预处理（对比度增强 + 锐化）能让文字更清晰，减少误识别。
class ImageProcessor {
  /// 对比度增强
  ///
  /// 以 128 为中心拉伸像素值，使亮者更亮暗者更暗。
  /// [contrast] 系数 > 1 增强对比度（默认 1.8）。
  static Uint8List enhanceContrast(Uint8List rgbaBytes, {double contrast = 1.8}) {
    final result = Uint8List(rgbaBytes.length);
    const midpoint = 128.0;

    for (int i = 0; i < rgbaBytes.length; i += 4) {
      if (i + 3 >= rgbaBytes.length) break;

      result[i] = _adjustPixel(rgbaBytes[i], midpoint, contrast);
      result[i + 1] = _adjustPixel(rgbaBytes[i + 1], midpoint, contrast);
      result[i + 2] = _adjustPixel(rgbaBytes[i + 2], midpoint, contrast);
      result[i + 3] = rgbaBytes[i + 3];
    }

    return result;
  }

  /// 3x3 拉普拉斯锐化，让文字边缘更清晰
  static Uint8List sharpen(Uint8List rgbaBytes, int width, int height) {
    final result = Uint8List.fromList(rgbaBytes);

    for (int y = 1; y < height - 1; y++) {
      for (int x = 1; x < width - 1; x++) {
        final idx = (y * width + x) * 4;

        // Laplacian kernel: [[0,-1,0], [-1,5,-1], [0,-1,0]]
        final top = ((y - 1) * width + x) * 4;
        final bottom = ((y + 1) * width + x) * 4;
        final left = (y * width + (x - 1)) * 4;
        final right = (y * width + (x + 1)) * 4;

        for (int c = 0; c < 3; c++) {
          final current = rgbaBytes[idx + c];
          final t = rgbaBytes[top + c];
          final b = rgbaBytes[bottom + c];
          final l = rgbaBytes[left + c];
          final r = rgbaBytes[right + c];

          result[idx + c] = (current * 5 - t - b - l - r)
              .round()
              .clamp(0, 255);
        }
        result[idx + 3] = rgbaBytes[idx + 3];
      }
    }

    return result;
  }

  /// 完整预处理管线：先增强对比度，再锐化
  static Uint8List fullPreprocess(Uint8List rgbaBytes, int width, int height) {
    final enhanced = enhanceContrast(rgbaBytes, contrast: 1.8);
    return sharpen(enhanced, width, height);
  }

  // === 内部 ===

  static int _adjustPixel(int value, double midpoint, double contrast) {
    final adjusted = (value - midpoint) * contrast + midpoint;
    return adjusted.round().clamp(0, 255);
  }
}
