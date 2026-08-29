import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';
import '../utils/image_processor.dart';

/// Result from OCR recognition
class RecognizedText {
  final String text;
  final Rect boundingBox;
  final List<Offset>? cornerPoints;
  final double confidence;
  final List<List<Offset>>? elementCorners;

  const RecognizedText({
    required this.text,
    required this.boundingBox,
    this.cornerPoints,
    this.confidence = 0.0,
    this.elementCorners,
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
      // 注意：竖排文字（短边相接时）ML Kit 置信度普遍偏低，过滤会误伤有效结果，
      // 因此不做 confidence 过滤。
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

      // 调试：OCR 结果文件日志（logcat 抓不到 print）
      try {
        final logDir = await getApplicationDocumentsDirectory();
        final logFile = File('${logDir.path}/ocr_log.txt');
        final sb = StringBuffer();
        sb.writeln('${DateTime.now().toIso8601String()} image=${width}x$height results=${merged.length}');
        for (final r in merged) {
          final box = r.boundingBox;
          sb.writeln('  text="${r.text}" conf=${r.confidence.toStringAsFixed(2)} '
              'boxW=${box.width.round()} boxH=${box.height.round()} '
              'cx=${box.center.dx.round()} cy=${box.center.dy.round()}');
        }
        await logFile.writeAsString(sb.toString(), mode: FileMode.append);
      } catch (_) {}

      return merged;
    } catch (e, st) {
      debugPrint('OcrService error: $e\n$st');
      return [];
    }
  }

  /// 对图像指定区域 [region] 裁剪后单独 OCR。
  ///
  /// 用于颜色块内绑定军衔：短边相接时整图 OCR 的 box 位置不可靠，
  /// 但颜色连通块（绿底/黄底）位置可靠。对每个颜色块裁剪后 OCR，
  /// 块内文字就是该棋子的军衔。
  /// [shrinkRatio] 若 >0，先将区域每侧向内缩该比例（避开混入的相邻棋子边缘）。
  /// 返回裁剪区域内的文字识别结果；失败返回空列表。
  Future<List<RecognizedText>> processImageRegion(
    String imagePath, Rect region, {
    double shrinkRatio = 0,
  }) async {
    try {
      final file = File(imagePath);
      if (!await file.exists()) return [];

      if (shrinkRatio > 0) {
        final dw = region.width * shrinkRatio;
        final dh = region.height * shrinkRatio;
        region = Rect.fromLTRB(region.left + dw, region.top + dh,
            region.right - dw, region.bottom - dh);
      }

      final rawBytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(rawBytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final fullWidth = image.width;
      final fullHeight = image.height;

      final x0 = region.left.round().clamp(0, fullWidth - 1);
      final y0 = region.top.round().clamp(0, fullHeight - 1);
      final x1 = region.right.round().clamp(0, fullWidth);
      final y1 = region.bottom.round().clamp(0, fullHeight);
      final rw = x1 - x0;
      final rh = y1 - y0;
      if (rw < 10 || rh < 10) return [];

      final byteData = await image.toByteData(format: ImageByteFormat.rawRgba);
      if (byteData == null) return [];
      final full = byteData.buffer.asUint8List();

      // 裁剪区域像素
      final cropped = Uint8List(rw * rh * 4);
      for (int y = 0; y < rh; y++) {
        for (int x = 0; x < rw; x++) {
          final src = ((y0 + y) * fullWidth + (x0 + x)) * 4;
          final dst = (y * rw + x) * 4;
          cropped[dst] = full[src];
          cropped[dst + 1] = full[src + 1];
          cropped[dst + 2] = full[src + 2];
          cropped[dst + 3] = full[src + 3];
        }
      }

      // 多通道识别（同 processImage）：原图 + 红通道 + gamma0.4，
      // 对"黄字绿底/绿字黄底"棋子提升文字识别率。
      final input = InputImage.fromBitmap(
        bitmap: cropped,
        width: rw,
        height: rh,
      );
      final results = await _extractResults(input);

      Uint8List? processedRed;
      Uint8List? processedGamma;
      try {
        final preprocResults = await Future.wait([
          Future(() => ImageProcessor.fullPreprocessRed(cropped, rw, rh)),
          Future(() => ImageProcessor.fullPreprocessGamma(cropped, rw, rh, gamma: 0.4)),
        ]);
        processedRed = preprocResults[0];
        processedGamma = preprocResults[1];
      } catch (e) {
        debugPrint('OcrService.processImageRegion preproc failed: $e');
      }

      if (processedRed != null) {
        final redResults = await _extractResults(InputImage.fromBitmap(
          bitmap: processedRed, width: rw, height: rh,
        ));
        final merged = _mergeResults(results, redResults);
        if (processedGamma != null) {
          final gammaResults = await _extractResults(InputImage.fromBitmap(
            bitmap: processedGamma, width: rw, height: rh,
          ));
          return _mergeResults(merged, gammaResults);
        }
        return merged;
      }

      debugPrint('OcrService.processImageRegion: region=$region '
          'got ${results.length} results');
      return results;
    } catch (e, st) {
      debugPrint('OcrService.processImageRegion error: $e\n$st');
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
  /// 返回包含 cornerPoints、elementCorners 和 confidence 的 RecognizedText 列表。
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
            .map((p) => Offset(p.x.toDouble(), p.y.toDouble()))
            .toList();

        // 提取 element 级角点：每个字（或词）的 4 个角点
        final elementCorners = line.elements.map((elem) {
          return elem.cornerPoints
              .map((p) => Offset(p.x.toDouble(), p.y.toDouble()))
              .toList();
        }).toList();

        // 调试：输出每行的置信度和框大小（用 print 确保进入 logcat）
        // ignore: avoid_print
        print('OCR_SVC: text="$text" conf=${confidence.toStringAsFixed(2)} '
            'boxW=${line.boundingBox.width.round()} boxH=${line.boundingBox.height.round()} '
            'cx=${line.boundingBox.center.dx.round()} cy=${line.boundingBox.center.dy.round()}');

        results.add(RecognizedText(
          text: text,
          boundingBox: line.boundingBox,
          cornerPoints: cornerPoints,
          confidence: confidence,
          elementCorners: elementCorners.isNotEmpty ? elementCorners : null,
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
          // 优先选择有 elementCorners 的（含更多细节）
          if (r.elementCorners != null && existing.elementCorners == null) {
            merged[idx] = r;
          } else if (r.elementCorners != null && existing.elementCorners != null) {
            // 都有 elementCorners，选置信度高的
            if (r.confidence > existing.confidence) {
              merged[idx] = r;
            }
          } else if (r.cornerPoints != null && existing.cornerPoints == null) {
            merged[idx] = r;
          } else if (r.cornerPoints != null && existing.cornerPoints != null) {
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
