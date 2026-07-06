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
  final List<Offset>? cornerPoints;
  final double confidence;

  const RecognizedText({
    required this.text,
    required this.boundingBox,
    this.cornerPoints,
    this.confidence = 0.0,
  });
}

/// Service for recognizing Chinese characters on chess pieces
/// using Google ML Kit Text Recognition.
///
/// 改进策略：
/// 1. 五通道识别：原图 + 对比度增强 + 红通道提取 + gamma0.4 + gamma0.5
/// 2. 置信度过滤：丢弃低置信度的识别结果
/// 3. 图像预处理：多种管线互补，覆盖不同文字/背景配色
///    - 红通道提取对黄/绿配色棋子（营长黄字绿底）效果极佳
///    - gamma 校正用于闪光灯下低对比度场景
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
  /// 1. 共享解码：文件只读一次、解码一次，三个通道共享 RGBA 像素数据
  /// 2. 并行预处理：红通道提取和 gamma 校正在 RGBA 上并行运算
  /// 3. 零临时文件：通过 InputImage.fromBitmap() 直接将 RGBA 像素送入 ML Kit，
  ///    不再编码 PNG 写磁盘再读回，节省约 2× 编解码 + 文件 IO
  /// 4. 区域过滤：只保留画面中央区域的文字（去除边缘水印/时间戳噪声）
  Future<List<RecognizedText>> processImage(String imagePath) async {
    try {
      debugPrint('OcrService: processing $imagePath');

      final file = File(imagePath);
      if (!await file.exists()) return [];

      // 1. 一次读入 + 一次解码
      final rawBytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(rawBytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final width = image.width;
      final height = image.height;

      final byteData = await image.toByteData(format: ImageByteFormat.rawRgba);
      if (byteData == null) return [];
      final rgba = byteData.buffer.asUint8List();

      // 2. 并行预处理：红通道提取 + gamma0.4 校正
      Uint8List? processedRed;
      Uint8List? processedGamma;
      try {
        final preprocResults = await Future.wait([
          Future(() => ImageProcessor.fullPreprocessRed(rgba, width, height)),
          Future(() => ImageProcessor.fullPreprocessGamma(rgba, width, height, gamma: 0.4)),
        ]);
        processedRed = preprocResults[0];
        processedGamma = preprocResults[1];
      } catch (e) {
        debugPrint('OcrService: parallel preprocessing failed: $e');
      }

      // 3. 通过 fromBitmap 直接送入 ML Kit，不写文件
      //    原图也用 fromBitmap 保持一致（不走 fromFilePath 避免 EXIF 旋转差异）
      final inputOriginal = InputImage.fromBitmap(
        bitmap: rgba,
        width: width,
        height: height,
      );
      InputImage? inputRed;
      if (processedRed != null) {
        inputRed = InputImage.fromBitmap(
          bitmap: processedRed,
          width: width,
          height: height,
        );
      }
      InputImage? inputGamma;
      if (processedGamma != null) {
        inputGamma = InputImage.fromBitmap(
          bitmap: processedGamma,
          width: width,
          height: height,
        );
      }

      // 4. 运行 OCR（串行调用同一 TextRecognizer，避免 ML Kit 并发风险）
      final pass1Results = await _extractResults(inputOriginal);
      debugPrint('OcrService: pass1 (original) got ${pass1Results.length} results');

      List<RecognizedText> pass2Results = [];
      if (inputRed != null) {
        pass2Results = await _extractResults(inputRed);
        debugPrint('OcrService: pass2 (red channel) got ${pass2Results.length} results');
      }

      List<RecognizedText> pass3Results = [];
      if (inputGamma != null) {
        pass3Results = await _extractResults(inputGamma);
        debugPrint('OcrService: pass3 (gamma0.4) got ${pass3Results.length} results');
      }

      // 5. 合并所有通道
      var merged = pass1Results;
      merged = _mergeResults(merged, pass2Results);
      merged = _mergeResults(merged, pass3Results);

      // 6. 区域过滤
      merged = _filterCenterRegion(merged, width, height);

      debugPrint('OcrService: final ${merged.length} results');
      return merged;
    } catch (e, st) {
      debugPrint('OcrService error: $e\n$st');
      return [];
    }
  }

  /// 只保留画面中央区域的文字（去除边缘水印/时间戳噪声）
  /// [marginRatio] 边缘丢弃比例，默认 5%（原 15% 过于激进，会误杀有效结果）
  List<RecognizedText> _filterCenterRegion(
    List<RecognizedText> results,
    int imageWidth,
    int imageHeight, {
    double marginRatio = 0.05,
  }) {
    if (results.isEmpty) return results;

    final marginX = imageWidth * marginRatio;
    final marginY = imageHeight * marginRatio;

    final filtered = results.where((r) {
      final box = r.boundingBox;
      // 框的中心必须在画面中央区域
      final cx = box.center.dx;
      final cy = box.center.dy;
      return cx >= marginX &&
          cx <= imageWidth - marginX &&
          cy >= marginY &&
          cy <= imageHeight - marginY;
    }).toList();

    // Debug: 记录被过滤掉的结果
    if (filtered.length < results.length) {
      for (final r in results) {
        if (!filtered.contains(r)) {
          debugPrint('OcrService: _filterCenterRegion filtered out "${r.text}" '
              'center=(${r.boundingBox.center.dx.toStringAsFixed(0)},'
              '${r.boundingBox.center.dy.toStringAsFixed(0)}) '
              'imageSize=($imageWidth,$imageHeight) '
              'margin=($marginX,$marginY)');
        }
      }
    }

    return filtered;
  }

  /// 从 InputImage 中提取文本结果
  /// 返回包含 cornerPoints 和 confidence 的 RecognizedText 列表。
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

        // 将 ML Kit 的 cornerPoints（List<Point<int>>?）转为 List<Offset>
        final cornerPoints = line.cornerPoints
            ?.map((p) => Offset(p.x.toDouble(), p.y.toDouble()))
            .toList();

        results.add(RecognizedText(
          text: text,
          boundingBox: line.boundingBox,
          cornerPoints: cornerPoints,
          confidence: confidence,
        ));
      }
    }
    return results;
  }

  /// 合并两通道结果：按文本去重，择优保留。
  /// 优先保留有 cornerPoints 的结果；
  /// 如果都有 cornerPoints，保留置信度更高的。
  List<RecognizedText> _mergeResults(
    List<RecognizedText> pass1,
    List<RecognizedText> pass2,
  ) {
    if (pass2.isEmpty) return pass1;
    if (pass1.isEmpty) return pass2;

    final merged = <RecognizedText>[];
    final seenTexts = <String>{};

    for (final r in [...pass1, ...pass2]) {
      if (seenTexts.contains(r.text)) {
        // 已有相同 text 的结果，择优保留
        final idx = merged.indexWhere((m) => m.text == r.text);
        if (idx >= 0) {
          final existing = merged[idx];
          // 优先选择有 cornerPoints 的
          if (r.cornerPoints != null && existing.cornerPoints == null) {
            merged[idx] = r;
          } else if (r.cornerPoints != null && existing.cornerPoints != null) {
            // 都有 cornerPoints，选置信度高的
            if (r.confidence > existing.confidence) {
              merged[idx] = r;
            }
          }
          // 如果 r 没有 cornerPoints 而 existing 有，保留 existing
        }
      } else {
        seenTexts.add(r.text);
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
