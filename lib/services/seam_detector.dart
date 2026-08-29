import 'dart:io';
import 'dart:ui';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';

/// 物理接缝检测结果。
/// 统一用一条直线表示，start→end 贯穿整个扫描区域。
class SeamLine {
  final Offset start;
  final Offset end;

  /// true = 水平分割线（上下排列棋子），false = 垂直分割线（左右排列）
  final bool isHorizontal;

  /// 接缝强度（约 0~1.5，色相差与亮度差的加权组合），用于评估检测可信度。
  final double gradientStrength;

  const SeamLine({
    required this.start,
    required this.end,
    this.isHorizontal = false,
    this.gradientStrength = 0,
  });

  /// 点在接缝线的哪一侧。
  /// 返回值 < 0：在"起点侧"；> 0：在"终点侧"；≈ 0：在线上。
  /// 对于垂直线（左右排列）：左侧为负，右侧为正。
  /// 对于水平线（上下排列）：上方为负，下方为正。
  double sideOf(Offset point) {
    if (isHorizontal) {
      return point.dy - start.dy;
    }
    return point.dx - start.dx;
  }

  /// 返回分割坐标（垂直线返回 x，水平线返回 y）。
  double get splitValue => isHorizontal ? start.dy : start.dx;

  @override
  String toString() {
    return 'SeamLine(${isHorizontal ? "H" : "V"} split=$splitValue strength=${gradientStrength.toStringAsFixed(3)})';
  }
}

/// 物理接缝检测器。
/// 原理：在两个文字框之间的带状区域，沿垂直方向（对左右排列）或
/// 水平方向（对上下排列）扫描，找亮度梯度突变最大的位置。
/// 即使两颗棋子底色相同，接缝处也通常有一条暗线（物理缝隙/阴影）。
class SeamDetector {
  /// 搜索带宽（像素）：以两框中心连线中点为基准，向两侧扩展此范围搜索接缝。
  /// 动态调整：基于两棋子中心距离的 10%，最小 15 像素，最大 150 像素
  static const double _minSearchBandHalfWidth = 15.0;
  static const double _maxSearchBandHalfWidth = 150.0;
  static const double _searchBandRatio = 0.10; // 两子距离的 10%

  /// 最小可信接缝强度。低于此值说明接缝不明显，应回退到几何中点。
  /// 强度 = 色相差(0~1) × 色相可信度(0~1) + 亮度差(0~1) × 0.5，范围约 0~1.5。
  static const double minTrustworthyStrength = 0.15;

  /// 检测两颗棋子之间的物理接缝。
  /// [imagePath] 原始图像路径。
  /// [box1] 第一颗棋子的文字框（或子块扫描区）。
  /// [box2] 第二颗棋子的文字框。
  /// [fullScanArea] 包含两颗棋子的完整扫描区域（用于限制接缝线长度）。
  /// 返回接缝线，如果检测失败则返回 null。
  Future<SeamLine?> detect({
    required String imagePath,
    required Rect box1,
    required Rect box2,
    Rect? fullScanArea,
  }) async {
    final c1 = box1.center;
    final c2 = box2.center;
    final midX = (c1.dx + c2.dx) / 2;
    final midY = (c1.dy + c2.dy) / 2;
    final dx = c2.dx - c1.dx;
    final dy = c2.dy - c1.dy;

    final isHorizontal = dy.abs() > dx.abs();
    debugPrint('SeamDetector: c1=$c1 c2=$c2 mid=($midX,$midY) '
        'isHorizontal=$isHorizontal');

    try {
      final file = File(imagePath);
      if (!await file.exists()) return null;

      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final byteData = await image.toByteData(format: ImageByteFormat.rawRgba);
      if (byteData == null) return null;

      final buffer = byteData.buffer.asUint8List();
      final width = image.width;
      final height = image.height;

      if (isHorizontal) {
        // 上下排列：水平分割线 y = splitY
        return _detectHorizontalSeam(buffer, width, height, midY, fullScanArea);
      } else {
        // 左右排列：垂直分割线 x = splitX（最常见）
        return _detectVerticalSeam(buffer, width, height, midX, fullScanArea);
      }
    } catch (e, st) {
      debugPrint('SeamDetector.detect error: $e\n$st');
      return null;
    }
  }

  /// 垂直分割线检测（左右排列的棋子）。
  /// 以 [initialX] 为中点，在 ±searchBandHalfWidth 范围内扫描每一列，
  /// 找列间亮度梯度最大的位置。
  Future<SeamLine?> _detectVerticalSeam(
    Uint8List buffer, int width, int height,
    double initialX, Rect? scanArea,
  ) async {
    // 动态计算搜索带宽：基于图像对角线长度的 10%
    final diagonal = math.sqrt(width * width + height * height);
    final searchBandHalfWidth = (_searchBandRatio * diagonal)
        .clamp(_minSearchBandHalfWidth, _maxSearchBandHalfWidth);
    
    final x0 = (initialX - searchBandHalfWidth).round().clamp(0, width - 1);
    final x1 = (initialX + searchBandHalfWidth).round().clamp(0, width - 1);
    final yTop = scanArea != null ? scanArea.top.round().clamp(0, height - 1) : (height * 0.2).round();
    final yBot = scanArea != null ? scanArea.bottom.round().clamp(0, height - 1) : (height * 0.8).round();
    final bandHeight = yBot - yTop;
    if (bandHeight < 10 || x1 <= x0) {
      debugPrint('SeamDetector: vertical scan area too small');
      return null;
    }

    double bestX = initialX;
    double maxStrength = 0;

    _MedianColor? prevCol;
    for (int x = x0; x < x1; x++) {
      // 取 x 列与 x+1 列的中位颜色（复用上一轮的右列，避免重复采样）
      final left = prevCol ?? _medianColorOfColumn(buffer, width, height, x, yTop, yBot);
      final right = _medianColorOfColumn(buffer, width, height, x + 1, yTop, yBot);
      prevCol = right;

      if (left.count < 5 || right.count < 5) continue;

      final strength = _seamStrength(left, right);
      if (strength > maxStrength) {
        maxStrength = strength;
        bestX = x.toDouble();
      }
    }

    if (maxStrength < minTrustworthyStrength) {
      debugPrint('SeamDetector: vertical seam too weak (strength=$maxStrength), '
          'fallback to geometric midpoint');
      return null;
    }

    debugPrint('SeamDetector: vertical seam at x=$bestX '
        'strength=${maxStrength.toStringAsFixed(3)} (search $x0~$x1)');

    final y0 = scanArea?.top ?? 0;
    final y1 = scanArea?.bottom ?? height.toDouble();

    return SeamLine(
      start: Offset(bestX, y0),
      end: Offset(bestX, y1),
      isHorizontal: false,
      gradientStrength: maxStrength,
    );
  }

  /// 水平分割线检测（上下排列的棋子）。
  /// 以 [initialY] 为中点，在 ±searchBandHalfWidth 范围内扫描每一行，
  /// 找行间亮度梯度最大的位置。
  Future<SeamLine?> _detectHorizontalSeam(
    Uint8List buffer, int width, int height,
    double initialY, Rect? scanArea,
  ) async {
    // 动态计算搜索带宽：基于图像对角线长度的 10%
    final diagonal = math.sqrt(width * width + height * height);
    final searchBandHalfWidth = (_searchBandRatio * diagonal)
        .clamp(_minSearchBandHalfWidth, _maxSearchBandHalfWidth);

    final y0 = (initialY - searchBandHalfWidth).round().clamp(0, height - 1);
    final y1 = (initialY + searchBandHalfWidth).round().clamp(0, height - 1);
    final xLeft = scanArea != null ? scanArea.left.round().clamp(0, width - 1) : (width * 0.2).round();
    final xRight = scanArea != null ? scanArea.right.round().clamp(0, width - 1) : (width * 0.8).round();
    final bandWidth = xRight - xLeft;
    if (bandWidth < 10 || y1 <= y0) {
      debugPrint('SeamDetector: horizontal scan area too small');
      return null;
    }

    double bestY = initialY;
    double maxStrength = 0;

    _MedianColor? prevRow;
    for (int y = y0; y < y1; y++) {
      // 取 y 行与 y+1 行的中位颜色（复用上一轮的下一行，避免重复采样）
      final top = prevRow ?? _medianColorOfRow(buffer, width, height, y, xLeft, xRight);
      final bottom = _medianColorOfRow(buffer, width, height, y + 1, xLeft, xRight);
      prevRow = bottom;

      if (top.count < 5 || bottom.count < 5) continue;

      final strength = _seamStrength(top, bottom);
      if (strength > maxStrength) {
        maxStrength = strength;
        bestY = y.toDouble();
      }
    }

    if (maxStrength < minTrustworthyStrength) {
      debugPrint('SeamDetector: horizontal seam too weak (strength=$maxStrength), '
          'fallback to geometric midpoint');
      return null;
    }

    debugPrint('SeamDetector: horizontal seam at y=$bestY '
        'strength=${maxStrength.toStringAsFixed(3)} (search $y0~$y1)');

    final x0 = scanArea?.left ?? 0;
    final x1 = scanArea?.right ?? width.toDouble();

    return SeamLine(
      start: Offset(x0, bestY),
      end: Offset(x1, bestY),
      isHorizontal: true,
      gradientStrength: maxStrength,
    );
  }

  // ===================================================================
  // 颜色辅助：RGB→HSV、中位颜色、接缝强度
  // ===================================================================

  /// RGB → HSV（h 0~360，s 0~1，v 0~1）。
  ({double h, double s, double v}) _rgbToHsv(int r, int g, int b) {
    final rd = r / 255.0, gd = g / 255.0, bd = b / 255.0;
    final maxC = math.max(rd, math.max(gd, bd));
    final minC = math.min(rd, math.min(gd, bd));
    final delta = maxC - minC;
    double h = 0;
    if (delta > 0) {
      if (maxC == rd) {
        h = 60 * (((gd - bd) / delta) % 6);
      } else if (maxC == gd) {
        h = 60 * (((bd - rd) / delta) + 2);
      } else {
        h = 60 * ((rd - gd) / delta + 4);
      }
    }
    if (h < 0) h += 360;
    final s = maxC == 0 ? 0.0 : delta / maxC;
    return (h: h, s: s, v: maxC);
  }

  /// 反光/过曝判定：接近纯白的高光点不包含有效颜色信息。
  bool _isGlareOrOverexposed(double v, double s) {
    if (v > 0.92) return true;             // 过曝（接近纯白）
    if (v > 0.85 && s < 0.15) return true; // 镜面反光（高亮低饱和）
    return false;
  }

  /// 取一列（垂直方向）像素的中位颜色，过滤反光/过曝后。
  _MedianColor _medianColorOfColumn(
      Uint8List buffer, int width, int height, int x, int yTop, int yBot) {
    final hues = <double>[];
    final sats = <double>[];
    final vals = <double>[];
    for (int y = yTop; y < yBot; y += 2) {
      final idx = (y * width + x) * 4;
      if (idx + 3 >= buffer.length) continue;
      final hsv = _rgbToHsv(buffer[idx], buffer[idx + 1], buffer[idx + 2]);
      if (_isGlareOrOverexposed(hsv.v, hsv.s)) continue;
      hues.add(hsv.h);
      sats.add(hsv.s);
      vals.add(hsv.v);
    }
    return _medianColorFrom(hues, sats, vals);
  }

  /// 取一行（水平方向）像素的中位颜色，过滤反光/过曝后。
  _MedianColor _medianColorOfRow(
      Uint8List buffer, int width, int height, int y, int xLeft, int xRight) {
    final hues = <double>[];
    final sats = <double>[];
    final vals = <double>[];
    for (int x = xLeft; x < xRight; x += 2) {
      final idx = (y * width + x) * 4;
      if (idx + 3 >= buffer.length) continue;
      final hsv = _rgbToHsv(buffer[idx], buffer[idx + 1], buffer[idx + 2]);
      if (_isGlareOrOverexposed(hsv.v, hsv.s)) continue;
      hues.add(hsv.h);
      sats.add(hsv.s);
      vals.add(hsv.v);
    }
    return _medianColorFrom(hues, sats, vals);
  }

  /// 由各通道样本值求中位颜色（各自排序取中位数）。
  _MedianColor _medianColorFrom(
      List<double> hues, List<double> sats, List<double> vals) {
    if (hues.isEmpty) return const _MedianColor(0, 0, 0, 0);
    hues.sort();
    sats.sort();
    vals.sort();
    final mid = hues.length ~/ 2;
    return _MedianColor(hues[mid], sats[mid], vals[mid], hues.length);
  }

  /// 接缝强度：色相差（异色棋子）与亮度差（同色棋子阴影）的加权组合。
  /// 色相只在两侧都有足够饱和度时才可信（低饱和 = 灰白，色相无意义）。
  double _seamStrength(_MedianColor a, _MedianColor b) {
    double dh = (a.h - b.h).abs();
    if (dh > 180) dh = 360 - dh;
    final deltaH = dh / 180.0; // 0~1

    final deltaV = (a.v - b.v).abs(); // 0~1

    final sMin = math.min(a.s, b.s); // 色相可信度随两侧最小饱和度增长
    return deltaH * sMin + deltaV * 0.5;
  }
}

/// 一列/一行像素的中位颜色。
class _MedianColor {
  final double h;
  final double s;
  final double v;
  final int count;
  const _MedianColor(this.h, this.s, this.v, this.count);
}
