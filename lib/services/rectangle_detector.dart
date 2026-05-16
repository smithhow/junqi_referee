import 'dart:math' as math;
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

/// 检测结果
class RectangleDetection {
  final List<RectangleRegion> rectangles;
  final DateTime timestamp;

  RectangleDetection({
    required this.rectangles,
    required this.timestamp,
  });

  bool get hasTwoSimilarRectangles {
    if (rectangles.length < 2) return false;
    // 检查是否有两个大小接近的矩形
    for (int i = 0; i < rectangles.length; i++) {
      for (int j = i + 1; j < rectangles.length; j++) {
        final r1 = rectangles[i];
        final r2 = rectangles[j];
        final ratio = math.min(r1.area, r2.area) / math.max(r1.area, r2.area);
        // 大小接近 (比例 > 0.35，放宽条件)
        if (ratio > 0.35) {
          return true;
        }
      }
    }
    return false;
  }
}

/// 矩形区域
class RectangleRegion {
  final double x, y, width, height;
  final double aspectRatio;

  RectangleRegion({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  }) : aspectRatio = width / height;

  double get area => width * height;
}

/// 矩形检测服务 - 使用轻量OCR检测棋子
/// 策略：拍照后用OCR快速检测，发现两个有效文字区域才触发完整识别
class RectangleDetector {
  // 轻量级OCR识别器
  final TextRecognizer _lightOcr = TextRecognizer();

  /// 从文件路径检测是否有两个棋子
  Future<RectangleDetection?> detectFromPath(String imagePath) async {
    try {
      final inputImage = InputImage.fromFilePath(imagePath);
      final recognized = await _lightOcr.processImage(inputImage);
      
      debugPrint('Light OCR: found ${recognized.blocks.length} blocks');
      
      if (recognized.blocks.length >= 2) {
        final rectangles = recognized.blocks.map((block) {
          final box = block.boundingBox;
          return RectangleRegion(
            x: box.left.toDouble(),
            y: box.top.toDouble(),
            width: box.width.toDouble(),
            height: box.height.toDouble(),
          );
        }).toList();

        final detection = RectangleDetection(
          rectangles: rectangles,
          timestamp: DateTime.now(),
        );
        
        debugPrint('Detection: ${detection.hasTwoSimilarRectangles} (${rectangles.length} rects)');
        return detection;
      }
      
      return null;
    } catch (e) {
      debugPrint('RectangleDetector detectFromPath error: $e');
      return null;
    }
  }

  /// 从相机帧检测 (暂不实现)
  Future<RectangleDetection?> detectFromCamera(CameraImage image) async => null;

  /// 从 bytes 检测 (暂不实现)
  Future<RectangleDetection?> detectFromImage(List<int> bytes) async => null;

  void dispose() {
    _lightOcr.close();
  }
}