import 'color_classifier.dart'; // HSVColor
import 'piece_drift_params.dart'; // kDriftParams

/// 颜色漂移模型：拍摄 RGB = 每通道线性 · 真实 RGB + 偏置。
///
///   cap_c = a_c * true_c + b_c   （c ∈ {r,g,b}）
///
/// 物理依据（与 color_classifier.dart 一致）：常亮 torch 对三个通道近似等量加白，
/// 把比值推向 1、通道大小序不变；再加白平衡暖移（通道间斜率不同）。
/// 反漂移 = 求逆后 clamp 到 [0,255]（见 ColorDrift）。
class DriftParams {
  final double ar, br;
  final double ag, bg;
  final double ab, bb;

  const DriftParams({
    required this.ar,
    required this.br,
    required this.ag,
    required this.bg,
    required this.ab,
    required this.bb,
  });
}

/// 反漂移：把 torch 拍摄的 HSVColor 反推回近似 D65 空间。
///
/// 对每通道求 `true = (cap - b) / a` 后 clamp 到 [0,255]；带色相且夹断的像素由调用方先剔除。
class ColorDrift {
  static HSVColor deDrift(HSVColor src, {DriftParams? params}) {
    final p = params ?? kDriftParams;
    double inv(double cap, double a, double b) {
      if (a.abs() < 1e-9) return 0;
      return (cap - b) / a;
    }

    final r = inv(src.r.toDouble(), p.ar, p.br).clamp(0, 255);
    final g = inv(src.g.toDouble(), p.ag, p.bg).clamp(0, 255);
    final b = inv(src.b.toDouble(), p.ab, p.bb).clamp(0, 255);
    return HSVColor.fromRgb(r.round(), g.round(), b.round());
  }

  /// 需要剔除的像素：**带色相且任一通道夹断为 255**（疑反光/脏污，无法可靠反漂移）。
  /// 中性白（s≈0）即使 v 高也**保留**——白字/白底正是要靠它判定。
  static bool isSaturatedOrClipped(HSVColor p) {
    if ((p.r >= 255 || p.g >= 255 || p.b >= 255) && p.s > 0.15) return true;
    return false;
  }

  /// 模型有效域：所有通道都在其加白截距之上（此时反变换 (cap-b)/a 非负，不是外推）。
  /// 暗于截距的像素（暗墨迹）不满足模型假设，不应反漂移。
  static bool inDomain(HSVColor p, {DriftParams? params}) {
    final d = params ?? kDriftParams;
    return p.r >= d.br && p.g >= d.bg && p.b >= d.bb;
  }
}
