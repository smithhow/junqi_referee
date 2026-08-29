import 'dart:math' show max, min;
import 'dart:ui' show Rect, Offset, Size;

/// 从 OCR 几何信息中计算像素采集区和两字中心。
///
/// 返回 (scanArea, charCenter1?, charCenter2?)
/// - scanArea: axis-aligned 采集区（粗略包含文字，用于 k-means 像素收集）
/// - charCenter1/2: 两字几何中心（为 null 表示单字 / 无信息）
///
/// 不再构建紧框——紧框交给 analyzeColor 内的 text pixel projection 完成。
({Rect scanArea, Offset? charCenter1, Offset? charCenter2})
    computeTextRegionFromGeometry(
  Rect primaryBox,
  List<Offset>? primaryCorners, {
  List<Rect>? siblingTextRegions,
  Size? imageSize,
}) {
  // === Case A: 两个字都有独立的 OCR box ===
  if (siblingTextRegions != null && siblingTextRegions.isNotEmpty) {
    final c1 = primaryBox.center;
    final c2 = siblingTextRegions.first.center;
    final scan = primaryBox.expandToInclude(siblingTextRegions.first);
    return (
      scanArea: _clampToImageBounds(scan, imageSize),
      charCenter1: c1,
      charCenter2: c2,
    );
  }
  // === Case B: 两个字已合并，cornerPoints 含 8 点（4+4）===
  if (primaryCorners != null && primaryCorners.length >= 8) {
    double sx1 = 0, sy1 = 0, sx2 = 0, sy2 = 0;
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    for (int i = 0; i < 8; i++) {
      final p = primaryCorners[i];
      if (p.dx < minX) minX = p.dx; if (p.dy < minY) minY = p.dy;
      if (p.dx > maxX) maxX = p.dx; if (p.dy > maxY) maxY = p.dy;
      if (i < 4) { sx1 += p.dx; sy1 += p.dy; }
      else { sx2 += p.dx; sy2 += p.dy; }
    }
    final scan = Rect.fromLTRB(minX, minY, maxX, maxY);
    return (
      scanArea: _clampToImageBounds(scan, imageSize),
      charCenter1: Offset(sx1 / 4, sy1 / 4),
      charCenter2: Offset(sx2 / 4, sy2 / 4),
    );
  }
  // === Case C: 单行文字（4 个 cornerPoints）===
  if (primaryCorners != null && primaryCorners.length >= 4) {
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    for (int i = 0; i < 4; i++) {
      final p = primaryCorners[i];
      if (p.dx < minX) minX = p.dx; if (p.dy < minY) minY = p.dy;
      if (p.dx > maxX) maxX = p.dx; if (p.dy > maxY) maxY = p.dy;
    }
    return (
      scanArea: _clampToImageBounds(Rect.fromLTRB(minX, minY, maxX, maxY), imageSize),
      charCenter1: null,
      charCenter2: null,
    );
  }
  // === Case D: 完全无信息 → 回退原始 box ===
  return (
    scanArea: _clampToImageBounds(primaryBox, imageSize),
    charCenter1: null,
    charCenter2: null,
  );
}

/// 将矩形裁剪到图像有效范围，防止负坐标或越界
Rect _clampToImageBounds(Rect rect, Size? imageSize) {
  if (imageSize == null) return rect;
  return rect.intersect(Rect.fromLTWH(0, 0, imageSize.width, imageSize.height));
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
  final xL = left.right;
  final xR = right.left;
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
