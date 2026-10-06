import 'dart:math' as math;
import 'dart:ui';

/// 一次"旋转 + 裁剪" pass 的坐标系。
///
/// 背景：棋子可以**任意角度**入镜（用户明确"不保证与屏幕长边平行或垂直"），
/// 而 ML Kit 中文识别器对大角度倾斜召回很差：
///   - 竖排照片（IMG20261002105257）三个通道加起来一个块都认不出来（n=0）；
///   - 实测 MISS 组里 57% 的棋子文字离水平 30~60°（斜排），
///     而 90° 的整数倍旋转完全覆盖不到这个区间。
/// 所以要补 45°/90°/135° 这些**非 90 倍数**的旋转遍。
///
/// 旋转的是**中心正方形裁剪**而不是整图，一举两得：
///   1. 正方形旋转 45° 后目标尺寸是 (side·√2)²，只有原图面积的一小部分，
///      比旋转整张 1240x2772 便宜很多（整图 45° 会变成 2838² ≈ 2.3 倍像素）；
///   2. 顺带把状态栏、相册标题、页码、底部按钮这些 UI 裁掉了。
///
/// 坐标关系（屏幕坐标 y 向下，正角度 = 顺时针）：
///   dest = R(θ)·(src - srcCenter) + destCenter
///   R(θ) = [[cosθ, -sinθ], [sinθ, cosθ]]
/// 反解：
///   src = R(-θ)·(dest - destCenter) + srcCenter
///
/// θ=90° 时该式精确退化为 `src = (y', H-1-x')`（已用 numpy.rot90(k=-1) 校准，
/// 见 [mapPointFromRot90Cw]），所以两种写法可以互相印证。
class RotationFrame {
  /// 顺时针旋转角度（度）。
  final double angleDeg;

  /// 源（裁剪后）区域尺寸。
  final double srcW;
  final double srcH;

  /// 目标尺寸。
  final double destW;
  final double destH;

  const RotationFrame({
    required this.angleDeg,
    required this.srcW,
    required this.srcH,
    required this.destW,
    required this.destH,
  });

  /// 按顺时针 [angleDeg] 旋转 [srcW]x[srcH] 的图，算出目标尺寸。
  factory RotationFrame.rotated({
    required double angleDeg,
    required double srcW,
    required double srcH,
  }) {
    final rad = angleDeg * math.pi / 180.0;
    final c = math.cos(rad).abs();
    final s = math.sin(rad).abs();
    return RotationFrame(
      angleDeg: angleDeg,
      srcW: srcW,
      srcH: srcH,
      destW: srcW * c + srcH * s,
      destH: srcW * s + srcH * c,
    );
  }

  /// 目标尺寸取整（送 ML Kit 用）。
  ///
  /// 直接 `ceil()` 会被三角函数的浮点误差坑到多 1 像素
  /// （cos(90°) ≈ 6.1e-17 而不是 0，4096*6.1e-17 + 1836 = 1836.0000000000002
  /// 会被 ceil 成 1837），所以先抹掉 1e-6 量级的噪声。
  int get destWidthPx => (destW + 1e-6).floor();
  int get destHeightPx => (destH + 1e-6).floor();

  Offset get _srcCenter => Offset(srcW / 2.0, srcH / 2.0);
  Offset get _destCenter => Offset(destW / 2.0, destH / 2.0);

  /// 目标图上的点 -> 源图上的点。
  Offset destToSrc(Offset d) {
    final rad = angleDeg * math.pi / 180.0;
    final c = math.cos(rad);
    final s = math.sin(rad);
    final vx = d.dx - _destCenter.dx;
    final vy = d.dy - _destCenter.dy;
    // R(-θ) = [[cosθ, sinθ], [-sinθ, cosθ]]
    final x = c * vx + s * vy + _srcCenter.dx;
    final y = -s * vx + c * vy + _srcCenter.dy;
    return Offset(x, y);
  }

  /// 目标图上的矩形 -> 源图上的矩形（取四角映射后的外接盒，并夹紧到源范围内）。
  Rect destRectToSrc(Rect d) {
    final pts = <Offset>[
      destToSrc(d.topLeft),
      destToSrc(d.topRight),
      destToSrc(d.bottomRight),
      destToSrc(d.bottomLeft),
    ];
    var l = double.infinity, t = double.infinity;
    var r = double.negativeInfinity, b = double.negativeInfinity;
    for (final p in pts) {
      if (p.dx < l) l = p.dx;
      if (p.dy < t) t = p.dy;
      if (p.dx > r) r = p.dx;
      if (p.dy > b) b = p.dy;
    }
    if (l < 0) l = 0;
    if (t < 0) t = 0;
    if (r > srcW) r = srcW;
    if (b > srcH) b = srcH;
    return Rect.fromLTRB(l, t, r, b);
  }
}

/// 中心正方形裁剪区域（返回 [Rect]，边长 = min(width, height)）。
Rect centerSquareCrop(double width, double height) {
  final side = math.min(width, height);
  final cx = width / 2.0;
  final cy = height / 2.0;
  return Rect.fromLTRB(cx - side / 2.0, cy - side / 2.0, cx + side / 2.0, cy + side / 2.0);
}

/// 顺时针 90° 旋转的坐标回映射（无裁剪的特例）。
///
/// 正向关系已用 numpy.rot90(k=-1) 实测校准：原 (x,y) -> 旋转后 (H-1-y, x)，
/// 因此反解为 原 x = y'、原 y = H-1-x'。
Offset mapPointFromRot90Cw(Offset rotated,
    {required double originalWidth, required double originalHeight}) {
  final h = originalHeight;
  var x = rotated.dy;
  var y = h - 1 - rotated.dx;
  if (x < 0) x = 0;
  if (y < 0) y = 0;
  if (x > originalWidth) x = originalWidth;
  if (y > h) y = h;
  return Offset(x, y);
}

Rect mapRectBackFromRot90Cw(Rect rotated,
        {required double originalWidth, required double originalHeight}) {
  // 四个角都映射一遍再取外接盒：只映射两个角会在夹紧后出现 top>bottom
  // （负高度）的退化矩形。
  final pts = <Offset>[
    mapPointFromRot90Cw(rotated.topLeft,
        originalWidth: originalWidth, originalHeight: originalHeight),
    mapPointFromRot90Cw(rotated.topRight,
        originalWidth: originalWidth, originalHeight: originalHeight),
    mapPointFromRot90Cw(rotated.bottomRight,
        originalWidth: originalWidth, originalHeight: originalHeight),
    mapPointFromRot90Cw(rotated.bottomLeft,
        originalWidth: originalWidth, originalHeight: originalHeight),
  ];
  var l = double.infinity, t = double.infinity;
  var r = double.negativeInfinity, b = double.negativeInfinity;
  for (final p in pts) {
    if (p.dx < l) l = p.dx;
    if (p.dy < t) t = p.dy;
    if (p.dx > r) r = p.dx;
    if (p.dy > b) b = p.dy;
  }
  return Rect.fromLTRB(l, t, r, b);
}
