import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';
import '../models/rank.dart';
import '../utils/char_knowledge.dart';
import '../utils/image_processor.dart';
import '../utils/rank_mapping.dart';
import 'color_classifier.dart';
import 'ocr_rotation.dart';

/// Result from OCR recognition
class RecognizedText {
  final String text;
  final Rect boundingBox;
  final List<Offset>? cornerPoints;
  final double confidence;
  final List<List<Offset>>? elementCorners;

  /// True only when [cornerPoints] is a locator-verified tight piece quad.
  /// Downstream may direct-read colour / OCR from that quad only when set.
  final bool tightTrusted;

  const RecognizedText({
    required this.text,
    required this.boundingBox,
    this.cornerPoints,
    this.confidence = 0.0,
    this.elementCorners,
    this.tightTrusted = false,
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

  // 整图解码缓存：同一张图在一轮里会被多次裁字（每颗多次尝试），
  // 缓存 RGBA 避免每次 processQuadRegion 都重新 readAsBytes + decode（主要耗时）。
  String? _cachePath;
  Uint8List? _cacheRgba;
  int _cacheW = 0;
  int _cacheH = 0;

  /// 读取整图 RGBA（带"最后一张图"缓存）。
  Future<(Uint8List, int, int)?> _loadRgba(String imagePath) async {
    if (_cachePath == imagePath && _cacheRgba != null) {
      return (_cacheRgba!, _cacheW, _cacheH);
    }
    final file = File(imagePath);
    if (!await file.exists()) return null;
    final rawBytes = await file.readAsBytes();
    final codec = await instantiateImageCodec(rawBytes);
    final frame = await codec.getNextFrame();
    final image = frame.image;
    final bd = await image.toByteData(format: ImageByteFormat.rawRgba);
    if (bd == null) return null;
    _cachePath = imagePath;
    _cacheRgba = bd.buffer.asUint8List();
    _cacheW = image.width;
    _cacheH = image.height;
    return (_cacheRgba!, _cacheW, _cacheH);
  }

  /// 旋转遍的角度阶梯（度，顺时针）。
  ///
  /// 为什么要 45° 和 135°：棋子可以任意角度入镜，实测 MISS 组里
  /// **57% 的棋子文字离水平 30~60°**（斜排），而 90° 的整数倍完全覆盖不到
  /// 这个区间。只加 90° 只能救"正好横平竖直"的那些。
  /// 45° + 90° + 135° 以 45° 为步长覆盖了 0°~180° 的主要方向。
  ///
  /// 惰性触发：只有前 3 遍（原图/红通道/gamma0.4）一个军衔字都没认出来时才走，
  /// 正常路径零开销；一旦某一遍认出了字就立即停止往上试。
  ///
  /// 【补 180°】棋子进入镜头的角度**无法约束**——用户明确要求支持任意角度，
  /// `camera_backup` 那批真值图全部是 180° 倒置的，正是必测场景。
  /// 原来这里只到 135°，180° 靠注释里一句"相信 ML Kit 能容忍"的假设兜着，
  /// 没有任何测试锁定。现已把 180° 显式纳入梯子。
  static const List<double> kRotationLadder = [45.0, 90.0, 135.0, 180.0];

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

      // 7. 旋转遍（惰性）：棋子可以**任意角度**入镜，ML Kit 对大角度倾斜召回很差。
      //    实测：竖排照片 IMG20261002105257 三个通道加起来一个块都认不出来（n=0）；
      //    MISS 组里 57% 的棋子文字离水平 30~60°（斜排），90° 的整数倍覆盖不到。
      //    所以按 [kRotationLadder] 逐个试，只在"前 3 遍一个军衔字都没认出来"时追加。
      if (!_containsRankPair(merged)) {
        debugPrint('OcrService: no rank char in $width x $height after 3 passes, '
            'trying rotations $kRotationLadder');
        for (final angle in kRotationLadder) {
          if (_containsRankPair(merged)) break; // 已经认出成对的字了就不用继续试
          final rotated = await _rotatedPass(image, width, height, angle);
          if (rotated.isNotEmpty) {
            debugPrint('OcrService: rotated-$angle pass added '
                '${rotated.length} blocks');
            merged = _mergeResults(merged, rotated);
            merged = _filterCenterRegion(merged, width, height);
          }
        }
      }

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

  /// 结果里是否出现过**一对**军棋用字（构成一个可用的军衔）。
  ///
  /// 触发旋转遍的条件不能是"有没有军棋用字"，必须是"有没有**成对**的用字"：
  /// 实测 `IMG20261002105257`（竖排）红通道遍只认出**单个**字，
  /// `RankMapping: no match found for: |`，结果 n=0 —— 而当时
  /// `_containsRankChar` 因为看见那一个字就返回 true，把旋转梯子关掉了。
  static bool _containsRankPair(List<RecognizedText> results) {
    for (final r in results) {
      var count = 0;
      for (final ch in r.text.split('')) {
        if (CharDeduction.allCharacters.contains(ch)) {
          count++;
          if (count >= 2) return true;
        }
      }
    }
    return false;
  }

  /// 把图**中心正方形**顺时针旋转 [angleDeg] 度后再 OCR 一遍，
  /// 并把所有框映射回**原图**坐标。
  ///
  /// 旋转中心正方形而不是整图，两个原因：
  ///  1. 便宜：1240x2772 整图转 45° 会变成 2838² ≈ 2.3 倍像素；
  ///     而边长 min(W,H)=1240 的正方形转 45° 只有 1754²。
  ///  2. 顺带把状态栏 / 相册标题 / 页码 / 底部按钮这些 UI 裁掉了
  ///     （这些 UI 文字会占掉 ML Kit 的识别预算，实测它们总是被认出来、
  ///      而棋子上的字认不出来）。
  ///
  /// 坐标换算见 [RotationFrame]：先 dest->正方形源坐标，再加上裁剪偏移回到原图。
  Future<List<RecognizedText>> _rotatedPass(
      ui.Image image, int width, int height, double angleDeg) async {
    try {
      final crop = centerSquareCrop(width.toDouble(), height.toDouble());
      final frame = RotationFrame.rotated(
          angleDeg: angleDeg, srcW: crop.width, srcH: crop.height);
      final rotatedRgba = await _rotateRgba(
          image, width, height, crop, angleDeg, frame);
      if (rotatedRgba == null) return [];
      final input = InputImage.fromBitmap(
        bitmap: rotatedRgba,
        width: frame.destWidthPx,
        height: frame.destHeightPx,
      );
      final rotatedResults = await _extractResults(input);
      return rotatedResults.map((r) {
        Offset toOriginal(Offset p) =>
            frame.destToSrc(p) + Offset(crop.left, crop.top);

        List<Offset>? mapOffsets(List<Offset>? src) {
          if (src == null) return null;
          return src.map(toOriginal).toList();
        }

        final mapped = frame.destRectToSrc(r.boundingBox)
            .shift(Offset(crop.left, crop.top));
        return RecognizedText(
          text: r.text,
          boundingBox: mapped,
          cornerPoints: mapOffsets(r.cornerPoints),
          confidence: r.confidence,
          elementCorners: r.elementCorners
              ?.map((e) => mapOffsets(e))
              .whereType<List<Offset>>()
              .toList(),
        );
      }).toList();
    } catch (e) {
      debugPrint('OcrService: rotated-$angleDeg pass failed: $e');
      return [];
    }
  }

  /// 把 [crop] 区域顺时针旋转 [angleDeg] 度，返回 RGBA 字节。
  Future<Uint8List?> _rotateRgba(ui.Image image, int width, int height,
      Rect crop, double angleDeg, RotationFrame frame) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    // 目标画布中心对齐：先平移到目标中心，旋转，再把裁剪区中心画到原点
    canvas.translate(frame.destW / 2.0, frame.destH / 2.0);
    canvas.rotate(angleDeg * math.pi / 180.0);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(crop.left, crop.top, crop.width, crop.height),
      Rect.fromLTWH(-frame.srcW / 2.0, -frame.srcH / 2.0, frame.srcW, frame.srcH),
      Paint(),
    );
    final rotated =
        await recorder.endRecording().toImage(frame.destWidthPx, frame.destHeightPx);
    final data = await rotated.toByteData(format: ui.ImageByteFormat.rawRgba);
    return data?.buffer.asUint8List();
  }

  /// 对图像指定区域 [region] 裁剪后单独 OCR。
  ///
  /// 用于颜色块内绑定军衔：短边相接时整图 OCR 的 box 位置不可靠，
  /// 但颜色连通块（绿底/黄底）位置可靠。对每个颜色块裁剪后 OCR，
  /// 块内文字就是该棋子的军衔。
  /// [shrinkRatio] 若 >0，先将区域每侧向内缩该比例（避开混入的相邻棋子边缘）。
  /// [rotations] 非空时，对同一裁剪区域按各角度（度，顺时针）各 OCR 一遍并合并
  ///   —— 用于棋子文字大角度倾斜（实测斜排 45°）时 ML Kit 召回差的情况。
  ///   默认空 = 零行为影响，仅显式请求者（定位器确认循环）启用。
  /// 返回裁剪区域内的文字识别结果；失败返回空列表。
  Future<List<RecognizedText>> processImageRegion(
    String imagePath, Rect region, {
    double shrinkRatio = 0,
    List<double> rotations = const [],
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

      var merged = results;
      if (processedRed != null) {
        final redResults = await _extractResults(InputImage.fromBitmap(
          bitmap: processedRed, width: rw, height: rh,
        ));
        merged = _mergeResults(merged, redResults);
      }
      if (processedGamma != null) {
        final gammaResults = await _extractResults(InputImage.fromBitmap(
          bitmap: processedGamma, width: rw, height: rh,
        ));
        merged = _mergeResults(merged, gammaResults);
      }

      // 旋转试次（惰性）：仅当调用方请求。棋子文字大角度倾斜时，
      // 把裁剪旋转到水平再 OCR，可显著提升中文召回。
      for (final angle in rotations) {
        final rr = await _regionRotatedPass(image, x0, y0, rw, rh, angle);
        if (rr.isNotEmpty) merged = _mergeResults(merged, rr);
      }

      debugPrint('OcrService.processImageRegion: region=$region '
          'got ${merged.length} results');
      return merged;
    } catch (e, st) {
      debugPrint('OcrService.processImageRegion error: $e\n$st');
      return [];
    }
  }

  /// 把裁剪区域（原图坐标 x0,y0,rw,rh）绕其中心顺时针旋转 [angleDeg] 度后
  /// OCR，并把结果框映射回**原图坐标**。用于处理斜排文字。
  ///
  /// **多通道预处理**：旋转后再跑与原图裁剪同款的"红通道 + gamma0.4"通道。
  /// 实测斜排的**浅字蓝底**（白字蓝底）在裸旋转图上 ML Kit 一行都召不回
  /// （低对比 + 旋转插值），而红通道把蓝压暗、白字保亮，gamma 提对比后可读。
  /// OCR one oriented piece quad.
  ///
  /// For a rotated piece the axis-aligned bbox also contains the neighbouring
  /// piece, so ML Kit merges the two ranks ("排长排长") and no valid rank is
  /// returned. Crop the bbox, paint everything outside the quad black, and OCR
  /// the isolated piece. Rotations (if requested) are applied to the masked
  /// crop, so the neighbour cannot re-enter.
  /// OCR one oriented piece quad by rectifying it to an upright rectangle.
  ///
  /// The axis-aligned bbox of a rotated piece also contains the neighbouring
  /// piece, so ML Kit merges the two ranks ("排长排长"). Rectifying the quad
  /// isolates the piece and puts the rank text along the long side, i.e.
  /// horizontal. Both 0 and 180 degree orientations are tried.
  Future<List<RecognizedText>> processQuadRegion(
    String imagePath,
    List<Offset> quad, {
    double padRatio = 0.0,
    double minShortSide = 360.0,
  }) async {
    try {
      var q = quad;
      if (padRatio > 0 && q.length >= 4) {
        var cx = 0.0, cy = 0.0;
        for (final p in q) { cx += p.dx; cy += p.dy; }
        cx /= q.length;
        cy /= q.length;
        q = [
          for (final p in q)
            Offset(cx + (p.dx - cx) * (1 + padRatio),
                cy + (p.dy - cy) * (1 + padRatio)),
        ];
      }
      final loaded = await _loadRgba(imagePath);
      if (loaded == null || q.length < 4) return [];
      final full = loaded.$1;
      final fullWidth = loaded.$2;
      final fullHeight = loaded.$3;

      double dist(Offset a, Offset b) {
        final dx = a.dx - b.dx, dy = a.dy - b.dy;
        return math.sqrt(dx * dx + dy * dy);
      }

      final aLen = dist(q[0], q[1]);
      final bLen = dist(q[1], q[2]);
      final longLen = math.max(aLen, bLen);
      final shortLen = math.min(aLen, bLen);
      if (longLen < 20 || shortLen < 12) return [];
      // Chinese rank glyphs are small on a 1.4:1 piece; ML Kit reads the
      // rectified crop noticeably better when the short side is >= ~360px.
      final scale = (minShortSide / shortLen).clamp(1.0, 2.5);
      final outW = (longLen * scale).round().clamp(16, 1600);
      final outH = (shortLen * scale).round().clamp(16, 1600);

      final rects = <({Uint8List data, int w, int h})>[];
      final vW = (shortLen * scale).round().clamp(16, 1600);
      final vH = (longLen * scale).round().clamp(16, 1600);
      if (bLen >= aLen) {
        // Natural vertical orientation first (glyphs upright).
        rects.add((
          data: _rectifyQuad(full, fullWidth, fullHeight,
              q[0], q[1] - q[0], q[3] - q[0], vW, vH),
          w: vW,
          h: vH,
        ));
        // Long side horizontal (0 and 180).
        rects.add((
          data: _rectifyQuad(full, fullWidth, fullHeight,
              q[1], q[2] - q[1], q[0] - q[1], outW, outH),
          w: outW,
          h: outH,
        ));
        rects.add((
          data: _rectifyQuad(full, fullWidth, fullHeight,
              q[2], q[1] - q[2], q[3] - q[2], outW, outH),
          w: outW,
          h: outH,
        ));
        // Upside-down portrait (the piece can enter the frame rotated 180°).
        rects.add((
          data: _rectifyQuad(full, fullWidth, fullHeight,
              q[2], q[3] - q[2], q[1] - q[2], vW, vH),
          w: vW,
          h: vH,
        ));
      } else {
        rects.add((
          data: _rectifyQuad(full, fullWidth, fullHeight,
              q[1], q[2] - q[1], q[0] - q[1], vW, vH),
          w: vW,
          h: vH,
        ));
        rects.add((
          data: _rectifyQuad(full, fullWidth, fullHeight,
              q[0], q[1] - q[0], q[3] - q[0], outW, outH),
          w: outW,
          h: outH,
        ));
        rects.add((
          data: _rectifyQuad(full, fullWidth, fullHeight,
              q[1], q[0] - q[1], q[2] - q[1], outW, outH),
          w: outW,
          h: outH,
        ));
        // Upside-down portrait (the piece can enter the frame rotated 180°).
        rects.add((
          data: _rectifyQuad(full, fullWidth, fullHeight,
              q[3], q[0] - q[3], q[2] - q[3], vW, vH),
          w: vW,
          h: vH,
        ));
      }

      bool hasRankText(List<RecognizedText> rs) => rs.any((r) {
            final cleaned = CharDeduction.filterToKnownChars(r.text);
            return cleaned.isNotEmpty &&
                CharDeduction.isValidTextForAnyRank(cleaned) &&
                RankMapping.fromText(cleaned) != Rank.unknown;
          });

      var merged = <RecognizedText>[];
      for (final rect in rects) {
        final part = await _runCropOcr(rect.data, rect.w, rect.h);
        if (part.isNotEmpty) merged = _mergeResults(merged, part);
        if (hasRankText(merged)) break;
      }

      // Vertical ranks can be read one character at a time. Split the upright
      // crop into top/bottom halves with a small overlap and OCR each; the
      // caller combines single characters into a rank.
      if (!hasRankText(merged) && rects.isNotEmpty) {
        final v = rects.first;
        final half = v.h ~/ 2;
        final pad = (v.h * 0.08).round();
        final bands = <({int y0, int y1})>[
          (y0: 0, y1: (half + pad).clamp(1, v.h)),
          (y0: (half - pad).clamp(0, v.h - 1), y1: v.h),
        ];
        for (final band in bands) {
          final bh = band.y1 - band.y0;
          if (bh < 16) continue;
          final slice = _sliceRows(v.data, v.w, band.y0, band.y1);
          final part = await _runCropOcr(slice, v.w, bh);
          if (part.isNotEmpty) merged = _mergeResults(merged, part);
        }
      }

      final box = _quadBounds(q);
      return merged.map((r) => RecognizedText(
        text: r.text,
        boundingBox: box,
        cornerPoints: q,
        confidence: r.confidence,
      )).toList();
    } catch (e, st) {
      debugPrint('OcrService.processQuadRegion error: $e\n$st');
      return [];
    }
  }

  /// OCR a wall-enclosed polygon: crop its bbox, mask everything outside the
  /// polygon black, then OCR the isolated piece. The polygon itself is returned
  /// as [RecognizedText.cornerPoints]; no four-corner rectification is used.
  Future<List<RecognizedText>> processPolygonRegion(
    String imagePath,
    List<Offset> polygon, {
    double minShortSide = 360.0,
    bool fast = false,
  }) async {
    try {
      final loaded = await _loadRgba(imagePath);
      if (loaded == null || polygon.length < 3) return [];
      final full = loaded.$1;
      final fullWidth = loaded.$2;
      final fullHeight = loaded.$3;

      var x0 = polygon.first.dx, x1 = polygon.first.dx;
      var y0 = polygon.first.dy, y1 = polygon.first.dy;
      for (final p in polygon) {
        if (p.dx < x0) x0 = p.dx;
        if (p.dx > x1) x1 = p.dx;
        if (p.dy < y0) y0 = p.dy;
        if (p.dy > y1) y1 = p.dy;
      }
      final ix0 = (x0 - 4).round().clamp(0, fullWidth - 1);
      final iy0 = (y0 - 4).round().clamp(0, fullHeight - 1);
      final ix1 = (x1 + 4).round().clamp(0, fullWidth);
      final iy1 = (y1 + 4).round().clamp(0, fullHeight);
      final rw = ix1 - ix0, rh = iy1 - iy0;
      if (rw < 10 || rh < 10) return [];

      final masked = Uint8List(rw * rh * 4);
      for (var y = 0; y < rh; y++) {
        for (var x = 0; x < rw; x++) {
          final dst = (y * rw + x) * 4;
          final p = Offset((ix0 + x).toDouble(), (iy0 + y).toDouble());
          if (!_pointInPolygon(p, polygon)) {
            masked[dst] = 0;
            masked[dst + 1] = 0;
            masked[dst + 2] = 0;
            masked[dst + 3] = 255;
            continue;
          }
          final src = ((iy0 + y) * fullWidth + (ix0 + x)) * 4;
          masked[dst] = full[src];
          masked[dst + 1] = full[src + 1];
          masked[dst + 2] = full[src + 2];
          masked[dst + 3] = 255;
        }
      }

      var fr = 0, fg = 0, fb = 0, fn = 0;
      for (var y = 0; y < rh; y++) {
        for (var x = 0; x < rw; x++) {
          final p = Offset((ix0 + x).toDouble(), (iy0 + y).toDouble());
          if (!_pointInPolygon(p, polygon)) continue;
          final src = ((iy0 + y) * fullWidth + (ix0 + x)) * 4;
          fr += full[src];
          fg += full[src + 1];
          fb += full[src + 2];
          fn++;
        }
      }
      final fill = fn == 0
          ? const [0, 0, 0]
          : [fr ~/ fn, fg ~/ fn, fb ~/ fn];
      final filled = Uint8List.fromList(masked);
      for (var y = 0; y < rh; y++) {
        for (var x = 0; x < rw; x++) {
          final p = Offset((ix0 + x).toDouble(), (iy0 + y).toDouble());
          if (_pointInPolygon(p, polygon)) continue;
          final dst = (y * rw + x) * 4;
          filled[dst] = fill[0];
          filled[dst + 1] = fill[1];
          filled[dst + 2] = fill[2];
        }
      }

      final shortSide = math.min(rw, rh).toDouble();
      final scale = (minShortSide / shortSide).clamp(1.0, 2.5);
      var data = masked;
      var faceData = filled;
      var mw = rw, mh = rh;
      if (scale > 1.01) {
        mw = (rw * scale).round();
        mh = (rh * scale).round();
        data = _scaleRgbaNearest(masked, rw, rh, mw, mh);
        faceData = _scaleRgbaNearest(filled, rw, rh, mw, mh);
      }

      bool hasRank(List<RecognizedText> rs) => rs.any((r) {
            final cleaned = CharDeduction.filterToKnownChars(r.text);
            return cleaned.isNotEmpty &&
                CharDeduction.isValidTextForAnyRank(cleaned) &&
                RankMapping.fromText(cleaned) != Rank.unknown;
          });

      var merged = <RecognizedText>[];
      // 单枚多边形 OCR 时间预算：正常帧第一趟(或少数几趟)即命中 hasRank 提前 break，
      // 根本用不到；只有"读不出军衔"的帧才会把整条旋转/faceData 兜底梯子跑满
      // (最多 ~16 次 ML Kit)，在慢设备上会拖到 40s+。超预算即停兜底，避免整轮卡死。
      final swOcr = Stopwatch()..start();
      const ocrBudgetMs = 1500;
      for (final turns in const [0, 1, 3, 2]) {
        final (d, dw, dh) = turns == 0
            ? (data, mw, mh)
            : _rotateRgba90(data, mw, mh, turns);
        final part = await _runCropOcr(d, dw, dh, fast: fast);
        if (part.isNotEmpty) merged = _mergeResults(merged, part);
        if (hasRank(merged)) break;
        if (swOcr.elapsedMilliseconds > ocrBudgetMs) {
          debugPrint('LIVE ocr: budget hit in turns loop '
              '(${swOcr.elapsedMilliseconds}ms), stop fallback');
          break;
        }
      }
      final tilt = _polygonTilt(polygon);
      if (!hasRank(merged) && swOcr.elapsedMilliseconds <= ocrBudgetMs &&
          tilt.abs() > 3 && tilt.abs() < 87) {
        for (final deg in [-tilt, 180 - tilt]) {
          final rotated = await _rotateRgbaDegrees(data, mw, mh, deg);
          if (rotated == null) continue;
          final part = await _runCropOcr(rotated.$1, rotated.$2, rotated.$3, fast: fast);
          if (part.isNotEmpty) merged = _mergeResults(merged, part);
          if (hasRank(merged)) break;
        }
      }
      if (!hasRank(merged) && fn > 0 &&
          swOcr.elapsedMilliseconds <= ocrBudgetMs) {
        for (final turns in const [0, 1, 3, 2]) {
          final (d, dw, dh) = turns == 0
              ? (faceData, mw, mh)
              : _rotateRgba90(faceData, mw, mh, turns);
          final part = await _runCropOcr(d, dw, dh, fast: fast);
          if (part.isNotEmpty) merged = _mergeResults(merged, part);
          if (hasRank(merged)) break;
          if (swOcr.elapsedMilliseconds > ocrBudgetMs) break;
        }
        if (!hasRank(merged) && swOcr.elapsedMilliseconds <= ocrBudgetMs &&
            tilt.abs() > 3 && tilt.abs() < 87) {
          for (final deg in [-tilt, 180 - tilt]) {
            final rotated = await _rotateRgbaDegrees(faceData, mw, mh, deg);
            if (rotated == null) continue;
            final part =
                await _runCropOcr(rotated.$1, rotated.$2, rotated.$3, fast: fast);
            if (part.isNotEmpty) merged = _mergeResults(merged, part);
            if (hasRank(merged)) break;
          }
        }
      }

      final box = _quadBounds(polygon);
      return merged
          .map((r) => RecognizedText(
                text: r.text,
                boundingBox: box,
                cornerPoints: polygon,
                confidence: r.confidence,
              ))
          .toList();
    } catch (e, st) {
      debugPrint('OcrService.processPolygonRegion error: $e\n$st');
      return [];
    }
  }

  bool _pointInPolygon(Offset p, List<Offset> poly) {
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final a = poly[i], b = poly[j];
      if ((a.dy > p.dy) != (b.dy > p.dy)) {
        final x = (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx;
        if (p.dx < x) inside = !inside;
      }
    }
    return inside;
  }

  double _polygonTilt(List<Offset> poly) {
    var best = -1.0;
    var angle = 0.0;
    for (var i = 0; i < poly.length; i++) {
      final a = poly[i], b = poly[(i + 1) % poly.length];
      final dx = b.dx - a.dx, dy = b.dy - a.dy;
      final l = dx * dx + dy * dy;
      if (l > best) {
        best = l;
        angle = math.atan2(dy, dx) * 180 / math.pi;
      }
    }
    while (angle <= -90) {
      angle += 180;
    }
    while (angle > 90) {
      angle -= 180;
    }
    return angle;
  }

  Future<(Uint8List, int, int)?> _rotateRgbaDegrees(
      Uint8List data, int w, int h, double deg) async {
    try {
      final frame =
          RotationFrame.rotated(angleDeg: deg, srcW: w.toDouble(), srcH: h.toDouble());
      final dw = frame.destWidthPx, dh = frame.destHeightPx;
      if (dw < 4 || dh < 4) return null;
      final completer = Completer<ui.Image>();
      ui.decodeImageFromPixels(
          data, w, h, ui.PixelFormat.rgba8888, completer.complete);
      final image = await completer.future;
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(
          rec, ui.Rect.fromLTWH(0, 0, dw.toDouble(), dh.toDouble()));
      canvas.translate(dw / 2, dh / 2);
      canvas.rotate(deg * math.pi / 180);
      canvas.drawImage(
          image, Offset(-w / 2, -h / 2), ui.Paint()..filterQuality = ui.FilterQuality.medium);
      final out = await rec.endRecording().toImage(dw, dh);
      final bd = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (bd == null) return null;
      return (bd.buffer.asUint8List(), dw, dh);
    } catch (e) {
      debugPrint('OcrService._rotateRgbaDegrees error: $e');
      return null;
    }
  }

  Uint8List _scaleRgbaNearest(
      Uint8List src, int sw, int sh, int dw, int dh) {
    final out = Uint8List(dw * dh * 4);
    for (var y = 0; y < dh; y++) {
      final sy = (y * sh ~/ dh).clamp(0, sh - 1);
      for (var x = 0; x < dw; x++) {
        final sx = (x * sw ~/ dw).clamp(0, sw - 1);
        final s = (sy * sw + sx) * 4, d = (y * dw + x) * 4;
        out[d] = src[s];
        out[d + 1] = src[s + 1];
        out[d + 2] = src[s + 2];
        out[d + 3] = src[s + 3];
      }
    }
    return out;
  }

  (Uint8List, int, int) _rotateRgba90(
      Uint8List src, int w, int h, int turns) {
    var data = src;
    var cw = w, ch = h;
    for (var t = 0; t < turns; t++) {
      final out = Uint8List(ch * cw * 4);
      for (var y = 0; y < ch; y++) {
        for (var x = 0; x < cw; x++) {
          final s = (y * cw + x) * 4;
          final nx = ch - 1 - y, ny = x;
          final d = (ny * ch + nx) * 4;
          out[d] = data[s];
          out[d + 1] = data[s + 1];
          out[d + 2] = data[s + 2];
          out[d + 3] = data[s + 3];
        }
      }
      data = out;
      final nw = ch;
      ch = cw;
      cw = nw;
    }
    return (data, cw, ch);
  }

  Uint8List _rectifyQuad(Uint8List full, int fullW, int fullH,
      Offset origin, Offset uVec, Offset vVec, int outW, int outH) {
    final out = Uint8List(outW * outH * 4);
    for (var y = 0; y < outH; y++) {
      final v = outH <= 1 ? 0.0 : y / (outH - 1);
      for (var x = 0; x < outW; x++) {
        final u = outW <= 1 ? 0.0 : x / (outW - 1);
        final sx = origin.dx + u * uVec.dx + v * vVec.dx;
        final sy = origin.dy + u * uVec.dy + v * vVec.dy;
        final dst = (y * outW + x) * 4;
        final x0 = sx.floor(), y0 = sy.floor();
        if (x0 < 0 || y0 < 0 || x0 + 1 >= fullW || y0 + 1 >= fullH) {
          out[dst + 3] = 255;
          continue;
        }
        final fx = sx - x0, fy = sy - y0;
        final i00 = (y0 * fullW + x0) * 4;
        final i10 = i00 + 4;
        final i01 = i00 + fullW * 4;
        final i11 = i01 + 4;
        for (var c = 0; c < 3; c++) {
          final top = full[i00 + c] * (1 - fx) + full[i10 + c] * fx;
          final bot = full[i01 + c] * (1 - fx) + full[i11 + c] * fx;
          out[dst + c] = (top * (1 - fy) + bot * fy).round().clamp(0, 255);
        }
        out[dst + 3] = 255;
      }
    }
    return out;
  }

  Uint8List _sliceRows(Uint8List src, int w, int y0, int y1) {
    final h = y1 - y0;
    final out = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      final srcRow = ((y0 + y) * w) * 4;
      final dstRow = (y * w) * 4;
      out.setRange(dstRow, dstRow + w * 4, src, srcRow);
    }
    return out;
  }

  Rect _quadBounds(List<Offset> quad) {
    var x0 = quad[0].dx, x1 = quad[0].dx;
    var y0 = quad[0].dy, y1 = quad[0].dy;
    for (final p in quad) {
      if (p.dx < x0) x0 = p.dx;
      if (p.dx > x1) x1 = p.dx;
      if (p.dy < y0) y0 = p.dy;
      if (p.dy > y1) y1 = p.dy;
    }
    return Rect.fromLTRB(x0, y0, x1, y1);
  }
  Future<List<RecognizedText>> _runCropOcr(
      Uint8List cropped, int rw, int rh, {bool fast = false}) async {
    final input = InputImage.fromBitmap(
      bitmap: cropped,
      width: rw,
      height: rh,
    );
    var merged = await _extractResults(input);
    final binary = _binarizeByBg(cropped, rw, rh);
    var binaryDone = false;
    // 快路径（仅 wall 多边形用）：原图与"高对比二值化"两趟得到的军衔一致
    // 即短路，跳过红/gamma 两趟预处理——多数棋子从 4 趟识别降到 2 趟。
    // 不一致或无唯一军衔则仍走完整 4 趟，难例鲁棒性不变。
    if (fast) {
      final rawRanks = _ranksOf(merged);
      if (rawRanks.length == 1) {
        final binRes = await _extractResults(InputImage.fromBitmap(
          bitmap: binary,
          width: rw,
          height: rh,
        ));
        binaryDone = true;
        merged = _mergeResults(merged, binRes);
        final binRanks = _ranksOf(binRes);
        if (binRanks.length == 1 && binRanks.first == rawRanks.first) {
          return merged;
        }
      } else {
        // raw 没读出唯一军衔时，binary（高对比黑白化）对阴刻彩底彩字最有救场
        // 价值，提前于 red/gamma：读出唯一军衔即返回，省掉多半无效的两趟。
        final binRes = await _extractResults(InputImage.fromBitmap(
          bitmap: binary,
          width: rw,
          height: rh,
        ));
        binaryDone = true;
        merged = _mergeResults(merged, binRes);
        final binRanks = _ranksOf(binRes);
        if (binRanks.length == 1) {
          return merged;
        }
      }
    }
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
      debugPrint('OcrService._runCropOcr preproc failed: $e');
    }
    if (processedRed != null) {
      merged = _mergeResults(
          merged,
          await _extractResults(InputImage.fromBitmap(
            bitmap: processedRed,
            width: rw,
            height: rh,
          )));
    }
    if (processedGamma != null) {
      merged = _mergeResults(
          merged,
          await _extractResults(InputImage.fromBitmap(
            bitmap: processedGamma,
            width: rw,
            height: rh,
          )));
    }
    // High-contrast glyph mask: dominant background -> white, glyph pixels ->
    // black. Embossed white-on-blue ranks are often too low-contrast for the
    // raw crop but read cleanly as black-on-white.
    if (!binaryDone) {
      merged = _mergeResults(
          merged,
          await _extractResults(InputImage.fromBitmap(
            bitmap: binary,
            width: rw,
            height: rh,
          )));
    }
    return merged;
  }

  /// 结果里出现过的"有效军衔"集合（剔除乱码/非军衔文本）。
  Set<Rank> _ranksOf(List<RecognizedText> rs) {
    final out = <Rank>{};
    for (final r in rs) {
      final cleaned = CharDeduction.filterToKnownChars(r.text);
      if (cleaned.isEmpty || !CharDeduction.isValidTextForAnyRank(cleaned)) {
        continue;
      }
      final rk = RankMapping.fromText(cleaned);
      if (rk != Rank.unknown) out.add(rk);
    }
    return out;
  }

  Uint8List _binarizeByBg(Uint8List rgba, int w, int h) {
    final rs = <int>[], gs = <int>[], bs = <int>[];
    for (var i = 0; i < w * h; i += 4) {
      final o = i * 4;
      rs.add(rgba[o]);
      gs.add(rgba[o + 1]);
      bs.add(rgba[o + 2]);
    }
    if (rs.isEmpty) return rgba;
    rs.sort();
    gs.sort();
    bs.sort();
    final m = rs.length ~/ 2;
    final bg = HSVColor.fromRgb(rs[m], gs[m], bs[m]);
    final out = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      final o = i * 4;
      final c = HSVColor.fromRgb(rgba[o], rgba[o + 1], rgba[o + 2]);
      final hueDist = ColorClassifier.hueDistance(c.h, bg.h);
      final isGlare = c.v > 0.85 && c.s < 0.30;
      final isBg = isGlare ||
          (hueDist < 30 &&
              (c.s - bg.s).abs() < 0.28 &&
              (c.v - bg.v).abs() < 0.25);
      final v = isBg ? 255 : 0;
      out[o] = v;
      out[o + 1] = v;
      out[o + 2] = v;
      out[o + 3] = 255;
    }
    return out;
  }

  Future<List<RecognizedText>> _regionRotatedPass(
      ui.Image image, int x0, int y0, int rw, int rh, double angleDeg) async {
    try {
      final frame = RotationFrame.rotated(
          angleDeg: angleDeg, srcW: rw.toDouble(), srcH: rh.toDouble());
      final rgba = await _rotateRgba(
          image, image.width, image.height,
          Rect.fromLTWH(x0.toDouble(), y0.toDouble(), rw.toDouble(), rh.toDouble()),
          angleDeg, frame);
      if (rgba == null) return [];
      final dW = frame.destWidthPx, dH = frame.destHeightPx;
      var res = await _extractResults(
          InputImage.fromBitmap(bitmap: rgba, width: dW, height: dH));
      Uint8List? processedRed;
      Uint8List? processedGamma;
      try {
        final preproc = await Future.wait([
          Future(() => ImageProcessor.fullPreprocessRed(rgba, dW, dH)),
          Future(() => ImageProcessor.fullPreprocessGamma(rgba, dW, dH, gamma: 0.4)),
        ]);
        processedRed = preproc[0];
        processedGamma = preproc[1];
      } catch (e) {
        debugPrint('OcrService: rotated-$angleDeg preproc failed: $e');
      }
      if (processedRed != null) {
        res = _mergeResults(res, await _extractResults(InputImage.fromBitmap(
            bitmap: processedRed, width: dW, height: dH)));
      }
      if (processedGamma != null) {
        res = _mergeResults(res, await _extractResults(InputImage.fromBitmap(
            bitmap: processedGamma, width: dW, height: dH)));
      }
      final off = Offset(x0.toDouble(), y0.toDouble());
      return res.map((r) {
        Offset toOriginal(Offset p) => frame.destToSrc(p) + off;
        List<Offset>? mapOffsets(List<Offset>? src) =>
            src?.map(toOriginal).toList();
        return RecognizedText(
          text: r.text,
          boundingBox: frame.destRectToSrc(r.boundingBox).shift(off),
          cornerPoints: mapOffsets(r.cornerPoints),
          confidence: r.confidence,
          elementCorners: r.elementCorners
              ?.map(mapOffsets)
              .whereType<List<Offset>>()
              .toList(),
        );
      }).toList();
    } catch (e) {
      debugPrint('OcrService: region rotate-$angleDeg failed: $e');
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
