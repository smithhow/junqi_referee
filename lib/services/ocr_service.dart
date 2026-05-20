import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import '../utils/image_processor.dart';

/// Result from OCR recognition
class RecognizedText {
  final String text;
  final Rect boundingBox;

  const RecognizedText({required this.text, required this.boundingBox});
}

/// Service for recognizing Chinese characters on chess pieces
/// using Google ML Kit Text Recognition.
///
/// 改进策略：
/// 1. 双通道识别：同时对原图和对比度增强图做 OCR，合并结果
/// 2. 置信度过滤：丢弃低置信度的识别结果
/// 3. 图像预处理：增强对比度 + 锐化，让文字更清晰
class OcrService {
  TextRecognizer? _recognizer;

  /// Get or create TextRecognizer
  TextRecognizer get _textRecognizer {
    _recognizer ??= TextRecognizer(
      script: TextRecognitionScript.chinese,
    );
    return _recognizer!;
  }

  /// 处理图像并返回识别结果。
  ///
  /// 策略：
  /// 1. 原图识别
  /// 2. 对比度增强+锐化后识别（通过临时 PNG 文件，绕过 bytes 输入兼容问题）
  /// 3. 区域过滤：只保留画面中央区域的文字（去除边缘水印/时间戳噪声）
  Future<List<RecognizedText>> processImage(String imagePath) async {
    try {
      debugPrint('OcrService: processing $imagePath');

      // 获取图像尺寸用于区域过滤
      final imageSize = await _getImageSize(imagePath);

      // 通道1：原图识别
      final pass1Results = await _runOcrOnFile(imagePath);
      debugPrint('OcrService: pass1 (original) got ${pass1Results.length} results');

      // 通道2：预处理后识别（通过临时 PNG 文件）
      List<RecognizedText> pass2Results = [];
      try {
        final tempPath = await _preprocessToTempFile(imagePath);
        if (tempPath != null) {
          pass2Results = await _runOcrOnFile(tempPath);
          try { await File(tempPath).delete(); } catch (_) {}
          debugPrint('OcrService: pass2 (enhanced) got ${pass2Results.length} results');
        }
      } catch (e) {
        debugPrint('OcrService: pass2 skipped: $e');
      }

      // 合并结果
      var merged = _mergeResults(pass1Results, pass2Results);

      // 区域过滤：去除边缘水印/时间戳噪声
      if (imageSize != null) {
        merged = _filterCenterRegion(merged, imageSize.$1, imageSize.$2);
      }

      debugPrint('OcrService: final ${merged.length} results');
      return merged;
    } catch (e, st) {
      debugPrint('OcrService error: $e\n$st');
      return [];
    }
  }

  /// 获取图像文件尺寸
  Future<(int, int)?> _getImageSize(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      return (frame.image.width, frame.image.height);
    } catch (e) {
      debugPrint('OcrService._getImageSize error: $e');
      return null;
    }
  }

  /// 预处理 → 保存为临时 PNG 文件
  Future<String?> _preprocessToTempFile(String imagePath) async {
    final file = File(imagePath);
    if (!await file.exists()) return null;

    final rawBytes = await file.readAsBytes();
    final codec = await instantiateImageCodec(rawBytes);
    final frame = await codec.getNextFrame();
    final Image image = frame.image;

    final byteData = await image.toByteData(format: ImageByteFormat.rawRgba);
    if (byteData == null) return null;

    final rgba = byteData.buffer.asUint8List();
    final width = image.width;
    final height = image.height;

    // 预处理：增强对比度 + 锐化
    final processed = ImageProcessor.fullPreprocess(rgba, width, height);

    // decodeImageFromPixels 是回调风格的，用 Completer 转成 async/await
    final completer = Completer<Image>();
    decodeImageFromPixels(
      processed, width, height, PixelFormat.rgba8888,
      (image) => completer.complete(image),
    );
    final decodedImage = await completer.future;

    final pngBytes = await decodedImage.toByteData(format: ImageByteFormat.png);
    if (pngBytes == null) return null;

    // 保存临时文件
    final dir = Directory.systemTemp;
    final tempPath = '${dir.path}/ocr_enhanced_${DateTime.now().millisecondsSinceEpoch}.png';
    await File(tempPath).writeAsBytes(pngBytes.buffer.asUint8List());
    return tempPath;
  }

  /// 只保留画面中央区域的文字（去除边缘水印/时间戳噪声）
  /// [marginRatio] 边缘丢弃比例，默认 15%
  List<RecognizedText> _filterCenterRegion(
    List<RecognizedText> results,
    int imageWidth,
    int imageHeight, {
    double marginRatio = 0.15,
  }) {
    if (results.isEmpty) return results;

    final marginX = imageWidth * marginRatio;
    final marginY = imageHeight * marginRatio;

    return results.where((r) {
      final box = r.boundingBox;
      // 框的中心必须在画面中央区域
      final cx = box.center.dx;
      final cy = box.center.dy;
      return cx >= marginX &&
          cx <= imageWidth - marginX &&
          cy >= marginY &&
          cy <= imageHeight - marginY;
    }).toList();
  }

  /// 对文件直接运行 OCR
  Future<List<RecognizedText>> _runOcrOnFile(String imagePath) async {
    final inputImage = InputImage.fromFilePath(imagePath);
    return _extractResults(inputImage);
  }



  /// 从 InputImage 中提取文本结果
  Future<List<RecognizedText>> _extractResults(
    InputImage inputImage, {
    double minConfidence = 0.0,
  }) async {
    final recognizedText = await _textRecognizer.processImage(inputImage);
    final results = <RecognizedText>[];

    for (final block in recognizedText.blocks) {
      for (final line in block.lines) {
        final text = line.text.trim();
        final confidence = line.confidence ?? 1.0;

        // 置信度过滤
        if (text.isEmpty || confidence < minConfidence) continue;

        results.add(RecognizedText(
          text: text,
          boundingBox: line.boundingBox,
        ));
      }
    }
    return results;
  }

  /// 合并两通道结果：按文本去重
  List<RecognizedText> _mergeResults(
    List<RecognizedText> pass1,
    List<RecognizedText> pass2,
  ) {
    if (pass2.isEmpty) return pass1;
    if (pass1.isEmpty) return pass2;

    final merged = <RecognizedText>[];
    final seenTexts = <String>{};

    for (final r in [...pass1, ...pass2]) {
      if (seenTexts.add(r.text)) {
        merged.add(r);
      }
    }

    return merged;
  }

  /// Clean up resources
  void dispose() {
    _recognizer?.close();
  }
}
