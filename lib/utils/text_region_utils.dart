import 'dart:math' show atan2, pi, sqrt, sin, max, min;
import 'dart:ui' show Rect, Offset, Size;

/// 基于文字几何关系计算紧约束文字区域，替代依赖 OCR box 的 computeTightTextRegion。
///
/// 核心思路（用户提出的方案）：
/// - 同棋子两个字 → 几何中心连线确定文字方向，沿基线/垂直基线找边缘
/// - 单个字 → cornerPoints 角度确定方向，基于字形大小扩展
///
/// 不再依赖 ML Kit 的 axis-aligned bounding box（对旋转文字 +30-50% 冗余），
/// 而是基于文字本身的几何关系构建紧框。
///
/// [primaryBox] - 主文字框（OCR 返回的 axis-aligned box）
/// [primaryCorners] - 主文字的 ML Kit cornerPoints
/// [siblingTextRegions] - 同棋子的其它文字框（另一个字）
/// [imageSize] - 图像尺寸，用于裁剪输出到有效范围（防止负坐标）
Rect computeTextRegionFromGeometry(
  Rect primaryBox,
  List<Offset>? primaryCorners, {
  List<Rect>? siblingTextRegions,
  Size? imageSize,
}) {
  double c1x, c1y, c2x, c2y;
  double charHeight;

  // === Case A: 两个字都有独立的 OCR box（未合并或合并后仍有 sibling）===
  if (siblingTextRegions != null && siblingTextRegions.isNotEmpty) {
    final c1 = primaryBox.center;
    final c2 = siblingTextRegions.first.center;
    c1x = c1.dx; c1y = c1.dy;
    c2x = c2.dx; c2y = c2.dy;
    // 字符高度取两个 box 的平均高度
    charHeight = (primaryBox.height + siblingTextRegions.first.height) / 2;
  }
  // === Case B: 两个字已合并（如 "司令"），cornerPoints 含 8 点（4+4）===
  else if (primaryCorners != null && primaryCorners.length >= 8) {
    double sx1 = 0, sy1 = 0, sx2 = 0, sy2 = 0;
    for (int i = 0; i < 4; i++) {
      sx1 += primaryCorners[i].dx;
      sy1 += primaryCorners[i].dy;
      sx2 += primaryCorners[i + 4].dx;
      sy2 += primaryCorners[i + 4].dy;
    }
    c1x = sx1 / 4; c1y = sy1 / 4;
    c2x = sx2 / 4; c2y = sy2 / 4;
    charHeight = _estimateCharHeight(primaryCorners);
  }
  // === Case C: 单行文字（4 个 cornerPoints）===
  // 可能是真的单字，也可能是 ML Kit 把两个字合并成一个 TextLine（如 "营长"）。
  // 用 cornerPoints 的 tight AABB 代替 OCR box 做判断。
  else if (primaryCorners != null && primaryCorners.length >= 4) {
    return _clampToImageBounds(_computeMergedRegionFromCorners(primaryCorners), imageSize);
  }
  // === Case D: 完全无信息 → 回退原始 box ===
  else {
    return _clampToImageBounds(primaryBox, imageSize);
  }

  // ===== 基于两个字的几何中心构建紧框 =====
  final dx = c2x - c1x;
  final dy = c2y - c1y;
  final len = sqrt(dx * dx + dy * dy);
  if (len < 1) return primaryBox;

  // 文字方向单位向量
  final dirX = dx / len;
  final dirY = dy / len;
  // 垂直方向
  final perpX = -dirY;
  final perpY = dirX;

  // 边距 = 25% 字符高度
  final margin = charHeight * 0.25;
  final halfSpan = len / 2;
  final halfCharH = charHeight / 2;

  // 旋转矩形的 4 个角（在文字本地坐标系中定位，再旋转到图像坐标）
  // 顺序：TL(-,-), TR(+,-), BR(+,+), BL(-,+)
  final corners = <Offset>[
    _rotatedPoint(c1x, c1y, -halfSpan - margin, -halfCharH - margin, dirX, dirY, perpX, perpY),
    _rotatedPoint(c1x, c1y,  halfSpan + margin, -halfCharH - margin, dirX, dirY, perpX, perpY),
    _rotatedPoint(c1x, c1y,  halfSpan + margin,  halfCharH + margin, dirX, dirY, perpX, perpY),
    _rotatedPoint(c1x, c1y, -halfSpan - margin,  halfCharH + margin, dirX, dirY, perpX, perpY),
  ];

  // 计算 axis-aligned 外接矩形
  double minX = double.infinity, minY = double.infinity;
  double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  for (final c in corners) {
    if (c.dx < minX) minX = c.dx;
    if (c.dy < minY) minY = c.dy;
    if (c.dx > maxX) maxX = c.dx;
    if (c.dy > maxY) maxY = c.dy;
  }

  return _clampToImageBounds(Rect.fromLTRB(minX, minY, maxX, maxY), imageSize);
}

/// 在本地坐标系中旋转一个点 (lx, ly) 到图像坐标系
Offset _rotatedPoint(
  double cx, double cy,
  double lx, double ly,
  double dirX, double dirY,
  double perpX, double perpY,
) {
  return Offset(
    cx + lx * dirX + ly * perpX,
    cy + lx * dirY + ly * perpY,
  );
}

/// 将矩形裁剪到图像有效范围，防止负坐标或越界
Rect _clampToImageBounds(Rect rect, Size? imageSize) {
  if (imageSize == null) return rect;
  return rect.intersect(Rect.fromLTWH(0, 0, imageSize.width, imageSize.height));
}

/// 从 cornerPoints 估计字符高度。
/// ML Kit 顺序：TL, TR, BR, BL → left edge = TL→BL, right edge = TR→BR
double _estimateCharHeight(List<Offset> corners) {
  double total = 0;
  int count = 0;
  if (corners.length >= 4) {
    total += (corners[0] - corners[3]).distance;
    total += (corners[1] - corners[2]).distance;
    count += 2;
  }
  if (corners.length >= 8) {
    total += (corners[4] - corners[7]).distance;
    total += (corners[5] - corners[6]).distance;
    count += 2;
  }
  return count > 0 ? total / count : 30.0;
}

/// 单字符场景：用 cornerPoints 角度 + box 尺寸做方向感知收缩。
/// 沿文字方向缩 5%，垂直文字方向缩 20%。
Rect _tightSingleCharRegion(Rect box, List<Offset> corners) {
  final angle = getTextRotationAngle(corners);
  if (angle.abs() < 5) return box; // 接近水平，不需要收缩

  final rad = angle * pi / 180;
  final sinA = sin(rad).abs();

  // 对旋转角度 θ，axis-aligned box 在各方向冗余比例：
  // - 水平冗余 = |sin(θ)| × charHeight / boxWidth
  // - 垂直冗余 = |sin(θ)| × charWidth / boxHeight
  // 用经验比例收缩
  final shrinkX = sinA * 0.30; // 水平方向最多缩 30%
  final shrinkY = sinA * 0.40; // 垂直方向最多缩 40%

  final dw = box.width * shrinkX;
  final dh = box.height * shrinkY;

  if (box.width - dw * 2 < 15 || box.height - dh * 2 < 15) return box;

  return Rect.fromLTRB(
    box.left + dw, box.top + dh,
    box.right - dw, box.bottom - dh,
  );
}

/// 处理单行合并文字（ML Kit 返回 4 个 cornerPoints 但实际含多字）。
///
/// 策略：
/// - 计算 4 角点的 tight AABB
/// - aspect > 1.5（宽 >> 高）→ 多字合并 → 用左右边缘中点模拟两字中心 → 两字几何
/// - aspect ≤ 1.5（近正方形）→ 单字 → 用 rotation-aware shrink on tight AABB
Rect _computeMergedRegionFromCorners(List<Offset> corners) {
  // 4 个 cornerPoints: [TL, TR, BR, BL]
  assert(corners.length >= 4);

  // 先算 tight AABB（作为所有分支的基准）
  double minX = double.infinity, minY = double.infinity;
  double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  for (final p in corners.take(4)) {
    if (p.dx < minX) minX = p.dx;
    if (p.dy < minY) minY = p.dy;
    if (p.dx > maxX) maxX = p.dx;
    if (p.dy > maxY) maxY = p.dy;
  }
  final tightRect = Rect.fromLTRB(minX, minY, maxX, maxY);
  final aspectRatio = tightRect.width / tightRect.height;

  if (aspectRatio > 1.5) {
    // ===== 多字合并：用左右边缘中点作为"虚拟两字中心" =====
    // 左边缘中点 = (TL + BL) / 2
    final leftEdgeMid = Offset(
      (corners[0].dx + corners[3].dx) / 2,
      (corners[0].dy + corners[3].dy) / 2,
    );
    // 右边缘中点 = (TR + BR) / 2
    final rightEdgeMid = Offset(
      (corners[1].dx + corners[2].dx) / 2,
      (corners[1].dy + corners[2].dy) / 2,
    );

    final c1x = leftEdgeMid.dx, c1y = leftEdgeMid.dy;
    final c2x = rightEdgeMid.dx, c2y = rightEdgeMid.dy;

    // 字符高度取左右边缘长度均值
    final leftEdgeH = (corners[0] - corners[3]).distance;
    final rightEdgeH = (corners[1] - corners[2]).distance;
    final charHeight = (leftEdgeH + rightEdgeH) / 2;

    // 同两字逻辑构建紧框
    final dx = c2x - c1x;
    final dy = c2y - c1y;
    final len = sqrt(dx * dx + dy * dy);
    if (len < 1) return tightRect;

    final dirX = dx / len;
    final dirY = dy / len;
    final perpX = -dirY;
    final perpY = dirX;

    final margin = charHeight * 0.25;
    final halfSpan = len / 2;
    final halfCharH = charHeight / 2;

    final rotatedCorners = <Offset>[
      _rotatedPoint(c1x, c1y, -halfSpan - margin, -halfCharH - margin, dirX, dirY, perpX, perpY),
      _rotatedPoint(c1x, c1y,  halfSpan + margin, -halfCharH - margin, dirX, dirY, perpX, perpY),
      _rotatedPoint(c1x, c1y,  halfSpan + margin,  halfCharH + margin, dirX, dirY, perpX, perpY),
      _rotatedPoint(c1x, c1y, -halfSpan - margin,  halfCharH + margin, dirX, dirY, perpX, perpY),
    ];

    double mX = double.infinity, mY = double.infinity;
    double xX = double.negativeInfinity, xY = double.negativeInfinity;
    for (final c in rotatedCorners) {
      if (c.dx < mX) mX = c.dx;
      if (c.dy < mY) mY = c.dy;
      if (c.dx > xX) xX = c.dx;
      if (c.dy > xY) xY = c.dy;
    }
    return Rect.fromLTRB(mX, mY, xX, xY);
  } else {
    // ===== 单字：用 rotation-aware shrink on tight AABB =====
    return _tightSingleCharRegion(tightRect, corners);
  }
}

/// 原先的 computeTightTextRegion 保留作为备选回退。
Rect computeTightTextRegion(Rect axisAlignedBox, List<Offset>? cornerPoints) {
  if (cornerPoints == null || cornerPoints.length < 4) {
    return axisAlignedBox;
  }

  double minX = double.infinity;
  double minY = double.infinity;
  double maxX = double.negativeInfinity;
  double maxY = double.negativeInfinity;

  for (final p in cornerPoints.take(4)) {
    if (p.dx < minX) minX = p.dx;
    if (p.dy < minY) minY = p.dy;
    if (p.dx > maxX) maxX = p.dx;
    if (p.dy > maxY) maxY = p.dy;
  }

  return Rect.fromLTRB(minX, minY, maxX, maxY);
}

/// 计算文字的旋转角度（度）。
/// 基于前两个 cornerPoints 的向量方向。
/// 无 cornerPoints 时返回 0。
double getTextRotationAngle(List<Offset>? cornerPoints) {
  if (cornerPoints == null || cornerPoints.length < 2) {
    return 0.0;
  }

  final dx = cornerPoints[1].dx - cornerPoints[0].dx;
  final dy = cornerPoints[1].dy - cornerPoints[0].dy;
  return atan2(dy, dx) * 180 / pi;
}

/// 返回 4 个角点（用于调试绘制）。
/// 如果不足 4 个点，用 Offset.zero 补齐。
List<Offset> computeTightQuad(List<Offset> cornerPoints) {
  if (cornerPoints.length >= 4) return cornerPoints;

  final result = List<Offset>.from(cornerPoints);
  while (result.length < 4) {
    result.add(Offset.zero);
  }
  return result;
}

/// 判断旋转角度是否显著（超过阈值）。
/// 默认 threshold = 10 度。
bool isRotationSignificant(double angle, {double threshold = 10}) {
  return angle.abs() > threshold;
}

/// 向外扩展矩形区域，用于文字邻域底色采样。
/// [ratio] 扩展比例（0.2 = 每侧扩展 20%）。
/// [imageSize] 非空时裁剪到图像范围。
Rect expandRect(Rect rect, double ratio, {Size? imageSize}) {
  final dw = rect.width * ratio;
  final dh = rect.height * ratio;
  final expanded = Rect.fromLTRB(
    rect.left - dw, rect.top - dh,
    rect.right + dw, rect.bottom + dh,
  );
  if (imageSize == null) return expanded;
  return expanded.intersect(Rect.fromLTWH(0, 0, imageSize.width, imageSize.height));
}

/// 向内收缩矩形区域，用于补偿 axis-aligned OCR box 对旋转文字的冗余。
/// [ratio] 每侧收缩比例（0.1 = 每侧缩 10%，总宽/高缩 20%）。
/// 当收缩后尺寸小于 [minSize] 时返回原始 rect 防止过度收缩。
Rect shrinkRect(Rect rect, double ratio, {double minSize = 10, Size? imageSize}) {
  final dw = rect.width * ratio;
  final dh = rect.height * ratio;
  if (rect.width - dw * 2 < minSize || rect.height - dh * 2 < minSize) {
    return rect;
  }
  final shrunk = Rect.fromLTRB(
    rect.left + dw, rect.top + dh,
    rect.right - dw, rect.bottom - dh,
  );
  if (imageSize == null) return shrunk;
  return shrunk.intersect(Rect.fromLTWH(0, 0, imageSize.width, imageSize.height));
}

/// 两个文字框之间的缝隙区域（交集 y 范围内的 x 间隙）。
/// 用于两字合并后，在文字之间采样底色（纯棋子表面）。
/// 返回 null 如果两框在 y 方向不重叠。
Rect? gapBetweenRects(Rect a, Rect b) {
  // 确保 a 在左、b 在右
  final left = a.center.dx <= b.center.dx ? a : b;
  final right = a.center.dx <= b.center.dx ? b : a;
  // y 方向必须有重叠
  final yTop = max(left.top, right.top);
  final yBot = min(left.bottom, right.bottom);
  if (yTop >= yBot) return null;
  // x 方向：left 右边界 → right 左边界
  final xL = min(left.right, right.right);
  final xR = max(left.right, right.right);
  if (xL >= xR) return null;
  return Rect.fromLTRB(xL, yTop, xR, yBot);
}

/// 计算两个矩形的几何中心连线中点。
Offset midpointBetween(Rect a, Rect b) {
  return Offset(
    (a.center.dx + b.center.dx) / 2,
    (a.center.dy + b.center.dy) / 2,
  );
}

/// 判断两个文字框是否可能在同一棋子上。
/// y 方向有重叠 + x 间距不超过阈值。
bool likelySamePiece(Rect a, Rect b, {double xGapMultiplier = 2.0}) {
  // y 必须有重叠
  if (a.top >= b.bottom || a.bottom <= b.top) return false;
  // x 间距不能太大
  final gap = (a.center.dx - b.center.dx).abs() - (a.width + b.width) / 2;
  final threshold = min(a.height, b.height) * xGapMultiplier;
  return gap < threshold;
}

/// 从接缝线分割采样区域：只返回 [ourCenter] 自己这一侧。
/// 用于两棋子相邻时，防止采样跨过接缝。
/// 自动判断是左右排列还是上下排列。
Rect clipToOwnSide(Rect region, Offset ourCenter, Offset seamPoint,
    {Size? imageSize}) {
  final dx = seamPoint.dx - ourCenter.dx;
  final dy = seamPoint.dy - ourCenter.dy;
  if (dx.abs() < 1 && dy.abs() < 1) return region;

  final Rect clipped;
  if (dx.abs() > dy.abs()) {
    // 左右排列 → 在接缝处垂直切割
    if (ourCenter.dx < seamPoint.dx) {
      clipped = Rect.fromLTRB(region.left, region.top, seamPoint.dx, region.bottom);
    } else {
      clipped = Rect.fromLTRB(seamPoint.dx, region.top, region.right, region.bottom);
    }
  } else {
    // 上下排列 → 水平切割
    if (ourCenter.dy < seamPoint.dy) {
      clipped = Rect.fromLTRB(region.left, region.top, region.right, seamPoint.dy);
    } else {
      clipped = Rect.fromLTRB(region.left, seamPoint.dy, region.right, region.bottom);
    }
  }
  
  if (imageSize == null) return clipped;
  return clipped.intersect(Rect.fromLTWH(0, 0, imageSize.width, imageSize.height));
}
