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
