import 'dart:math' as math;
import 'dart:typed_data';

/// 灰度图上的梯度场。
///
/// [lineAngleDeg] 是**边缘/线段自身的方向**（不是梯度方向），取值 [0,180)。
/// 惯例：梯度方向 = atan2(gy,gx)；线段方向 = 梯度方向 + 90°。
/// 之所以存线段方向，是因为后续"找平行线"关心的是线本身的方向。
class Gradients {
  final Float32List mag;
  final Float32List lineAngleDeg;
  const Gradients(this.mag, this.lineAngleDeg);
}

/// RGBA -> 灰度（0.299R + 0.587G + 0.114B）。
Float32List toGray(Uint8List rgba, int w, int h) {
  final g = Float32List(w * h);
  for (var i = 0; i < w * h; i++) {
    final o = i * 4;
    g[i] = 0.299 * rgba[o] + 0.587 * rgba[o + 1] + 0.114 * rgba[o + 2];
  }
  return g;
}

/// Sobel 梯度。边界一圈留 0（不参与后续统计）。
Gradients sobelGradients(Float32List gray, int w, int h) {
  final mag = Float32List(w * h);
  final ang = Float32List(w * h);
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      final gx = -gray[i - w - 1] - 2 * gray[i - 1] - gray[i + w - 1] +
          gray[i - w + 1] + 2 * gray[i + 1] + gray[i + w + 1];
      final gy = -gray[i - w - 1] - 2 * gray[i - w] - gray[i - w + 1] +
          gray[i + w - 1] + 2 * gray[i + w] + gray[i + w + 1];
      mag[i] = math.sqrt(gx * gx + gy * gy).toDouble();
      // 线段方向 = 梯度方向 + 90°
      var a = math.atan2(gy, gx) * 180.0 / math.pi + 90.0;
      a = a % 180.0;
      if (a < 0) a += 180.0;
      ang[i] = a;
    }
  }
  return Gradients(mag, ang);
}

/// 一条直线（Hesse 法式）：`x·cos(normalDeg) + y·sin(normalDeg) = rho`。
///
/// `normalDeg` 是**法线**方向（`[0,180)`），不是线段自身方向。
/// 之所以存法线角：法式里 φ 就是法线角，存它下游才能直接用标准公式
/// （求交、求两线夹角），不必到处做 +90° 换算。
///
/// 之所以用法式而非"两点式"：**平行性**在这里是"法线角相同、rho 不同"，
/// 判断与分组都极简，正好对应"两条平行线"这个判据。
class LineSegment {
  final double normalDeg;
  final double rho;
  final int support;
  const LineSegment({required this.normalDeg, required this.rho, required this.support});

  @override
  String toString() =>
      'Line(法线=${normalDeg.toStringAsFixed(0)}°, ρ=${rho.toStringAsFixed(0)}, n=$support)';
}

/// 从梯度场提取直线段。
///
/// 算法：
/// 1. 把梯度像素按**线段自身方向**（`g.lineAngleDeg`）分到 [orientBins] 个角度桶
/// 2. 每个桶取其**法线**方向 `φ = 桶中心线角 + 90°`，沿法线做 rho 投影直方图
///    （桶宽 [rhoBinPx]），`rho = x·cos φ + y·sin φ`
/// 3. 直方图中高于 [minSupport] 的局部极大值即一条线
///
/// 关键：**投影必须沿法线，不是沿线段自身方向**。若用线段方向，
/// 竖直线段会得到 `rho ≈ y`，整条边沿自身摊开，永远凑不满 [minSupport]。
///
/// 这是"按方向分桶的 Hough"，比通用 Hough 简单得多，且天然给出平行线分组
/// （同桶 = 同法线角 = 平行）。
List<LineSegment> detectLines(
  Gradients g,
  int w,
  int h, {
  int orientBins = 36,
  double magThreshold = 64,
  int rhoBinPx = 3,
  int minSupport = 24,
}) {
  final binDeg = 180.0 / orientBins;
  // rho 范围 [-(w+h), w+h]
  final rhoOffset = w + h;
  final rhoBins = 2 * (w + h) ~/ rhoBinPx + 2;
  final hist = List<Int32List>.generate(
      orientBins, (_) => Int32List(rhoBins), growable: false);

  // 每个桶的**法线角**：桶中心线角 + 90°，再取模到 [0,180)。
  //
  // 取模不可省：若保留 φ=182.5° 而只把存储的 normalDeg 取模成 2.5°，
  // 则 rho 由 cos(182.5)=-cos(2.5) 算出（≈ -x），与 normalDeg=2.5° 不自洽
  // （法式要求 rho≈+x）。**投影角与存储角必须是同一个值。**
  final normalDegOfBin = List<double>.generate(
      orientBins, (b) => ((b + 0.5) * binDeg + 90.0) % 180.0);
  final cosN = List<double>.generate(orientBins, (b) {
    final phi = normalDegOfBin[b] * math.pi / 180.0;
    return math.cos(phi);
  });
  final sinN = List<double>.generate(orientBins, (b) {
    final phi = normalDegOfBin[b] * math.pi / 180.0;
    return math.sin(phi);
  });

  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (g.mag[i] < magThreshold) continue;
      // 按线段自身方向分桶
      final b = (g.lineAngleDeg[i] / binDeg).floor().clamp(0, orientBins - 1);
      // 但沿**法线**投影
      final rho = x * cosN[b] + y * sinN[b];
      final ri = (rho + rhoOffset) ~/ rhoBinPx;
      if (ri < 0 || ri >= rhoBins) continue;
      hist[b][ri] += 1;
    }
  }

  final out = <LineSegment>[];
  for (var b = 0; b < orientBins; b++) {
    final hb = hist[b];
    // 与投影用的法线角**同一个值**（已取模在 [0,180)）
    final normalDeg = normalDegOfBin[b];
    for (var r = 1; r < hb.length - 1; r++) {
      final c = hb[r];
      if (c < minSupport) continue;
      // 局部极大（允许左平台：只在严格大于右邻居时取，避免同峰多点）
      if (c >= hb[r - 1] && c > hb[r + 1]) {
        // 抛物线插值求亚像素峰位
        final y0 = hb[r - 1].toDouble();
        final y1 = c.toDouble();
        final y2 = hb[r + 1].toDouble();
        final denom = (y0 - 2 * y1 + y2);
        final delta = denom.abs() < 1e-9 ? 0.0 : 0.5 * (y0 - y2) / denom;
        final rho = (r + delta) * rhoBinPx - rhoOffset;
        out.add(LineSegment(
          normalDeg: normalDeg,
          rho: rho,
          support: c,
        ));
      }
    }
  }
  return out;
}
