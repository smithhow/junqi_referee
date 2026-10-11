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
      ang[i] = a;
    }
  }
  return Gradients(mag, ang);
}

/// 逐通道（R/G/B）3×3 Sobel 的**颜色梯度**。
///
/// 与灰度 [sobelGradients] 的区别：对每个通道单独求 `(gx_c, gy_c)` 与
/// `mC=hypot(gx_c,gy_c)`，总幅值 `mag = sqrt(mR² + mG² + mB²)`。这样
/// **以色差为主**的边界（例如两枚相贴棋子的接缝：左右亮度相近但颜色不同）
/// 也能产生大梯度，而灰度 Sobel 会漏掉它。
///
/// 方向取**幅值最大的那个通道**的 `atan2(gy,gx)+90°`（mod 180）——
/// 该通道主导了这条边的方向，口径与灰度版一致（都存"线段自身方向"）。
///
/// 这是通用边缘算子，**不涉及任何颜色类别**（不判断"是不是棋子"）。
Gradients sobelGradientsColor(Uint8List rgba, int w, int h) {
  final mag = Float32List(w * h);
  final ang = Float32List(w * h);
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      var mR = 0.0, mG = 0.0, mB = 0.0;
      var gxBest = 0.0, gyBest = 0.0;
      var mBest = -1.0;
      for (var c = 0; c < 3; c++) {
        final gx = -rgba[(i - w - 1) * 4 + c] -
            2 * rgba[(i - 1) * 4 + c] -
            rgba[(i + w - 1) * 4 + c] +
            rgba[(i - w + 1) * 4 + c] +
            2 * rgba[(i + 1) * 4 + c] +
            rgba[(i + w + 1) * 4 + c];
        final gy = -rgba[(i - w - 1) * 4 + c] -
            2 * rgba[(i - w) * 4 + c] -
            rgba[(i - w + 1) * 4 + c] +
            rgba[(i + w - 1) * 4 + c] +
            2 * rgba[(i + w) * 4 + c] +
            rgba[(i + w + 1) * 4 + c];
        final mC = math.sqrt((gx * gx + gy * gy).toDouble());
        if (c == 0) {
          mR = mC;
        } else if (c == 1) {
          mG = mC;
        } else {
          mB = mC;
        }
        if (mC > mBest) {
          mBest = mC;
          gxBest = gx.toDouble();
          gyBest = gy.toDouble();
        }
      }
      mag[i] = math.sqrt(mR * mR + mG * mG + mB * mB).toDouble();
      var a = math.atan2(gyBest, gxBest) * 180.0 / math.pi + 90.0;
      a = a % 180.0;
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

  /// 线段两端（工作坐标）。仅当来自 [detectLines] 的"连续·直"段时非空；
  /// 表示该线段**实际支撑像素**的起止点，不同于无限直线。
  final double? ax;
  final double? ay;
  final double? bx;
  final double? by;

  /// 支撑像素相对本段最佳拟合直线的**内点比例**（|法向偏差|≤约 1.5px）。
  /// 1.0 表示完全笔直；越低越弯。默认 1.0 便于既有构造点使用。
  final double straightness;

  const LineSegment({
    required this.normalDeg,
    required this.rho,
    required this.support,
    this.ax,
    this.ay,
    this.bx,
    this.by,
    this.straightness = 1.0,
  });

  @override
  String toString() => 'Line(法线=${normalDeg.toStringAsFixed(0)}°, '
      'ρ=${rho.toStringAsFixed(0)}, n=$support, '
      '直=${straightness.toStringAsFixed(2)})';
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
  // 颜色 mag 量级约为灰度的 sqrt(3)~4 倍（逐通道平方和开方），
  // 故阈值从灰度的 64 上调到 120（主机验证：能覆盖棋子边+接缝，又不泛滥噪声）。
  double magThreshold = 120,
  int rhoBinPx = 3,
  int minSupport = 24,
  // 连续性与直线度门槛（线段有效性）：
  //   maxGapFrac  —— 允许的最大像素间隙（占该线总长的比例）
  //   minCoverage —— 最长连续游程须覆盖的最小峰支撑比例
  //   minStraightness / maxPerpDevPx —— 直线度内点比例与法向偏差上限
  double maxGapFrac = 0.15,
  double minCoverage = 0.5,
  double minStraightness = 0.6,
  double maxPerpDevPx = 1.5,
}) {
  final binDeg = 180.0 / orientBins;
  // rho 范围 [-(w+h), w+h]
  final rhoOffset = w + h;
  final rhoBins = 2 * (w + h) ~/ rhoBinPx + 2;
  final hist = List<Int32List>.generate(
      orientBins, (_) => Int32List(rhoBins), growable: false);
  // 每个方向桶的支持像素索引（i = y*w+x），供线段有效性使用。
  final binPixels = List<List<int>>.generate(orientBins, (_) => <int>[]);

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
      binPixels[b].add(i);
    }
  }

  final out = <LineSegment>[];
  for (var b = 0; b < orientBins; b++) {
    final hb = hist[b];
    // 与投影用的法线角**同一个值**（已取模在 [0,180)）
    final normalDeg = normalDegOfBin[b];
    final cn = cosN[b], sn = sinN[b];
    for (var r = 1; r < hb.length - 1; r++) {
      final c = hb[r];
      if (c < minSupport) continue;
      // 局部极大（允许左平台：只在严格大于右邻居时取，避免同峰多点）
      if (!(c >= hb[r - 1] && c > hb[r + 1])) continue;
      // 抛物线插值求亚像素峰位
      final y0 = hb[r - 1].toDouble();
      final y1 = c.toDouble();
      final y2 = hb[r + 1].toDouble();
      final denom = (y0 - 2 * y1 + y2);
      final delta = denom.abs() < 1e-9 ? 0.0 : 0.5 * (y0 - y2) / denom;
      final rhoPeak = (r + delta) * rhoBinPx - rhoOffset;

      // 收集落在**峰 rho 桶 ±1 邻域**的支持像素，投影到线坐标：
      //   s = -x·sinφ + y·cosφ   （沿线位置）
      // 取 ±1 桶（而非只有本桶）让支撑像素的**法向偏差能有 ≥1.5px 的动态范围**，
      // 直线度门槛才有判别力：真正共线的边散布到邻桶仍共线（直度≈1），
      // 而"同向同桶但像素不共线"的锯齿/弯段会因直度低被拒。
      final ss = <double>[];
      final px = <double>[];
      final py = <double>[];
      for (final i in binPixels[b]) {
        final x = (i % w).toDouble();
        final y = (i ~/ w).toDouble();
        final rho = x * cn + y * sn;
        final ri = (rho + rhoOffset) ~/ rhoBinPx;
        if (ri < r - 1 || ri > r + 1) continue;
        ss.add(-x * sn + y * cn);
        px.add(x);
        py.add(y);
      }
      final n = ss.length;
      if (n == 0) continue;

      // 按沿线位置排序，找连续游程（相邻间隙 ≤ maxGapFrac×线长）
      final order = List<int>.generate(n, (k) => k)
        ..sort((a, c2) => ss[a].compareTo(ss[c2]));
      final lineLen = ss[order.last] - ss[order.first];
      final maxGap = maxGapFrac * lineLen;

      final runs = <List<int>>[];
      var cur = <int>[order[0]];
      for (var k = 1; k < n; k++) {
        final gap = ss[order[k]] - ss[order[k - 1]];
        if (gap <= maxGap) {
          cur.add(order[k]);
        } else {
          runs.add(cur);
          cur = <int>[order[k]];
        }
      }
      runs.add(cur);

      // 太长断口的峰（最长游程覆盖不足）整体丢弃；覆盖相对邻域收集数计
      var longest = 0;
      for (final run in runs) {
        if (run.length > longest) longest = run.length;
      }
      if (longest < minCoverage * n) continue;

      // 每个够长且够直的游程 -> 一条独立线段（天然把共线断口拆成多条）
      for (final run in runs) {
        if (run.length < minSupport) continue;
        final rxs = [for (final k in run) px[k]];
        final rys = [for (final k in run) py[k]];
        final st = _straightness(rxs, rys, maxPerpDevPx);
        if (st < minStraightness) continue;
        // run 按 s 递增排列，首尾即端点
        final ai = run.first, bi = run.last;
        out.add(LineSegment(
          normalDeg: normalDeg,
          rho: rhoPeak,
          support: run.length,
          ax: px[ai],
          ay: py[ai],
          bx: px[bi],
          by: py[bi],
          straightness: st,
        ));
      }
    }
  }
  return out;
}

/// 支撑像素相对**最佳拟合直线**的内点比例（总最小二乘，|法向偏差| ≤ [maxDevPx]）。
///
/// 用拟合直线而非峰值线，是为了对"桶量化导致的整体倾斜"免疫：
/// 一条真正笔直的边即使因角桶中心偏差而在线坐标里整体漂移，也仍是共线的。
double _straightness(List<double> xs, List<double> ys, double maxDevPx) {
  final n = xs.length;
  if (n < 3) return 1.0;
  var mx = 0.0, my = 0.0;
  for (var i = 0; i < n; i++) {
    mx += xs[i];
    my += ys[i];
  }
  mx /= n;
  my /= n;
  var sxx = 0.0, syy = 0.0, sxy = 0.0;
  for (var i = 0; i < n; i++) {
    final dx = xs[i] - mx, dy = ys[i] - my;
    sxx += dx * dx;
    syy += dy * dy;
    sxy += dx * dy;
  }
  final theta = 0.5 * math.atan2(2 * sxy, sxx - syy);
  final st = math.sin(theta), ct = math.cos(theta);
  var inliers = 0;
  for (var i = 0; i < n; i++) {
    final dx = xs[i] - mx, dy = ys[i] - my;
    if ((-dx * st + dy * ct).abs() <= maxDevPx) inliers++;
  }
  return inliers / n;
}
