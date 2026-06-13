import 'dart:math';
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

  /// Gamma 校正，适用于闪光灯下低对比度场景。
  ///
  /// [gamma] < 1 时暗化中间调，让亮部（文字）和暗部（背景/文字阴影）的对比更分明。
  /// 对于"黄色文字在绿色背景"这种闪光灯下对比度极低的场景，gamma=0.4~0.5 效果较好。
  ///
  /// 与 enhanceContrast 的区别：
  ///   - enhanceContrast 以 128 为界拉伸，亮者更亮暗者更暗
  ///   - gamma 校正做的是非线性映射，对中间调影响更大
  ///   - 两者组合可能会过度拉伸导致信息丢失，所以 gamma 管线不叠加 contrast
  static Uint8List gammaCorrect(Uint8List rgbaBytes, {double gamma = 0.4}) {
    final result = Uint8List(rgbaBytes.length);
    // 预计算 gamma 查找表（0-255 → 0-255）
    // gamma curve: output = 255 * (input/255)^(1/gamma)
    // gamma < 1 时暗化中间调，让文字更突出
    final lut = Uint8List(256);
    for (int i = 0; i < 256; i++) {
      lut[i] = (255.0 * pow(i / 255.0, 1.0 / gamma)).round().clamp(0, 255);
    }

    for (int i = 0; i < rgbaBytes.length; i += 4) {
      if (i + 3 >= rgbaBytes.length) break;
      result[i] = lut[rgbaBytes[i]];
      result[i + 1] = lut[rgbaBytes[i + 1]];
      result[i + 2] = lut[rgbaBytes[i + 2]];
      result[i + 3] = rgbaBytes[i + 3];
    }
    return result;
  }

  /// 完整预处理管线：先增强对比度，再锐化
  static Uint8List fullPreprocess(Uint8List rgbaBytes, int width, int height) {
    final enhanced = enhanceContrast(rgbaBytes, contrast: 1.8);
    return sharpen(enhanced, width, height);
  }

  /// 红通道提取：将 R 通道复制到 G 和 B，生成红通道灰度图。
  ///
  /// 原理：对于"黄字绿底"和"绿字黄底"这两种棋子，
  /// R 通道的文字和背景亮度差异远大于原始 RGB：
  ///   - 黄色（含黄字/黄底）: R 很高（~200），G 中等（~180），B 很低（~50）
  ///   - 绿色（含绿字/绿底）: R 很低（~50-80），G 高（~160），B 低（~60）
  /// → 红通道下：黄色 ~200 雪亮，绿色 ~50-80 深灰，对比度高达 150 级（59%）vs 原始 20-40 级（8-15%）
  ///
  /// 适用于：黄色/红色文字 vs 绿色/蓝色背景的棋子
  static Uint8List extractRedChannel(Uint8List rgbaBytes) {
    final result = Uint8List(rgbaBytes.length);
    for (int i = 0; i < rgbaBytes.length; i += 4) {
      if (i + 3 >= rgbaBytes.length) break;
      final r = rgbaBytes[i];
      // R=G=B=R  → 红通道灰度
      result[i] = r;
      result[i + 1] = r;
      result[i + 2] = r;
      result[i + 3] = rgbaBytes[i + 3];
    }
    return result;
  }

  /// Gamma 校正管线：先做 gamma 校正，再锐化
  /// 用于闪光灯下低对比度场景（如黄色文字在绿色背景上）
  static Uint8List fullPreprocessGamma(Uint8List rgbaBytes, int width, int height, {double gamma = 0.4}) {
    final corrected = gammaCorrect(rgbaBytes, gamma: gamma);
    return sharpen(corrected, width, height);
  }

  /// 红通道提取管线：红通道提取 + 锐化
  /// 对黄/绿配色的棋子效果极佳
  static Uint8List fullPreprocessRed(Uint8List rgbaBytes, int width, int height) {
    final redOnly = extractRedChannel(rgbaBytes);
    return sharpen(redOnly, width, height);
  }

  // === 内部 ===

  static int _adjustPixel(int value, double midpoint, double contrast) {
    final adjusted = (value - midpoint) * contrast + midpoint;
    return adjusted.round().clamp(0, 255);
  }
}
