import 'dart:io';
import 'dart:ui';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';

/// 物理接缝检测结果。
/// 统一用一条直线表示，start→end 贯穿整个扫描区域，支持任意角度。
class SeamLine {
  final Offset start;
  final Offset end;

  /// true = 缝线大致水平（上下排列棋子），false = 垂直或斜向缝线。
  final bool isHorizontal;

  /// 接缝强度（约 0~1.5，色相差与亮度差的加权组合），用于评估检测可信度。
  final double gradientStrength;

  const SeamLine({
    required this.start,
    required this.end,
    this.isHorizontal = false,
    this.gradientStrength = 0,
  });

  /// 缝线方向（start→end 单位向量）。
  Offset get direction {
    final d = end - start;
    final len = d.distance;
    if (len < 0.001) return const Offset(1, 0);
    return Offset(d.dx / len, d.dy / len);
  }

  /// 点在接缝线的哪一侧（叉积，任意角度通用）。
  /// 注意：本函数只保证"同侧同号、异侧异号"，不保证绝对符号约定；
  /// 调用方（_isOnOwnSideOfSeam）以参考点比对待判定点，符号自消。
  double sideOf(Offset point) {
    final dir = direction;
    final rel = point - start;
    return dir.dx * rel.dy - dir.dy * rel.dx;
  }

  /// 遗留接口：轴对齐缝线的分割坐标（垂直缝返回 x，水平缝返回 y）。
  /// 斜向缝线时该值仅为近似，仅供调试图画线使用。
  double get splitValue => isHorizontal ? start.dy : start.dx;

  @override
  String toString() {
    return 'SeamLine(${isHorizontal ? "H" : "V/斜"} '
        '$start→$end strength=${gradientStrength.toStringAsFixed(3)})';
  }
}

/// 物理接缝检测器（任意角度版）。
///
/// 几何依据：棋子"长边相接"时，接缝 ≈ 两中心连线的垂直线。
/// 算法：
/// 1. 取两锚点（优先"跨缝同头"字符中心，否则框中心），得连线向量 V；
/// 2. 沿 V 在中点 ±带宽内做一维扫描；
/// 3. 每个候选位置取 V 两侧小方块的中位色对比，梯度峰值即接缝；
/// 4. 缝线过峰值点、方向垂直于 V，长度覆盖扫描区域。
class SeamDetector {
  /// 搜索带宽：以锚点连线中点为基准，沿 V 向两侧扩展。
  static const double _minSearchBandHalf = 15.0;
  static const double _maxSearchBandHalf = 150.0;
  static const double _searchBandRatio = 0.25;

  /// 最小可信接缝强度。低于此值说明接缝不明显，调用方应回退几何兜底。
  static const double minTrustworthyStrength = 0.15;

  /// 检测两颗棋子之间的物理接缝。
  /// [anchor1]/[anchor2]：可选的"跨缝同头"字符中心。
  /// 提供时扫描轴与中点均以字符对为准（单字缺字场景更准）；
  /// 未提供时退回 box 中心。
  Future<SeamLine?> detect({
    required String imagePath,
    required Rect box1,
    required Rect box2,
    Rect? fullScanArea,
    Offset? anchor1,
    Offset? anchor2,
  }) async {
    final a = anchor1 ?? box1.center;
    final b = anchor2 ?? box2.center;
    final v = b - a;
    final dist = v.distance;
    if (dist < 20) {
      debugPrint('SeamDetector: anchors too close (${dist.toStringAsFixed(1)} px)');
      return null;
    }
    final vHat = Offset(v.dx / dist, v.dy / dist);
    final sHat = Offset(-vHat.dy, vHat.dx); // 缝线方向 = 连线垂直方向
    final mid = Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);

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

      final band = (dist * _searchBandRatio)
          .clamp(_minSearchBandHalf, _maxSearchBandHalf);
      // 两侧采样块半宽：随棋子间距缩放（约 15% 中心距）
      final patchHalf = (dist * 0.15).clamp(6.0, 28.0);

      double bestT = 0;
      double maxStrength = 0;
      for (double t = -band; t <= band; t += 2.0) {
        final p = Offset(mid.dx + vHat.dx * t, mid.dy + vHat.dy * t);
        final pA = Offset(
            p.dx - vHat.dx * patchHalf, p.dy - vHat.dy * patchHalf);
        final pB = Offset(
            p.dx + vHat.dx * patchHalf, p.dy + vHat.dy * patchHalf);
        final medA = _medianColorNear(
            buffer, width, height, pA, patchHalf.round());
        final medB = _medianColorNear(
            buffer, width, height, pB, patchHalf.round());
        if (medA.count < 5 || medB.count < 5) continue;
        final strength = _seamStrength(medA, medB);
        if (strength > maxStrength) {
          maxStrength = strength;
          bestT = t;
        }
      }

      if (maxStrength < minTrustworthyStrength) {
        debugPrint('SeamDetector: seam too weak ($maxStrength) '
            'axis=(${vHat.dx.toStringAsFixed(2)},${vHat.dy.toStringAsFixed(2)})');
        return null;
      }

      final pBest = Offset(mid.dx + vHat.dx * bestT, mid.dy + vHat.dy * bestT);
      double halfLen = 300;
      if (fullScanArea != null) {
        halfLen = math.max(fullScanArea.width, fullScanArea.height) / 2 + 20;
      }
      var s0 = Offset(pBest.dx - sHat.dx * halfLen, pBest.dy - sHat.dy * halfLen);
      var s1 = Offset(pBest.dx + sHat.dx * halfLen, pBest.dy + sHat.dy * halfLen);
      // 排序 start/end：近水平缝 start 在左，近垂直缝 start 在上。
      // 保证轴对齐场景下与旧版 splitValue/sideOf 行为一致。
      final isHorizontalSeam = sHat.dx.abs() >= sHat.dy.abs();
      if (isHorizontalSeam) {
        if (s0.dx > s1.dx) {
          final tmp = s0; s0 = s1; s1 = tmp;
        }
      } else {
        if (s0.dy > s1.dy) {
          final tmp = s0; s0 = s1; s1 = tmp;
        }
      }

      debugPrint('SeamDetector: seam at t=${bestT.toStringAsFixed(1)} '
          'strength=${maxStrength.toStringAsFixed(3)} $s0→$s1');
      return SeamLine(
        start: s0,
        end: s1,
        isHorizontal: isHorizontalSeam,
        gradientStrength: maxStrength,
      );
    } catch (e, st) {
      debugPrint('SeamDetector.detect error: $e\n$st');
      return null;
    }
  }

  /// 点 [p] 周边正方形窗口（半宽 [half]）的 HSV 中位色（过滤反光/过曝）。
  _MedianColor _medianColorNear(
      Uint8List buffer, int width, int height, Offset p, int half) {
    final hues = <double>[];
    final sats = <double>[];
    final vals = <double>[];
    final x0 = (p.dx - half).round().clamp(0, width - 1);
    final x1 = (p.dx + half).round().clamp(0, width - 1);
    final y0 = (p.dy - half).round().clamp(0, height - 1);
    final y1 = (p.dy + half).round().clamp(0, height - 1);
    for (int y = y0; y <= y1; y += 2) {
      for (int x = x0; x <= x1; x += 2) {
        final idx = (y * width + x) * 4;
        if (idx + 3 >= buffer.length) continue;
        final hsv = _rgbToHsv(buffer[idx], buffer[idx + 1], buffer[idx + 2]);
        if (_isGlareOrOverexposed(hsv.v, hsv.s)) continue;
        hues.add(hsv.h);
        sats.add(hsv.s);
        vals.add(hsv.v);
      }
    }
    return _medianColorFrom(hues, sats, vals);
  }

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

    final sMin = math.min(a.s, b.s);
    return deltaH * sMin + deltaV * 0.5;
  }
}

/// 一个采样窗口的 HSV 中位颜色。
class _MedianColor {
  final double h;
  final double s;
  final double v;
  final int count;
  const _MedianColor(this.h, this.s, this.v, this.count);
}
