import 'dart:math' as math;
import 'dart:typed_data';

import 'piece_locator.dart';

/// 从**颜色梯度边图**生成"整颗棋子（面内区域 + 边框环）"的紧致候选。
///
/// 动机（见 `.superpowers/.../diag-seamsplit.md`）：颜色梯度能干净地把两枚相贴
/// 棋子各自圈成"被强边环封闭的内部区域"；但直接拿**面内区域**当四边形会让下游
/// `analyzeColor` 的底色环带采样落到字上（历史回归 `c770667`）。本模块把两块内部
/// 区域按下列步骤还原成**含边框环的整颗四边形**：
///
///  1. 边掩码 `mag ≥ magThreshold`，膨胀 + 闭运算封住小缺口；
///  2. 反相后取连通分量，**不触图像边界**者即为"强边环封闭的内部"（棋子面内区域），
///     按相对尺度 / 长宽比过滤；
///  3. 两组内部区域并集的外接定向框 = 分组内框；
///  4. 分组框四条边沿外法线**走到最外强边**（连续边带行进），得到**整组**四边形
///     （含边框环）；
///  5. 接缝 = 两内部区域质心的中垂线；沿接缝把整组四边形切成**两个逐子四边形**，
///     每个即"整颗棋子（面内 + 边框环）"。
///
/// 纯几何、不涉及颜色类别/尺寸/军衔先验。所有阈值为**相对量**。
List<RectCandidate> pieceQuadsFromEdges(
  Float32List mag,
  int w,
  int h, {
  double magThreshold = 120,
  double minSideFrac = 0.05,
  double maxSideFrac = 0.60,
  double maxAspect = 3.0,
  int bandGapTol = 2,
  double maxGrowFrac = 0.17,
}) {
  if (w <= 0 || h <= 0) return const [];

  // 1. 边掩码：mag ≥ 阈值，膨胀 + 闭运算。
  final raw = Uint8List(w * h);
  for (var i = 0; i < w * h; i++) {
    if (mag[i] >= magThreshold) raw[i] = 1;
  }
  var edge = _dilate(raw, w, h);
  edge = _erode(_dilate(edge, w, h), w, h); // close

  // 2. 反相 + 连通分量：强边环封闭的内部（不触边界）。
  final nonEdge = Uint8List(w * h);
  for (var i = 0; i < w * h; i++) {
    if (edge[i] == 0) nonEdge[i] = 1;
  }
  final comps = _labelComponents(nonEdge, w, h);

  final minSide = w * minSideFrac;
  final maxSide = w * maxSideFrac;
  final plausible = <_Comp>[];
  for (final c in comps) {
    if (c.touchesBorder) continue;
    final long = math.max(c.maxX - c.minX + 1, c.maxY - c.minY + 1).toDouble();
    final short = math.min(c.maxX - c.minX + 1, c.maxY - c.minY + 1).toDouble();
    if (short < minSide || long > maxSide) continue;
    if (long / math.max(1.0, short) > maxAspect) continue;
    plausible.add(c);
  }
  if (plausible.length < 2) return const [];
  plausible.sort((a, b) => b.pixels.length.compareTo(a.pixels.length));
  final c1 = plausible[0];
  final c2 = plausible[1];

  // 3. 两组内部区域并集的外接定向框。
  final unionPix = <int>[...c1.pixels, ...c2.pixels];
  final groupBox = _minAreaBox(unionPix, w);
  if (groupBox == null) return const [];

  // 4. 分组框四条边沿外法线走到最外强边 → 整组四边形。
  final groupQuad = _expandQuadToOuterEdges(groupBox, mag, w, h,
      gapTol: bandGapTol, maxGrowFrac: maxGrowFrac, magThreshold: magThreshold);

  // 5. 接缝（两质心中垂线）→ 切成两个逐子四边形。
  final cen1 = _centroid(c1.pixels, w);
  final cen2 = _centroid(c2.pixels, w);
  final dx = cen2.$1 - cen1.$1;
  final dy = cen2.$2 - cen1.$2;
  final dd = math.sqrt(dx * dx + dy * dy);
  if (dd < 1e-6) return const [];
  // 中垂线：过中点，方向垂直于质心连线（= 棋子长边方向）。
  final midX = (cen1.$1 + cen2.$1) / 2;
  final midY = (cen1.$2 + cen2.$2) / 2;
  final seamNx = dx / dd, seamNy = dy / dd; // 切分轴法向

  final (halfA, halfB) = _splitQuadByLine(groupQuad, midX, midY, seamNx, seamNy);
  if (halfA.length < 3 || halfB.length < 3) return const [];

  // 按质心就近把两半配到两块内部区域。
  final boxes = <_Box>[];
  for (final poly in [halfA, halfB]) {
    final b = _minAreaBoxFromPoints(poly);
    if (b == null) return const [];
    boxes.add(b);
  }
  final dA1 = _boxCenterDist(boxes[0], cen1);
  final dB1 = _boxCenterDist(boxes[1], cen1);
  final firstMesh = dA1 <= dB1 ? boxes[0] : boxes[1];
  final secondMesh = boxes[0] == firstMesh ? boxes[1] : boxes[0];

  return [_boxToCandidate(firstMesh), _boxToCandidate(secondMesh)];
}

// ————————————————————— 内部类型 —————————————————————

class _Comp {
  final List<int> pixels;
  final int minX, minY, maxX, maxY;
  final bool touchesBorder;
  _Comp(this.pixels, this.minX, this.minY, this.maxX, this.maxY, this.touchesBorder);
}

/// 定向框：中心 + 单位长轴 (ux,uy) + 两个半边长 ha（沿长轴）/ hb（沿法向）。
class _Box {
  final double cx, cy, ux, uy, ha, hb;
  const _Box(this.cx, this.cy, this.ux, this.uy, this.ha, this.hb);

  /// 四角点，顺序 左上→右上→右下→左下（相对 (ux,uy)）。
  List<(double, double)> corners() {
    final vx = -uy, vy = ux;
    return [
      (cx - ux * ha - vx * hb, cy - uy * ha - vy * hb),
      (cx + ux * ha - vx * hb, cy + uy * ha - vy * hb),
      (cx + ux * ha + vx * hb, cy + uy * ha + vy * hb),
      (cx - ux * ha + vx * hb, cy - uy * ha + vy * hb),
    ];
  }
}

RectCandidate _boxToCandidate(_Box b) {
  var ang = math.atan2(b.uy, b.ux) * 180.0 / math.pi;
  ang = ang % 180.0;
  if (ang < 0) ang += 180.0;
  return RectCandidate(
    cx: b.cx,
    cy: b.cy,
    sideA: 2 * b.ha,
    sideB: 2 * b.hb,
    angleDeg: ang,
    score: 0,
    edgeSupport: 0,
  );
}

// ————————————————————— 形态学 —————————————————————

Uint8List _dilate(Uint8List mask, int w, int h) {
  final out = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var on = 0;
      for (var dy = -1; dy <= 1 && on == 0; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) continue;
        for (var dx = -1; dx <= 1; dx++) {
          final nx = x + dx;
          if (nx < 0 || nx >= w) continue;
          if (mask[ny * w + nx] == 1) {
            on = 1;
            break;
          }
        }
      }
      out[y * w + x] = on;
    }
  }
  return out;
}

Uint8List _erode(Uint8List mask, int w, int h) {
  final out = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var keep = 1;
      for (var dy = -1; dy <= 1 && keep == 1; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) {
          keep = 0;
          break;
        }
        for (var dx = -1; dx <= 1; dx++) {
          final nx = x + dx;
          if (nx < 0 || nx >= w || mask[ny * w + nx] == 0) {
            keep = 0;
            break;
          }
        }
      }
      out[y * w + x] = keep;
    }
  }
  return out;
}

// ————————————————————— 连通分量（带像素列表） —————————————————————

List<_Comp> _labelComponents(Uint8List mask, int w, int h) {
  final visited = Uint8List(w * h);
  final out = <_Comp>[];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (mask[i] != 1 || visited[i] != 0) continue;
      final pixels = <int>[];
      var minX = x, minY = y, maxX = x, maxY = y;
      var touches = false;
      final q = <int>[i];
      visited[i] = 1;
      while (q.isNotEmpty) {
        final p = q.removeLast();
        pixels.add(p);
        final px = p % w, py = p ~/ w;
        if (px < minX) minX = px;
        if (px > maxX) maxX = px;
        if (py < minY) minY = py;
        if (py > maxY) maxY = py;
        if (px == 0 || py == 0 || px == w - 1 || py == h - 1) touches = true;
        for (var dy = -1; dy <= 1; dy++) {
          final ny = py + dy;
          if (ny < 0 || ny >= h) continue;
          for (var dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) continue;
            final nx = px + dx;
            if (nx < 0 || nx >= w) continue;
            final ni = ny * w + nx;
            if (mask[ni] == 1 && visited[ni] == 0) {
              visited[ni] = 1;
              q.add(ni);
            }
          }
        }
      }
      out.add(_Comp(pixels, minX, minY, maxX, maxY, touches));
    }
  }
  return out;
}

(double, double) _centroid(List<int> pixels, int w) {
  double sx = 0, sy = 0;
  for (final p in pixels) {
    sx += p % w;
    sy += p ~/ w;
  }
  return (sx / pixels.length, sy / pixels.length);
}

// ————————————————————— 最小面积外接框（凸包 + 旋转卡壳） —————————————————————

_Box? _minAreaBox(List<int> pixels, int w) {
  final pts = <(double, double)>[
    for (final p in pixels) (p % w.toDouble(), (p ~/ w).toDouble()),
  ];
  return _minAreaBoxFromPoints(pts);
}

_Box? _minAreaBoxFromPoints(List<(double, double)> pts) {
  if (pts.length < 3) return null;
  final hull = _convexHull(pts);
  if (hull.length < 3) {
    // 退化：单点/共线。仍返回一个零宽框（下游无用但避免崩溃）。
    var x0 = pts[0].$1, x1 = pts[0].$1, y0 = pts[0].$2, y1 = pts[0].$2;
    for (final p in pts) {
      if (p.$1 < x0) x0 = p.$1;
      if (p.$1 > x1) x1 = p.$1;
      if (p.$2 < y0) y0 = p.$2;
      if (p.$2 > y1) y1 = p.$2;
    }
    final cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
    return _Box(cx, cy, 1, 0, math.max((x1 - x0) / 2, 1e-6), math.max((y1 - y0) / 2, 1e-6));
  }
  var bestArea = double.infinity;
  double bux = 1, buy = 0, bha = 0, bhb = 0, bcx = 0, bcy = 0;
  final m = hull.length;
  for (var e = 0; e < m; e++) {
    final a = hull[e];
    final b = hull[(e + 1) % m];
    var ux = b.$1 - a.$1, uy = b.$2 - a.$2;
    final ul = math.sqrt(ux * ux + uy * uy);
    if (ul < 1e-9) continue;
    ux /= ul;
    uy /= ul;
    final vx = -uy, vy = ux;
    var minU = double.infinity, maxU = double.negativeInfinity;
    var minV = double.infinity, maxV = double.negativeInfinity;
    for (final p in hull) {
      final pu = p.$1 * ux + p.$2 * uy;
      final pv = p.$1 * vx + p.$2 * vy;
      if (pu < minU) minU = pu;
      if (pu > maxU) maxU = pu;
      if (pv < minV) minV = pv;
      if (pv > maxV) maxV = pv;
    }
    final area = (maxU - minU) * (maxV - minV);
    if (area < bestArea) {
      bestArea = area;
      bux = ux;
      buy = uy;
      bha = (maxU - minU) / 2;
      bhb = (maxV - minV) / 2;
      final cu = (minU + maxU) / 2, cv = (minV + maxV) / 2;
      bcx = cu * ux + cv * vx;
      bcy = cu * uy + cv * vy;
    }
  }
  return _Box(bcx, bcy, bux, buy, bha, bhb);
}

List<(double, double)> _convexHull(List<(double, double)> pts) {
  final sorted = [...pts]..sort((a, b) {
      if (a.$1 != b.$1) return a.$1.compareTo(b.$1);
      return a.$2.compareTo(b.$2);
    });
  double cross((double, double) o, (double, double) a, (double, double) b) =>
      (a.$1 - o.$1) * (b.$2 - o.$2) - (a.$2 - o.$2) * (b.$1 - o.$1);
  final lower = <(double, double)>[];
  for (final p in sorted) {
    while (lower.length >= 2 &&
        cross(lower[lower.length - 2], lower[lower.length - 1], p) <= 0) {
      lower.removeLast();
    }
    lower.add(p);
  }
  final upper = <(double, double)>[];
  for (final p in sorted.reversed) {
    while (upper.length >= 2 &&
        cross(upper[upper.length - 2], upper[upper.length - 1], p) <= 0) {
      upper.removeLast();
    }
    upper.add(p);
  }
  lower.removeLast();
  upper.removeLast();
  return [...lower, ...upper];
}

// ————————————————————— 边扩展 & 接缝切分 —————————————————————

/// 沿分组框四条边的外法线走到**最外强边**：每条边采样若干点，沿法线逐像素行进，
/// 记录"连续边带"（允许 [gapTol] 像素空隙）内最远的强边像素偏移，取中位。
/// 四条边偏移对中位数做离群夹取（边框环厚度沿整颗棋子近似一致）。
List<(double, double)> _expandQuadToOuterEdges(
  _Box box,
  Float32List mag,
  int w,
  int h, {
  required int gapTol,
  required double maxGrowFrac,
  required double magThreshold,
}) {
  final cs = box.corners();
  // 四条边：外法线单位向量。
  final normals = <(double, double)>[];
  for (var e = 0; e < 4; e++) {
    final p0 = cs[e];
    final p1 = cs[(e + 1) % 4];
    final mx = (p0.$1 + p1.$1) / 2, my = (p0.$2 + p1.$2) / 2;
    var nx = mx - box.cx, ny = my - box.cy;
    final nl = math.sqrt(nx * nx + ny * ny);
    if (nl < 1e-9) {
      nx = 0;
      ny = 0;
    } else {
      nx /= nl;
      ny /= nl;
    }
    normals.add((nx, ny));
  }

  // 每条边：采样 20 点，沿外法线行进找"连续边带"最外强边偏移，取中位。
  final dists = <double>[];
  for (var e = 0; e < 4; e++) {
    final p0 = cs[e];
    final p1 = cs[(e + 1) % 4];
    final nx = normals[e].$1, ny = normals[e].$2;
    final len = math.sqrt((p1.$1 - p0.$1) * (p1.$1 - p0.$1) +
        (p1.$2 - p0.$2) * (p1.$2 - p0.$2));
    final maxGrow = math.max(1, (maxGrowFrac * len).floor());
    final ds = <double>[];
    const samples = 20;
    for (var s = 0; s < samples; s++) {
      final t = 0.25 + 0.5 * s / (samples - 1);
      final bx = p0.$1 + (p1.$1 - p0.$1) * t;
      final by = p0.$2 + (p1.$2 - p0.$2) * t;
      var seen = false, last = 0, gap = 0;
      for (var o = 1; o <= maxGrow; o++) {
        final x = (bx + nx * o).round();
        final y = (by + ny * o).round();
        final strong = x >= 0 && y >= 0 && x < w && y < h && mag[y * w + x] >= magThreshold;
        if (strong) {
          seen = true;
          last = o;
          gap = 0;
        } else {
          gap++;
          if (seen && gap > gapTol) break;
        }
      }
      ds.add(last.toDouble());
    }
    ds.sort();
    dists.add(ds[(ds.length - 1) ~/ 2]);
  }

  // 边框环厚度沿整颗棋子近似一致：对离群侧做中位夹取。
  final sortedD = [...dists]..sort();
  final med = sortedD[(sortedD.length - 1) ~/ 2];

  // 平移后的四条边（点 + 单位方向），相邻求交得四角。
  final lx = List<double>.filled(4, 0);
  final ly = List<double>.filled(4, 0);
  final ldx = List<double>.filled(4, 0);
  final ldy = List<double>.filled(4, 0);
  for (var e = 0; e < 4; e++) {
    final p0 = cs[e];
    final p1 = cs[(e + 1) % 4];
    final nx = normals[e].$1, ny = normals[e].$2;
    var d = dists[e];
    if (d > med + 3) d = med;
    lx[e] = p0.$1 + nx * d;
    ly[e] = p0.$2 + ny * d;
    final dx = p1.$1 - p0.$1, dy = p1.$2 - p0.$2;
    final dl = math.sqrt(dx * dx + dy * dy);
    ldx[e] = dx / dl;
    ldy[e] = dy / dl;
  }
  final out = <(double, double)>[];
  for (var e = 0; e < 4; e++) {
    final f = (e + 1) % 4;
    final ip = _intersectLines(lx[e], ly[e], ldx[e], ldy[e], lx[f], ly[f], ldx[f], ldy[f]);
    out.add(ip ?? (lx[e], ly[e]));
  }
  return out;
}

/// 两条直线的交点（参数式 p + t·d）。
(double, double)? _intersectLines(
    double x1, double y1, double dx1, double dy1,
    double x2, double y2, double dx2, double dy2) {
  final det = dx1 * dy2 - dy1 * dx2;
  if (det.abs() < 1e-9) return null;
  final t = ((x2 - x1) * dy2 - (y2 - y1) * dx2) / det;
  return (x1 + dx1 * t, y1 + dy1 * t);
}

/// 用直线（过 [mx],[my]，法向 ([nx],[ny])）把四边形 [quad] 切成两半多边形。
(List<(double, double)>, List<(double, double)>) _splitQuadByLine(
    List<(double, double)> quad, double mx, double my, double nx, double ny) {
  final a = <(double, double)>[];
  final b = <(double, double)>[];
  final m = quad.length;
  double side((double, double) p) => (p.$1 - mx) * nx + (p.$2 - my) * ny;
  for (var i = 0; i < m; i++) {
    final j = (i + 1) % m;
    final pi = quad[i];
    final pj = quad[j];
    final si = side(pi);
    final sj = side(pj);
    if (si <= 0) a.add(pi);
    if (si >= 0) b.add(pi);
    if ((si <= 0 && sj > 0) || (sj <= 0 && si > 0)) {
      final t = si / (si - sj);
      final p = (pi.$1 + (pj.$1 - pi.$1) * t, pi.$2 + (pj.$2 - pi.$2) * t);
      a.add(p);
      b.add(p);
    }
  }
  return (a, b);
}

double _boxCenterDist(_Box b, (double, double) p) {
  final dx = b.cx - p.$1, dy = b.cy - p.$2;
  return math.sqrt(dx * dx + dy * dy);
}
