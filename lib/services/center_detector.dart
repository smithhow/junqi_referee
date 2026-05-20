import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter/foundation.dart';

/// 基于参考帧对比的变化检测结果
class CenterDetection {
  /// 是否检测到物体（中心区域与参考帧有明显变化）
  final bool objectDetected;

  /// 中心区域发生变化（与参考帧差异 > 阈值）的像素占比
  final double changedRatio;

  /// 中心区域平均像素变化幅度 (0~255)
  final double avgChange;

  /// 中心区域平均亮度 (0~255，与旧版兼容)
  final double centerAvgBrightness;

  /// 全局平均亮度 (0~255，与旧版兼容)
  final double overallAvgBrightness;

  /// 中心区域暗像素占比（纯亮度法，作为参考/对比）
  final double centerDarkRatio;

  const CenterDetection({
    required this.objectDetected,
    required this.changedRatio,
    required this.avgChange,
    required this.centerAvgBrightness,
    required this.overallAvgBrightness,
    required this.centerDarkRatio,
  });
}

/// 镜头中央变化检测器
///
/// 原理：检测开始前先拍一张"净空"参考帧。之后每帧与参考帧对比
/// 中心区域（中央 40%），如果差异超过阈值，判定为有棋子遮挡。
///
/// 优势：
/// - 适应任何光照条件（白天/夜晚/室内/室外）
/// - 棋子颜色不影响检测（白棋在白天也能检出）
/// - 不需要"暗像素"假设，靠"变化"而非"变暗"
class CenterDetector {
  /// 参考帧的中心区域灰度像素数据
  Uint8List? _referenceCenter;

  /// 参考帧的中心区域尺寸（采样后）
  int _refSampleW = 0;
  int _refSampleH = 0;

  /// 原始图像宽高（用于坐标计算）
  int _refOrigW = 0;
  int _refOrigH = 0;

  /// 单个像素灰度差值超过此值视为"变化了"
  /// 范围 0~255
  double _pixelChangeThreshold = 30.0;

  /// 中心区域变化像素占比超过此值视为"有物体"
  double _changeRatioThreshold = 0.20; // 20%

  /// 是否已设置参考帧
  bool get hasReference => _referenceCenter != null;

  /// 清除参考帧
  void clearReference() {
    _referenceCenter = null;
    _refSampleW = 0;
    _refSampleH = 0;
  }

  /// 从文件中设置参考帧
  /// 返回 true 表示成功
  Future<bool> setReferenceFromPath(String imagePath) async {
    try {
      final file = File(imagePath);
      if (!await file.exists()) {
        debugPrint('ChangeDetector: reference file not found: $imagePath');
        return false;
      }

      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;

      final byteData =
          await image.toByteData(format: ImageByteFormat.rawRgba);
      if (byteData == null) {
        debugPrint('ChangeDetector: reference byteData is null');
        return false;
      }

      _extractAndStoreReference(
          byteData.buffer.asUint8List(), image.width, image.height);
      debugPrint(
          'ChangeDetector: reference set (${image.width}x${image.height})');
      return true;
    } catch (e, st) {
      debugPrint('ChangeDetector.setReferenceFromPath error: $e\n$st');
      return false;
    }
  }

  /// 从缓冲区提取中心区域并存储为参考帧
  void _extractAndStoreReference(
      Uint8List buffer, int width, int height) {
    _refOrigW = width;
    _refOrigH = height;

    final centerLeft = (width * 0.30).round();
    final centerTop = (height * 0.30).round();
    final centerRight = (width * 0.70).round();
    final centerBottom = (height * 0.70).round();

    // 采样（每 2 像素取 1）
    final sampleW = ((centerRight - centerLeft) / 2).ceil();
    final sampleH = ((centerBottom - centerTop) / 2).ceil();
    _refSampleW = sampleW;
    _refSampleH = sampleH;

    _referenceCenter = Uint8List(sampleW * sampleH);

    int idx = 0;
    for (int y = centerTop; y < centerBottom; y += 2) {
      for (int x = centerLeft; x < centerRight; x += 2) {
        final pi = (y * width + x) * 4;
        if (pi + 2 >= buffer.length) {
          _referenceCenter![idx++] = 0;
          continue;
        }
        // 存储为灰度（单字节）
        final r = buffer[pi];
        final g = buffer[pi + 1];
        final b = buffer[pi + 2];
        _referenceCenter![idx++] =
            ((r + g + b) / 3).round(); // 0~255 灰度
      }
    }
  }

  /// 检测当前帧（与参考帧对比中心区域）
  CenterDetection detectFromBuffer(Uint8List buffer, int width, int height) {
    final centerLeft = (width * 0.30).round();
    final centerTop = (height * 0.30).round();
    final centerRight = (width * 0.70).round();
    final centerBottom = (height * 0.70).round();

    // ---- 1. 变化检测（与参考帧对比） ----
    int changedPixels = 0;
    int totalCompared = 0;
    double changeSum = 0;

    if (_referenceCenter != null) {
      // 如果分辨率不同，需要重新采样匹配
      // 简单方案：跳过分辨率不匹配的情况，归零变化
      final curSampleW = ((centerRight - centerLeft) / 2).ceil();
      final curSampleH = ((centerBottom - centerTop) / 2).ceil();

      if (curSampleW == _refSampleW && curSampleH == _refSampleH) {
        int refIdx = 0;
        for (int y = centerTop; y < centerBottom; y += 2) {
          for (int x = centerLeft; x < centerRight; x += 2) {
            final pi = (y * width + x) * 4;
            if (pi + 2 >= buffer.length || refIdx >= _referenceCenter!.length) {
              refIdx++;
              continue;
            }
            final r = buffer[pi];
            final g = buffer[pi + 1];
            final b = buffer[pi + 2];
            final curGray = ((r + g + b) / 3).round();
            final refGray = _referenceCenter![refIdx];
            final diff = (curGray - refGray).abs();

            changeSum += diff;
            if (diff > _pixelChangeThreshold) {
              changedPixels++;
            }
            totalCompared++;
            refIdx++;
          }
        }
      } else {
        debugPrint(
            'ChangeDetector: resolution mismatch ref=${_refSampleW}x$_refSampleH cur=${curSampleW}x$curSampleH');
      }
    }

    final changedRatio = totalCompared > 0
        ? changedPixels / totalCompared
        : 0.0;
    final avgChange = totalCompared > 0
        ? changeSum / totalCompared
        : 0.0;

    // ---- 2. 亮度数据（兼容旧版 & 辅助判断） ----
    int darkCenterPixels = 0;
    int totalCenterPixels = 0;
    double centerBrightnessSum = 0;

    for (int y = centerTop; y < centerBottom; y += 2) {
      for (int x = centerLeft; x < centerRight; x += 2) {
        final idx = (y * width + x) * 4;
        if (idx + 2 >= buffer.length) continue;
        final r = buffer[idx];
        final g = buffer[idx + 1];
        final b = buffer[idx + 2];
        final brightness = (r + g + b) / 3;
        centerBrightnessSum += brightness;
        if (brightness < 60) darkCenterPixels++;
        totalCenterPixels++;
      }
    }

    final centerDarkRatio = totalCenterPixels > 0
        ? darkCenterPixels / totalCenterPixels
        : 0.0;
    final centerAvgBrightness = totalCenterPixels > 0
        ? centerBrightnessSum / totalCenterPixels
        : 255.0;

    // 全局亮度（仅用于异常检测）
    int overallPixels = 0;
    double overallBrightnessSum = 0;
    for (int i = 0; i < buffer.length; i += 8 * 4) {
      if (i + 2 >= buffer.length) break;
      final r = buffer[i];
      final g = buffer[i + 1];
      final b = buffer[i + 2];
      overallBrightnessSum += (r + g + b) / 3;
      overallPixels++;
    }
    final overallAvgBrightness =
        overallPixels > 0 ? overallBrightnessSum / overallPixels : 255.0;

    // ---- 3. 综合判定 ----
    final bool objectDetected;
    if (_referenceCenter != null) {
      // 有参考帧：基于变化像素占比
      // changedRatio > 20% → 有物体（avgChange 计算的是全平均，
      // 噪声即可达 25+，不用作判定条件）
      objectDetected = changedRatio > _changeRatioThreshold;
      debugPrint(
        'ChangeDetector: changed=$changedRatio changeAvg=$avgChange '
        'width=${_refSampleW} dark=$centerDarkRatio bright=$centerAvgBrightness '
        '→ ${objectDetected ? "DETECTED" : "clear"}',
      );
    } else {
      // 无参考帧：退化为旧的亮度法（保持兼容）
      objectDetected = centerDarkRatio > 0.55 &&
          overallAvgBrightness > 15.0;
    }

    return CenterDetection(
      objectDetected: objectDetected,
      changedRatio: changedRatio,
      avgChange: avgChange,
      centerAvgBrightness: centerAvgBrightness,
      overallAvgBrightness: overallAvgBrightness,
      centerDarkRatio: centerDarkRatio,
    );
  }

  /// 从文件加载并检测（与旧接口兼容）
  Future<CenterDetection?> detectFromPath(String imagePath) async {
    try {
      final file = File(imagePath);
      if (!await file.exists()) {
        debugPrint('ChangeDetector: file not found: $imagePath');
        return null;
      }

      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;

      final byteData =
          await image.toByteData(format: ImageByteFormat.rawRgba);
      if (byteData == null) {
        debugPrint('ChangeDetector: byteData is null');
        return null;
      }

      return detectFromBuffer(
          byteData.buffer.asUint8List(), image.width, image.height);
    } catch (e, st) {
      debugPrint('ChangeDetector.detectFromPath error: $e\n$st');
      return null;
    }
  }

  void dispose() {
    clearReference();
  }
}
