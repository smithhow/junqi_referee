import 'dart:math' show cos, sin, atan2, pi;

import '../models/piece_color.dart';

/// Simple HSV color representation with original RGB values retained.
///
/// 保留原始 RGB 是为了能在 HSV 色相漂移时（闪光灯下绿色被漂成黄色），
/// 还能用 RGB 通道比值做二次判别。
class HSVColor {
  final double h; // 0-360
  final double s; // 0-1
  final double v; // 0-1
  final int r; // 原始 R 0-255
  final int g; // 原始 G 0-255
  final int b; // 原始 B 0-255

  HSVColor._({
    required this.h,
    required this.s,
    required this.v,
    required this.r,
    required this.g,
    required this.b,
  });

  factory HSVColor.fromRgb(int r, int g, int b) {
    final double rd = r / 255.0;
    final double gd = g / 255.0;
    final double bd = b / 255.0;

    final double maxC = [rd, gd, bd].reduce((a, b) => a > b ? a : b);
    final double minC = [rd, gd, bd].reduce((a, b) => a < b ? a : b);
    final double delta = maxC - minC;

    // Hue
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

    // Saturation
    final double s = maxC == 0 ? 0 : delta / maxC;

    // Value
    final double v = maxC;

    return HSVColor._(h: h, s: s, v: v, r: r, g: g, b: b);
  }
}

/// 颜色投票结果。
class ColorVoteResult {
  final PieceColor winner;
  final Map<PieceColor, int> votes;

  const ColorVoteResult({required this.winner, required this.votes});
}

/// 纯像素颜色分类器。
///
/// 从 [ColorDetector] 抽出，不依赖图片解码/IO，可在主机单测中直接用真实像素验证。
class ColorClassifier {
  ColorClassifier._();

  // 反光定义：高亮度 + 低饱和度 = 镜面反光白点
  static const double glareVHigh = 0.85;
  static const double glareSLow = 0.15;
  // 过曝：任意接近纯白
  static const double overExposedV = 0.92;
  // 白底阈值（s<0.25 低饱和中性色；v 下限放宽到 0.55——室内光下白面常偏灰，
  // v≈0.65–0.70 会被旧 0.70 全漏成 unknown，白/红子因此判不出底色）
  static const double whiteVLow = 0.55;
  static const double whiteSLow = 0.25;
  // 黄绿重叠区里 R≈G 的中性像素死区：避免灰白过渡像素投票污染色相统计。
  // 阈值取 1.02：实测冲淡黄底 R/G 的 1% 分位是 1.098（本体）/1.01（最冲淡区），
  // 实测绿底 R/G 上限只有 0.50，1.02 两侧都有充足余量。
  static const double neutralChannelRatio = 1.02;
  // 闪光判据阈值。依据是同图同灯的群体实测（见 bodyColorUnderFlashWash 注释）：
  //   被冲淡黄底 R>G 占比 73.6%~81.0%
  //   被冲淡绿底 R>G 占比  1.1%
  //   暖光真白底 R>G 占比 ~50%
  // 所以 >=0.65 判暖、<=0.35 判冷、之间交给判据B。
  static const double washWarmShareLow = 0.65;
  static const double washWarmShareHigh = 0.35;
  // 本体（高饱和群）必须与低饱和群同向。实测被冲淡黄底的本体暖度 42.2%~96.2%，
  // 取 0.35 留余量。
  static const double chromaWarmShareLow = 0.35;
  // 判据B 用的"本体强暖/强冷"门槛：实测强暖 96.2%、绿底本体冷向 100%，
  // 取 0.75 两侧都有余量。
  static const double chromaStrongWarmShare = 0.75;
  // 判据B 用的同色相占比门槛：实测黄底 70.0%、错判白的 0.7%~15.3%、绿底 4.1%。
  static const double washHueShareLow = 0.50;
  // 判据B 的色相容差（度）。
  static const double washHueToleranceDeg = 25.0;
  // 色相带：本体里落在这些带内的像素用来判断"本体到底是哪种颜料"。
  static const double yellowHueBandLow = 15.0;
  static const double yellowHueBandHigh = 80.0;
  static const double greenHueBandLow = 80.0;
  static const double greenHueBandHigh = 190.0;
  // 易混淆色带：本体里落在红带/蓝带的像素占比上限，超过就说明本体是
  // 另一种颜料（白底红字 / 白底蓝字），不能再当黄底/绿底处理。
  static const double redHueBandLow = 340.0;
  static const double redHueBandHigh = 15.0;
  static const double blueHueBandLow = 190.0;
  static const double blueHueBandHigh = 270.0;
  static const double confusableBandDominant = 0.25;

  static bool isGlare(HSVColor hsv) =>
      hsv.v > glareVHigh && hsv.s < glareSLow;

  /// 环形（0-360）色相均值，避免 359°/1° 平均成 180°。
  static double circularMeanHue(List<HSVColor> samples) {
    if (samples.isEmpty) return -1;
    return circularMeanOfHues(samples.map((p) => p.h).toList());
  }

  /// 环形（0-360）色相均值（直接对色相序列求均值）。
  static double circularMeanOfHues(List<double> hues) {
    if (hues.isEmpty) return -1;
    var sx = 0.0, sy = 0.0;
    for (final h in hues) {
      final rad = h * pi / 180.0;
      sx += cos(rad);
      sy += sin(rad);
    }
    final deg = atan2(sy / hues.length, sx / hues.length) * 180.0 / pi;
    return (deg + 360.0) % 360.0;
  }

  /// 两个平均色相之间的最小夹角（度，0-180）。
  static double hueDistance(double a, double b) {
    if (a < 0 || b < 0) return double.infinity;
    var d = (a - b).abs() % 360.0;
    if (d > 180.0) d = 360.0 - d;
    return d;
  }

  /// 群体投票：逐像素投票，取票数最多者。
  /// 票数占比不超过 30% 时返回 [PieceColor.unknown]（色相分布过于分散）。
  static ColorVoteResult classify(List<HSVColor> colors) {
    if (colors.isEmpty) {
      return const ColorVoteResult(winner: PieceColor.unknown, votes: {});
    }

    int red = 0, blue = 0, green = 0, yellow = 0, black = 0, white = 0;

    for (final hsv in colors) {
      final h = hsv.h;
      final s = hsv.s;
      final v = hsv.v;
      final r = hsv.r;
      final g = hsv.g;
      final b = hsv.b;

      // ===== 白色：高亮度 + 低饱和度 + 无明确色相 =====
      // 白底棋子（v~0.85-0.92, s~0.15-0.25）若先被反光（v>0.85&&s<0.15）排除，
      // 会导致白底漏判、只剩文字色。放宽到 v>0.70 && s<0.25。
      // 但必须排除有明确色相的情况（如闪光灯下绿色底色：h仍在80-190）。
      final bool hasGreenHue = (h >= 80 && h < 190);
      final bool hasYellowHue = (h >= 15 && h < 80) && (r >= g * 1.12 || g <= b);
      final bool hasBlueHue = (h >= 190 && h < 270) && (b >= g * 1.10);
      final bool hasRedHue = ((h >= 340 || h < 15) && r > g * 2.0) || (h >= 320 && s > 0.35);
      if (v > whiteVLow && s < whiteSLow && !hasGreenHue && !hasYellowHue && !hasBlueHue && !hasRedHue) {
        white++;
        continue;
      }
      if (isGlare(hsv)) continue;
      // 过曝：任何接近纯白的都过曝棋子都跳过
      if (v > overExposedV) continue;

      // ===== 极低亮度 + 低饱和度 = 真正的黑色 =====
      // 黑墨水（纯黑）通常 v 很低但 s 较高，应按黑色分类。
      // 只有"低亮度 + 低饱和度"的像素才是真正的黑色/深灰。
      if (v < 0.20 && s < 0.25) {
        black++;
        continue;
      }

      // ===== 低饱和度噪点/浅灰 = 跳过 =====
      if (s < 0.12) continue;

      // ===== 彩色分类（按色相，不再用 v 阈值跳过）=====
      if (((h >= 340 || h < 15) && r > g * 2.0) || (h >= 320 && s > 0.35)) {
        red++;
      } else if (h >= 190 && h < 270 && b > g * 1.10) {
        blue++;
      } else if (h >= 80 && h < 190) {
        green++;
      } else if (h < 80) {
        // ===== 黄绿重叠区（色相漂移覆盖 15-80）=====
        // 闪光灯下两方面色相都漂进这个区间，逐像素用 G/B 通道比值分不开。
        // 2026-10-01 同图同灯实测（IMG20261001160408.jpg，司令黄底 vs 营长绿底）：
        //   冲淡黄底  R/G = 1.10~1.27   G/B = 1.2~3.9
        //   绿底      R/G = 0.23~0.50   G/B = 1.1~1.6
        // 两者的 G/B 区间完全重叠（所以旧的 G/B>2.5 判绿规则会把冲淡黄底整片判绿），
        // 而 R/G 区间完全不重叠。
        // 物理依据：黄颜料 R>G，绿颜料 R<G；闪光对三个通道等量加白，
        // 只会把比值推向 1，不会翻转通道大小关系。因此该区间一律用 R/G 判色。
        if (r > g * neutralChannelRatio) {
          yellow++;
        } else if (g > r * neutralChannelRatio) {
          green++;
        }
        // r≈g：中性/灰白过渡像素，不投票
      }
    }

    final votes = <PieceColor, int>{
      PieceColor.red: red,
      PieceColor.blue: blue,
      PieceColor.green: green,
      PieceColor.yellow: yellow,
      PieceColor.black: black,
      PieceColor.white: white,
    };

    PieceColor best = PieceColor.unknown;
    int maxVotes = 0;
    int totalVotes = 0;

    for (final entry in votes.entries) {
      totalVotes += entry.value;
      if (entry.value > maxVotes) {
        maxVotes = entry.value;
        best = entry.key;
      }
    }

    if (totalVotes > 0 && maxVotes > totalVotes * 0.3) {
      return ColorVoteResult(winner: best, votes: votes);
    }
    return ColorVoteResult(winner: PieceColor.unknown, votes: votes);
  }

  /// 判定低饱和高亮群 [highlight] 是"白底本体"还是"闪光打在彩色底面上的镜面高光"，
  /// 是闪光时返回被冲淡的底色，否则返回 null（调用方走原有的合并投票）。
  ///
  /// 逐像素无法区分两者：闪光冲淡到极致的黄底（RGB 203/189/160, S=0.22）与
  /// 暖光下的白底本体（RGB 250/245/225, S=0.10）在 HSV 上几乎重合。
  ///
  /// 判据只用**通道序在群体上的占比**，不用色相均值——闪光群的色相分布在实测
  /// 样本里接近均匀（0~354°），均值没有意义（早期用"平均色相差<=25°"的版本
  /// 在三张图上平均色相差是 40~68°，直接失效）。
  /// 物理依据：闪光对三个通道等量加白，只把比值推向 1，**不翻转通道大小关系**。
  ///
  /// 两条互补的判据（同图同灯实测，R>G 的像素占比）：
  ///
  /// | 样本                  | 本体暖度 | 低饱和群暖度 | 低饱和群与本体同色相 |
  /// |-----------------------|---------|------------|---------------------|
  /// | 18-45-22 黄底(错判白)   |  62.3%  |   78.4%    |        4.9%         |
  /// | 18-45-47 黄底(错判白)   |  42.2%  |   81.0%    |        0.7%         |
  /// | 18-46-00 黄底(错判白)   |  64.6%  |   73.6%    |       15.3%         |
  /// | IMG408  黄底(已判对)   |  96.2%  |   45.3%    |       70.0%         |
  /// | IMG408  绿底(已判对)   |  49.1%  |    1.1%    |        4.1%         |
  ///
  /// - 判据A：低饱和群**整体强暖** ⇒ 整个面都被闪光冲淡成暖色 ⇒ 黄底被冲淡。
  ///   （前 3 行）
  /// - 判据B：本体强暖 **且** 低饱和群与本体**同色相** ⇒ 低饱和群是本体的冲淡版。
  ///   （IMG408 那行：暖度只有 45%，但同色相 70%）
  /// 两条都要求本体同向（暖/冷一致），以此保护白底棋子。
  ///
  /// 已知边界：白底**配黄字**的棋子会误判成黄底（本体暖 + 同色相都满足）。
  /// 军棋标准配色里没有白底黄字（绿底黄字才是指挥棋子），故接受此边界。
  static PieceColor? bodyColorUnderFlashWash({
    required List<HSVColor> chromatic,
    required List<HSVColor> highlight,
  }) {
    if (highlight.length < 20 || chromatic.length < 20) return null;
    final diag = flashWashDiagnostics(chromatic: chromatic, highlight: highlight);
    return diag.bodyColor;
  }

  /// [bodyColorUnderFlashWash] 的可读中间量，用于定阈值和排查。
  static ({PieceColor? bodyColor, double hlWarm, double chWarm, double yellowEv,
      double greenEv, double redEv, double blueEv}) flashWashDiagnostics({
    required List<HSVColor> chromatic,
    required List<HSVColor> highlight,
  }) {
    final hlWarmShare = _countWarm(highlight) / highlight.length;
    final chWarmShare = _countWarm(chromatic) / chromatic.length;
    final yellowEv = _bandShare(chromatic, yellowHueBandLow, yellowHueBandHigh, warm: true);
    final greenEv = _bandShare(chromatic, greenHueBandLow, greenHueBandHigh, warm: false);
    final redEv = _bandShare(chromatic, redHueBandLow, redHueBandHigh, warm: true);
    final blueEv = _bandShare(chromatic, blueHueBandLow, blueHueBandHigh, warm: false);

    // 白底 + 红字 / 白底 + 蓝字 的保护。
    // 通道序只有暖/冷两分，而【红字和黄底同为暖向、蓝字和绿底同为冷向】。
    // 但本体若被另一种颜料（红/蓝）主导，低饱和群就是真白底本体，
    // 不能当成被冲淡的彩底 —— 直接返回 null，交给原有的合并投票。
    //
    // 阈值用"占主导"而不是逐带上限：47 条设备端实测里 redEv 全为 0、
    // blueEv <= 0.064，取 0.25 时这道守卫对本数据集完全不触发（不会改变
    // 任何已验证的结果），而红字/蓝字实测在 0.85~1.0，被稳稳挡住。
    // 曾试过"本体里黄带像素占比要 >=0.35"这种下限，实测有害：绿底黄字的营长里
    // 黄色是【字】不是底（07-09-19 实测 yellowEv 0.627 > greenEv 0.338，
    // 正确答案是绿底），下限会把正确答案判掉。
    if (redEv + blueEv >= confusableBandDominant) {
      return (bodyColor: null, hlWarm: hlWarmShare, chWarm: chWarmShare,
          yellowEv: yellowEv, greenEv: greenEv, redEv: redEv, blueEv: blueEv);
    }

    PieceColor? body;
    // 判据A：低饱和群整体强暖/强冷 => 整面被冲淡。
    // 必须同时要求本体（高饱和群）同向，否则低饱和群的暖度可能来自别的光源/反射。
    if (hlWarmShare >= washWarmShareLow &&
        chWarmShare >= chromaWarmShareLow) {
      body = PieceColor.yellow;
    } else if (hlWarmShare <= washWarmShareHigh &&
        chWarmShare <= 1.0 - chromaWarmShareLow) {
      body = PieceColor.green;
    } else if (chWarmShare >= chromaStrongWarmShare) {
      // 判据B：本体强暖 + 低饱和群与本体同色相 => 低饱和群是本体的冲淡版。
      if (_hueAgreement(chromatic, highlight) >= washHueShareLow) {
        body = PieceColor.yellow;
      }
    } else if (chWarmShare <= 1.0 - chromaStrongWarmShare) {
      if (_hueAgreement(chromatic, highlight) >= washHueShareLow) {
        body = PieceColor.green;
      }
    }
    return (bodyColor: body, hlWarm: hlWarmShare, chWarm: chWarmShare,
        yellowEv: yellowEv, greenEv: greenEv, redEv: redEv, blueEv: blueEv);
  }

  /// [samples] 中"落在色相带 [hueLo, hueHi) 且通道序为暖/冷"的像素占比。
  ///
  /// **色相带可以跨 0**（红带是 [340,360)∪[0,15)，即 hueLo > hueHi）。
  /// 早先写成 `if (h < hueLo || h >= hueHi) continue;` 会让跨 0 的带
  /// 永远匹配不上，redEv 恒为 0，红/蓝守卫静默失效（白底红字被误判成黄底）。
  static double _bandShare(List<HSVColor> samples, double hueLo, double hueHi,
      {required bool warm}) {
    if (samples.isEmpty) return 0;
    var n = 0;
    for (final p in samples) {
      final bool inBand =
          hueLo <= hueHi ? (p.h >= hueLo && p.h < hueHi) : (p.h >= hueLo || p.h < hueHi);
      if (!inBand) continue;
      final isWarm = p.r > p.g * neutralChannelRatio;
      final isCool = p.g > p.r * neutralChannelRatio;
      if (warm ? isWarm : isCool) n++;
    }
    return n / samples.length;
  }

  static int _countWarm(List<HSVColor> samples) {
    var n = 0;
    for (final p in samples) {
      if (p.r > p.g * neutralChannelRatio) n++;
    }
    return n;
  }

  /// [highlight] 中色相落在 [chromatic] 平均色相 ±[washHueToleranceDeg] 的占比。
  /// 用"占比"而不是"两者均值之差"：闪光群色相分散，均值不可靠。
  static double _hueAgreement(List<HSVColor> chromatic, List<HSVColor> highlight) {
    final bodyHue = circularMeanHue(chromatic);
    if (bodyHue < 0 || highlight.isEmpty) return 0;
    var same = 0;
    for (final p in highlight) {
      if (hueDistance(p.h, bodyHue) <= washHueToleranceDeg) same++;
    }
    return same / highlight.length;
  }
}
