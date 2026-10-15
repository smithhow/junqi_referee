import 'dart:math' as math;
import 'dart:typed_data';

import '../utils/binary_image.dart';
import 'piece_locator.dart' show RectCandidate;

/// 由**颜色梯度边图**的“封闭内部区域”生成紧致候选。
///
/// 背景（证据见 `diag-contours.md`，主机 cv2 原型）：两枚相贴棋子会在颜色梯度
/// 边图（逐通道 Sobel，`mag=√(mR²+mG²+mB²) ≥ ~120`）上各自形成**闭合环**——
/// 两子之间的**接缝本身就是一条强闭合边**。因此取“被边环围住的内部”
/// （非边掩码里**不接触图像边界**的连通分量）就能把两子干净分开：每个内部
/// ≈100×69 工作像素、填充率 ~0.6；而“外轮廓”会把两子**并成一个并集**。
///
/// 做法（全静态、无 OpenCV，复用 [connectedComponents]）：
///   1. 边掩码 = `mag ≥ magThreshold`；
///   2. 可选二值膨胀 [dilate] 像素，闭合小缺口；
///   3. 取反 → 非边掩码，稠密连通分量（`step: 1`）；
///   4. 保留：(i) **不触边**（封闭）且 (ii) 尺度合理（相对工作宽 `0.05~0.6`）
///      且大致方正的内部区域；
///   5. 对每个区域拟合**定向四边形**（凸包 + 旋转卡壳最小面积外接矩形）。
///
/// `score`/`edgeSupport` 留 0，交由下游 [scoreRect]（与 Hough 候选同一口径）打分。
/// 纯几何，不涉及任何颜色类别。
/// [includeFrameTouch]：非封闭棋子（探出画面 / 被遮挡）的可见面本身就是
/// 一块触画面边界的"内部区域"——它被棋子的可见直边（上/右/下）与画面边界
/// （缺边那一侧）围住。开启后额外把**触画面边界的棋子尺寸**内部区域也纳入，
/// 供"不要求闭合、用可见边定面"的补位路径使用。默认 false = 逐位保持原行为
/// （居中/封闭棋子零影响）。
List<RectCandidate> pieceRegionsFromEdges(
  Float32List mag,
  int w,
  int h, {
  double magThreshold = 120,
  int dilate = 1,
  bool includeFrameTouch = false,
}) {
  final edge = Uint8List(w * h);
  for (var i = 0; i < w * h; i++) {
    edge[i] = mag[i] >= magThreshold ? 1 : 0;
  }
  final edgeD = dilate > 0 ? _dilate(edge, w, h, dilate) : edge;

  final nonEdge = Uint8List(w * h);
  for (var i = 0; i < w * h; i++) {
    nonEdge[i] = edgeD[i] == 1 ? 0 : 1;
  }

  final comps = connectedComponents(nonEdge, w, h, step: 1);
  // 与 [connectedComponents] 同口径（栅格扫描发现序）的分量像素集合，
  // 供拟合定向四边形用。
  final pixelSets = _regionPixelsInOrder(nonEdge, w, h);
  assert(pixelSets.length == comps.length,
      '分量发现序应与 connectedComponents 一致');

  final minSide = w * 0.05;
  final maxSide = w * 0.6;

  final out = <RectCandidate>[];
  for (var k = 0; k < comps.length; k++) {
    final c = comps[k];
    final touches =
        c.x <= 0 || c.y <= 0 || c.x + c.w >= w || c.y + c.h >= h;
    // (i) 封闭：不接触图像边界（任一像素在首/末行或首/末列）。
    //     出画/被遮挡的可见面（[includeFrameTouch]）例外。
    if (touches && !includeFrameTouch) continue;
    // (ii) 尺度：长边 ≤0.6w、短边 ≥0.05w、且大致方正（长/短 ≤3）。
    //     长边上限同时把画面外的整块背景（触边、巨大）挡在门外。
    final longSide = math.max(c.w, c.h).toDouble();
    final shortSide = math.min(c.w, c.h).toDouble();
    if (longSide > maxSide || shortSide < minSide) continue;
    if (longSide > 3.0 * shortSide) continue;

    final rect = _minAreaRect(pixelSets[k], w);
    if (rect == null) continue;
    out.add(RectCandidate(
      cx: rect.$1,
      cy: rect.$2,
      sideA: rect.$3,
      sideB: rect.$4,
      angleDeg: rect.$5,
      score: 0,
      edgeSupport: 0,
    ));
  }
  return out;
}

/// 二值膨胀 [src]（8 邻域，半径 [radius]）。返回新掩码。
Uint8List _dilate(Uint8List src, int w, int h, int radius) {
  final out = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (src[y * w + x] != 1) continue;
      for (var dy = -radius; dy <= radius; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) continue;
        for (var dx = -radius; dx <= radius; dx++) {
          final nx = x + dx;
          if (nx < 0 || nx >= w) continue;
          out[ny * w + nx] = 1;
        }
      }
    }
  }
  return out;
}

/// 按栅格扫描发现序遍历前景分量，返回每个分量的像素下标集合。
///
/// 与 [connectedComponents] 的发现序**严格一致**（都是 y 主序、x 次序，遇到
/// 未访问前景像素即泛洪），故可与 `comps` 按下标一一对应。邻接语义同
/// [connectedComponents] 的稠密口径（8 邻域、距离 1）。
List<List<int>> _regionPixelsInOrder(Uint8List mask, int w, int h) {
  final visited = Uint8List(w * h);
  final out = <List<int>>[];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (mask[i] != 1 || visited[i] == 1) continue;
      final px = <int>[];
      final stack = <int>[i];
      visited[i] = 1;
      while (stack.isNotEmpty) {
        final p = stack.removeLast();
        px.add(p);
        final py = p ~/ w, pxx = p % w;
        for (var dy = -1; dy <= 1; dy++) {
          final ny = py + dy;
          if (ny < 0 || ny >= h) continue;
          for (var dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) continue;
            final nx = pxx + dx;
            if (nx < 0 || nx >= w) continue;
            final ni = ny * w + nx;
            if (mask[ni] == 1 && visited[ni] == 0) {
              visited[ni] = 1;
              stack.add(ni);
            }
          }
        }
      }
      out.add(px);
    }
  }
  return out;
}

/// 一组像素的最小面积外接矩形（凸包 + 旋转卡壳枚举边方向）。
///
/// 返回 `(cx, cy, sideA, sideB, angleDeg)`，语义与 [RectCandidate] 一致：
/// `sideA` 沿 `angleDeg`、`sideB` 沿其法向。用**最小面积**而非 PCA：方块/近方
/// 区域协方差各向同性，PCA 主轴不定，会给出 45° 放大外包框（面积翻倍）；
/// 旋转卡壳对任意形状给出真正最紧的定向框。
(double, double, double, double, double)? _minAreaRect(List<int> pixels, int w) {
  if (pixels.isEmpty) return null;
  final pts = <(double, double)>[
    for (final p in pixels) ((p % w).toDouble(), (p ~/ w).toDouble()),
  ];
  final hull = _convexHull(pts);
  if (hull.length < 3) return null;

  var bestArea = double.infinity;
  var best = (0.0, 0.0, 0.0, 0.0, 0.0);
  for (var i = 0; i < hull.length; i++) {
    final a = hull[i];
    final b = hull[(i + 1) % hull.length];
    final ex = b.$1 - a.$1, ey = b.$2 - a.$2;
    final len = math.sqrt(ex * ex + ey * ey);
    if (len < 1e-9) continue;
    final ux = ex / len, uy = ey / len; // 一条边方向
    final vx = -uy, vy = ux; // 法向
    var minU = double.infinity, maxU = -double.infinity;
    var minV = double.infinity, maxV = -double.infinity;
    for (final p in hull) {
      final u = p.$1 * ux + p.$2 * uy;
      final v = p.$1 * vx + p.$2 * vy;
      if (u < minU) minU = u;
      if (u > maxU) maxU = u;
      if (v < minV) minV = v;
      if (v > maxV) maxV = v;
    }
    final wU = maxU - minU, wV = maxV - minV;
    final area = wU * wV;
    if (area < bestArea) {
      bestArea = area;
      final uc = (minU + maxU) / 2, vc = (minV + maxV) / 2;
      final cx = uc * ux + vc * vx;
      final cy = uc * uy + vc * vy;
      var ang = math.atan2(uy, ux) * 180.0 / math.pi % 180.0;
      if (ang < 0) ang += 180.0;
      best = (cx, cy, wU, wV, ang);
    }
  }
  return best;
}

/// 凸包（Andrew 单调链），返回逆时针有序顶点。
List<(double, double)> _convexHull(List<(double, double)> pts) {
  final ps = [...pts]..sort((p, q) {
      final c = p.$1.compareTo(q.$1);
      return c != 0 ? c : p.$2.compareTo(q.$2);
    });
  if (ps.length <= 1) return ps;
  double cross((double, double) o, (double, double) a, (double, double) b) =>
      (a.$1 - o.$1) * (b.$2 - o.$2) - (a.$2 - o.$2) * (b.$1 - o.$1);
  final lower = <(double, double)>[];
  for (final p in ps) {
    while (lower.length >= 2 &&
        cross(lower[lower.length - 2], lower.last, p) <= 0) {
      lower.removeLast();
    }
    lower.add(p);
  }
  final upper = <(double, double)>[];
  for (final p in ps.reversed) {
    while (upper.length >= 2 &&
        cross(upper[upper.length - 2], upper.last, p) <= 0) {
      upper.removeLast();
    }
    upper.add(p);
  }
  lower.removeLast();
  upper.removeLast();
  return [...lower, ...upper];
}
