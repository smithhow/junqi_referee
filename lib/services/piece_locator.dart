import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../models/piece_color.dart';
import '../models/rank.dart';
import '../utils/char_knowledge.dart';
import '../utils/rank_mapping.dart';
import '../utils/rank_voting.dart';
import 'color_classifier.dart';
import 'line_detector.dart';
import 'blob_quad.dart';
import 'ocr_service.dart';
import 'pair_regions.dart';
import 'region_quad.dart';

/// 一个矩形候选。
///
/// 表示成"中心 + 两条边长 + 朝向"，而不是四个角点——因为构造它的两条
/// 平行线本身就是轴，边长/朝向更贴近来源，打分时也更好算。
///
/// **朝向与边长的关系（易错点）**：
/// 设 a 组是两条平行线（法线角 `n`，rho 分别为 ρ₁、ρ₂），b 组与其垂直。
/// 则 `sideA = |ρ₁ - ρ₂|` —— 这是**沿法线方向**量出来的距离，
/// 所以 `sideA` 的延展方向 = 法线方向 `n`。
/// 本类的 `angleDeg` 因此**等于 a 组的法线角**（= `LineSegment.normalDeg`），
/// 表示 `sideA` 沿哪个方向延展；`sideB` 沿其法向（即 a 组线段自身的方向）。
class RectCandidate {
  final double cx, cy;
  final double sideA, sideB; // sideA 沿 angleDeg；sideB 沿 angleDeg 的法向
  final double angleDeg;
  final double score;
  final double edgeSupport;

  /// 范围钳制：非默认时，[corners()] 会把每个角点钳到
  /// `[minX, maxX]×[minY, maxY]` 内（见 [clampedTo]）。
  ///
  /// **为什么需要钳制**：棋子探出画面边界时（“出画”棋子），未钳制的四边形
  /// 角点会得到负坐标/越界坐标。下游 `analyzeColor` 的 periphery 环带、
  /// `_recoverByHue` 采样区都按“外接框边界一圈”取底色（框一旦探出画面，
  /// 画面内像素相对框边界就不再是“边界一圈”，底色采样失效），OCR 扫描区
  /// 也会跨出画面。钳到画面边界后，下游只采样可见（画面内）部分。
  ///
  /// 注意：平行四边形钳角后一般不再是平行四边形，但仍是**凸**四边形且保持
  /// 顶点的循环顺序（左上→右上→右下→左下），`analyzeColor` 的凸四边形
  /// 判定（`_pointInQuad`）不受影响。
  final double minX, minY, maxX, maxY;

  /// 色块轮廓四边形（一般四边形，四角）。为空时 [corners] 用 sideA/sideB/angle
  /// 的理想矩形（旧行为）。接缝即相邻两色块共享边。
  final List<(double, double)>? rawCorners;

  const RectCandidate({
    required this.cx,
    required this.cy,
    required this.sideA,
    required this.sideB,
    required this.angleDeg,
    required this.score,
    required this.edgeSupport,
    this.minX = double.negativeInfinity,
    this.minY = double.negativeInfinity,
    this.maxX = double.infinity,
    this.maxY = double.infinity,
    this.rawCorners,
  });

  RectCandidate copyWith({double? score, double? edgeSupport}) => RectCandidate(
    cx: cx,
    cy: cy,
    sideA: sideA,
    sideB: sideB,
    angleDeg: angleDeg,
    score: score ?? this.score,
    edgeSupport: edgeSupport ?? this.edgeSupport,
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
    rawCorners: rawCorners,
  );

  /// 返回钳制到图像范围 `[0, imageW]×[0, imageH]` 的副本（仅 [corners()]
  /// 生效，中心/边长/朝向等原始几何不变）。见 [minX]/[maxX] 的注释。
  RectCandidate clampedTo(double imageW, double imageH) => RectCandidate(
    cx: cx,
    cy: cy,
    sideA: sideA,
    sideB: sideB,
    angleDeg: angleDeg,
    score: score,
    edgeSupport: edgeSupport,
    minX: 0,
    minY: 0,
    maxX: imageW,
    maxY: imageH,
    rawCorners: rawCorners,
  );

  /// 四角点，顺序 左上→右上→右下→左下（相对 angleDeg 的局部坐标）。
  /// 若设置了 [minX]~[maxY] 钳制范围，则每个角点先按平行四边形算出，
  /// 再各自钳到范围内（保证在画面内）。
  List<(double, double)> corners() {
    double c(double v, double lo, double hi) => math.min(math.max(v, lo), hi);
    final rc = rawCorners;
    if (rc != null && rc.length == 4) {
      return [
        (c(rc[0].$1, minX, maxX), c(rc[0].$2, minY, maxY)),
        (c(rc[1].$1, minX, maxX), c(rc[1].$2, minY, maxY)),
        (c(rc[2].$1, minX, maxX), c(rc[2].$2, minY, maxY)),
        (c(rc[3].$1, minX, maxX), c(rc[3].$2, minY, maxY)),
      ];
    }
    final t = angleDeg * math.pi / 180.0;
    final ux = math.cos(t), uy = math.sin(t); // 沿 sideA
    final vx = -uy, vy = ux; // 法向，沿 sideB
    final ha = sideA / 2, hb = sideB / 2;
    return [
      (
        c(cx - ux * ha - vx * hb, minX, maxX),
        c(cy - uy * ha - vy * hb, minY, maxY),
      ),
      (
        c(cx + ux * ha - vx * hb, minX, maxX),
        c(cy + uy * ha - vy * hb, minY, maxY),
      ),
      (
        c(cx + ux * ha + vx * hb, minX, maxX),
        c(cy + uy * ha + vy * hb, minY, maxY),
      ),
      (
        c(cx - ux * ha + vx * hb, minX, maxX),
        c(cy - uy * ha + vy * hb, minY, maxY),
      ),
    ];
  }

  double get area => sideA * sideB;

  @override
  String toString() =>
      'Rect(θ=${angleDeg.toStringAsFixed(0)}° '
      '${sideA.toStringAsFixed(0)}x${sideB.toStringAsFixed(0)} '
      '@(${cx.toStringAsFixed(0)},${cy.toStringAsFixed(0)}) '
      'support=${edgeSupport.toStringAsFixed(2)})';
}

/// 由一般四边形（色块轮廓）构造 [RectCandidate]：cx/cy 取质心，sideA/sideB
/// 取对边平均，angleDeg 取首边方向；真实四角存进 rawCorners。
RectCandidate _rectFromQuad(List<(double, double)> q) {
  var cx = 0.0, cy = 0.0;
  for (final p in q) {
    cx += p.$1;
    cy += p.$2;
  }
  cx /= q.length;
  cy /= q.length;
  final sides = <double>[];
  final angles = <double>[];
  for (var i = 0; i < q.length; i++) {
    final a = q[i], b = q[(i + 1) % q.length];
    final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
    sides.add(math.sqrt(dx * dx + dy * dy));
    angles.add(math.atan2(dy, dx));
  }
  final sideA = (sides[0] + sides[2]) / 2;
  final sideB = (sides[1] + sides[3]) / 2;
  var ang = angles[0] * 180 / math.pi;
  ang %= 180;
  if (ang < 0) ang += 180;
  return RectCandidate(
    cx: cx,
    cy: cy,
    sideA: sideA,
    sideB: sideB,
    angleDeg: ang,
    score: 0.9,
    edgeSupport: 0.9,
    rawCorners: q,
  );
}

/// 由直线段构造矩形候选。
///
/// 判据（用户口述的"找像"）：两条平行线 + 垂直的两条平行线。
/// 这里在 [LineSegment] 的角度上做：任取两组线 `(a1,a2)` 与 `(b1,b2)`，
/// 若 a 组方向与 b 组方向近似垂直，且各自两条线近似平行，则四线围成一矩形。
///
/// 纯几何，**不涉及颜色**。所有长度阈值为绝对像素（调用方按工作分辨率给）。
///
/// **紧致性（2026-10-17）**：直线段来自 [detectLines]，已带有限端点
/// `(ax,ay)-(bx,by)`。若只用无限直线配对，会把两颗相邻棋子各自的一条外边
/// 当成矩形两边，得到跨两子的"并集"。因此这里在无限直线配对之外，还要求：
/// 1. A 组的每条线段沿 B 方向的实际跨度要覆盖 B 组间距的大部分；
/// 2. B 组同理覆盖 A 组间距；
/// 3. 两组之间不能夹着一条"居中且横穿"的同向线段（两颗棋子的接缝就是这种线）。
///
/// 这样矩形由**实际线段**围成，而不是由线的无限延长围成；并集会被第 3 条挡掉，
/// 两颗棋子分别由“外边 + 接缝”围成两个紧四边形。
///
/// 若线段端点退化（旧调用方/手工构造的无限直线），自动回退到旧行为，
/// 保证既有调用不受影响。
///
/// **复杂度**：本实现是四重循环（O(n⁴)），且每次候选还要扫一遍线做紧致性检查
/// （O(n)）。故**调用前必须先限制线数** —— 见 [selectLinesForRects]。
List<RectCandidate> candidateRects(
  List<LineSegment> lines, {
  double angleTolDeg = 12,
  double minSidePx = 40,
  double maxSidePx = 1e9,
  double minAspectRatio = 0.55,
  double maxAspectRatio = 1.8,
  double minExtentFrac = 0.30,
}) {
  final bounded = lines.where(_hasEndpoints).toList(growable: false);
  // 只要有一根线没有端点，就走旧路径：这是“线段范围退化”的兼容闸门。
  if (bounded.length != lines.length || bounded.length < 4) {
    return _candidateRectsFromLines(
      lines,
      angleTolDeg: angleTolDeg,
      minSidePx: minSidePx,
      maxSidePx: maxSidePx,
    );
  }

  final out = <_QuadSeed>[];
  for (var i = 0; i < bounded.length; i++) {
    for (var j = i + 1; j < bounded.length; j++) {
      final a1 = bounded[i], a2 = bounded[j];
      if (_angDiff(a1.normalDeg, a2.normalDeg) > angleTolDeg) continue;
      // 非严格平行时 |rho 差| 会高估/低估实际边长；只用它做宽松预筛，
      // 真正的边长由四条直线的交点算出（与主机原型一致）。
      final rhoSepA = (a1.rho - a2.rho).abs();
      if (rhoSepA < minSidePx * 0.25 || rhoSepA > maxSidePx * 3.0) continue;

      for (var k = 0; k < bounded.length; k++) {
        for (var l = k + 1; l < bounded.length; l++) {
          final b1 = bounded[k], b2 = bounded[l];
          if (_angDiff(b1.normalDeg, b2.normalDeg) > angleTolDeg) continue;
          if ((_angDiff(b1.normalDeg, a1.normalDeg) - 90).abs() > angleTolDeg) {
            continue;
          }
          final rhoSepB = (b1.rho - b2.rho).abs();
          if (rhoSepB < minSidePx * 0.25 || rhoSepB > maxSidePx * 3.0) {
            continue;
          }

          final p11 = _intersect(a1, b1);
          final p12 = _intersect(a1, b2);
          final p21 = _intersect(a2, b1);
          final p22 = _intersect(a2, b2);
          if (p11 == null || p12 == null || p21 == null || p22 == null) {
            continue;
          }
          final pts = _orderQuad([p11, p12, p21, p22]);
          final sides = <double>[];
          for (var q = 0; q < 4; q++) {
            final p = pts[q], r = pts[(q + 1) % 4];
            sides.add(math.sqrt(
              (r.$1 - p.$1) * (r.$1 - p.$1) +
                  (r.$2 - p.$2) * (r.$2 - p.$2),
            ));
          }
          final mn = sides.reduce(math.min);
          final mx = sides.reduce(math.max);
          if (mn < minSidePx || mx > maxSidePx) continue;
          final aspect = mx / math.max(1e-6, mn);
          if (aspect < minAspectRatio || aspect > maxAspectRatio) continue;
          // 对边长度差（非平行四边形/透视）过大 -> 不是单颗棋子的紧四边形。
          if ((sides[0] - sides[2]).abs() / math.max(sides[0], sides[2]) >
              0.35) {
            continue;
          }
          if ((sides[1] - sides[3]).abs() / math.max(sides[1], sides[3]) >
              0.35) {
            continue;
          }
          // 四角接近直角（70°–110°）。
          // 长宽比 >2 的候选只能是"两颗棋子短边相接的并集"——应是矩形。
          // 若角度明显偏离直角，说明四条线围成的是斜框（不是并集），必须拒绝，
          // 否则会被 splitUnionQuadBySeam 误切成半颗棋子（实测：排长只框一个字）。
          final isUnionLike = aspect > 2.0;
          const loDeg = 70.0, hiDeg = 110.0;
          const unionLoDeg = 76.0, unionHiDeg = 104.0;
          var anglesOk = true;
          for (var q = 0; q < 4; q++) {
            final p0 = pts[(q + 3) % 4], p1 = pts[q], p2 = pts[(q + 1) % 4];
            final v1x = p0.$1 - p1.$1, v1y = p0.$2 - p1.$2;
            final v2x = p2.$1 - p1.$1, v2y = p2.$2 - p1.$2;
            final dot = v1x * v2x + v1y * v2y;
            final n1 = math.sqrt(v1x * v1x + v1y * v1y);
            final n2 = math.sqrt(v2x * v2x + v2y * v2y);
            final cosA = (dot / math.max(1e-9, n1 * n2)).clamp(-1.0, 1.0);
            final ang = math.acos(cosA) * 180.0 / math.pi;
            final lo = isUnionLike ? unionLoDeg : loDeg;
            final hi = isUnionLike ? unionHiDeg : hiDeg;
            if (ang < lo || ang > hi) {
              anglesOk = false;
              break;
            }
          }
          if (!anglesOk) continue;

          // 端点覆盖（保留原判据，防止远隔平行线凭无限延长外扩成并集）
          final aLo = math.min(a1.rho, a2.rho);
          final aHi = math.max(a1.rho, a2.rho);
          final a1Span = _span(a1, a1.normalDeg, alongNormal: false);
          final a2Span = _span(a2, a1.normalDeg, alongNormal: false);
          final b1T = _project(b1, a1.normalDeg, alongNormal: false);
          final b2T = _project(b2, a1.normalDeg, alongNormal: false);
          final bLo = math.min(b1T, b2T);
          final bHi = math.max(b1T, b2T);
          final ca1 = _coverage(a1Span.$1, a1Span.$2, bLo, bHi);
          final ca2 = _coverage(a2Span.$1, a2Span.$2, bLo, bHi);
          if (ca1 < minExtentFrac || ca2 < minExtentFrac) continue;

          final b1Span = _span(b1, a1.normalDeg, alongNormal: true);
          final b2Span = _span(b2, a1.normalDeg, alongNormal: true);
          final cb1 = _coverage(b1Span.$1, b1Span.$2, aLo, aHi);
          final cb2 = _coverage(b2Span.$1, b2Span.$2, aLo, aHi);
          if (cb1 < minExtentFrac || cb2 < minExtentFrac) continue;

          // sideA 沿 a1.normalDeg：取方向最接近它的一对对边求平均；
          // sideB 取另一对。这样非严格平行线的实际交点边长才被保留。
          final dirs = <double>[];
          for (var q = 0; q < 4; q++) {
            final p = pts[q], r = pts[(q + 1) % 4];
            var d = math.atan2(r.$2 - p.$2, r.$1 - p.$1) * 180.0 / math.pi;
            d %= 180.0;
            if (d < 0) d += 180.0;
            dirs.add(d);
          }
          final d02 = (_angDiff(dirs[0], a1.normalDeg) +
                  _angDiff(dirs[2], a1.normalDeg)) /
              2;
          final d13 = (_angDiff(dirs[1], a1.normalDeg) +
                  _angDiff(dirs[3], a1.normalDeg)) /
              2;
          final double sideA, sideB;
          if (d02 <= d13) {
            sideA = (sides[0] + sides[2]) / 2;
            sideB = (sides[1] + sides[3]) / 2;
          } else {
            sideA = (sides[1] + sides[3]) / 2;
            sideB = (sides[0] + sides[2]) / 2;
          }
          final cx = (pts[0].$1 + pts[1].$1 + pts[2].$1 + pts[3].$1) / 4;
          final cy = (pts[0].$2 + pts[1].$2 + pts[2].$2 + pts[3].$2) / 4;

          out.add(
            _QuadSeed(
              RectCandidate(
                cx: cx,
                cy: cy,
                sideA: sideA,
                sideB: sideB,
                angleDeg: a1.normalDeg,
                score: 0,
                edgeSupport: 0,
              ),
              ca1 + ca2 + cb1 + cb2,
            ),
          );
        }
      }
    }
  }
  final seeds = _dedupeSeeds(out);
  return [for (final s in seeds) s.rect];
}

/// 四个交点按绕中心的角度排序（保证顶点循环顺序）。
List<(double, double)> _orderQuad(List<(double, double)> pts) {
  var cx = 0.0, cy = 0.0;
  for (final p in pts) {
    cx += p.$1;
    cy += p.$2;
  }
  cx /= pts.length;
  cy /= pts.length;
  return [...pts]..sort((a, b) {
    final aa = math.atan2(a.$2 - cy, a.$1 - cx);
    final bb = math.atan2(b.$2 - cy, b.$1 - cx);
    return aa.compareTo(bb);
  });
}

/// 旧的无端点（无限直线）配对逻辑。端点缺失时作为兼容回退。
List<RectCandidate> _candidateRectsFromLines(
  List<LineSegment> lines, {
  required double angleTolDeg,
  required double minSidePx,
  required double maxSidePx,
}) {
  final out = <RectCandidate>[];
  for (var i = 0; i < lines.length; i++) {
    for (var j = i + 1; j < lines.length; j++) {
      final a1 = lines[i], a2 = lines[j];
      if (_angDiff(a1.normalDeg, a2.normalDeg) > angleTolDeg) continue;
      final sideA = (a1.rho - a2.rho).abs();
      if (sideA < minSidePx || sideA > maxSidePx) continue;

      for (var k = 0; k < lines.length; k++) {
        for (var l = k + 1; l < lines.length; l++) {
          final b1 = lines[k], b2 = lines[l];
          if (_angDiff(b1.normalDeg, b2.normalDeg) > angleTolDeg) continue;
          if ((_angDiff(b1.normalDeg, a1.normalDeg) - 90).abs() > angleTolDeg) {
            continue;
          }
          final sideB = (b1.rho - b2.rho).abs();
          if (sideB < minSidePx || sideB > maxSidePx) continue;

          final c = _intersectCenter(a1, a2, b1, b2);
          if (c == null) continue;
          out.add(
            RectCandidate(
              cx: c.$1,
              cy: c.$2,
              sideA: sideA,
              sideB: sideB,
              angleDeg: a1.normalDeg,
              score: 0,
              edgeSupport: 0,
            ),
          );
        }
      }
    }
  }
  return out;
}

bool _hasEndpoints(LineSegment l) =>
    l.ax != null && l.ay != null && l.bx != null && l.by != null;

/// 线段在 [angleDeg] 坐标系下的跨度：沿法向（n）或沿切向（t）。
(double, double) _span(
  LineSegment l,
  double angleDeg, {
  required bool alongNormal,
}) {
  final p = _project(l, angleDeg, alongNormal: alongNormal);
  final q = _project2(l, angleDeg, alongNormal: alongNormal);
  return (math.min(p, q), math.max(p, q));
}

double _project(LineSegment l, double angleDeg, {required bool alongNormal}) {
  final t = angleDeg * math.pi / 180.0;
  final x = l.ax!, y = l.ay!;
  return alongNormal
      ? x * math.cos(t) + y * math.sin(t)
      : -x * math.sin(t) + y * math.cos(t);
}

double _project2(LineSegment l, double angleDeg, {required bool alongNormal}) {
  final t = angleDeg * math.pi / 180.0;
  final x = l.bx!, y = l.by!;
  return alongNormal
      ? x * math.cos(t) + y * math.sin(t)
      : -x * math.sin(t) + y * math.cos(t);
}

double _coverage(
  double segLo,
  double segHi,
  double intervalLo,
  double intervalHi,
) {
  final len = intervalHi - intervalLo;
  if (len <= 1e-6) return 0;
  final overlap = math.min(segHi, intervalHi) - math.max(segLo, intervalLo);
  return overlap <= 0 ? 0 : overlap / len;
}

/// 候选 + 四条边的线段覆盖质量（用于区分“紧四边形”和局部/外扩框）。
class _QuadSeed {
  final RectCandidate rect;
  final double coverage;
  const _QuadSeed(this.rect, this.coverage);
}

List<_QuadSeed> _dedupeSeeds(List<_QuadSeed> seeds) {
  final kept = <_QuadSeed>[];
  for (final s in seeds) {
    final i = kept.indexWhere(
      (k) =>
          (k.rect.cx - s.rect.cx).abs() <= 2.0 &&
          (k.rect.cy - s.rect.cy).abs() <= 2.0 &&
          (k.rect.sideA - s.rect.sideA).abs() <= 2.0 &&
          (k.rect.sideB - s.rect.sideB).abs() <= 2.0 &&
          _angDiff(k.rect.angleDeg, s.rect.angleDeg) <= 2.0,
    );
    if (i < 0) {
      kept.add(s);
    } else if (s.coverage > kept[i].coverage) {
      kept[i] = s;
    }
  }
  return kept;
}

/// 去掉“由两颗棋子拼成的并集”候选。
///
/// 仅有端点跨度还不够：两颗棋子相邻时，外侧边可能在 Hough 阶段连成一条长线，
/// 于是“左上外边 + 右下外边 + 两条短边”也能围出一个合法的、端点覆盖良好的
/// 大矩形——但它跨过了两子。这里做**候选级**校验：若某个候选恰好能被两个
/// 面积更小的候选沿一条轴拼出来（同向、共享长边、短边相加、中心分居两侧），
/// 则它是并集，丢弃。文字笔画造成的小内线不会凭空生成两个可拼接的子候选，
/// 因此不会像“检查内部线”那样误杀单颗棋子。
/// 去掉“由两颗棋子拼成的并集”候选（在打分之后调用）。
///
/// 两颗棋子的子候选本身就是高置信棋子（`score` 与父框同量级）；而单颗棋子
/// 内部由文字/局部边拼出来的假子框分数明显更低。用这个差异避免把单颗棋子
/// 误判成并集。`score` 必须已由 [scoreRect] 填好。
List<RectCandidate> suppressCompositeRects(List<RectCandidate> rs) {
  final keep = List<bool>.filled(rs.length, true);
  for (var i = 0; i < rs.length; i++) {
    final r = rs[i];
    for (var a = 0; a < rs.length && keep[i]; a++) {
      if (a == i || !keep[a]) continue;
      final ca = rs[a];
      // 真并集：每个子框面积都接近父框的一半（父/子 ≥1.85）。
      if (ca.area * 1.85 > r.area) continue;
      if (ca.score < r.score * 0.88) continue;
      for (var b = a + 1; b < rs.length; b++) {
        if (b == i || !keep[b]) continue;
        final cb = rs[b];
        if (cb.area * 1.85 > r.area) continue;
        if (cb.score < r.score * 0.88) continue;
        if (_isComposite(r, ca, cb)) {
          keep[i] = false;
          break;
        }
      }
    }
  }
  return [
    for (var i = 0; i < rs.length; i++)
      if (keep[i]) rs[i],
  ];
}

/// 两个子候选是否像“两颗同类棋子”（尺寸相近）。
///
/// 棋子面里也可能出现两个小内框恰好拼成一个“父框”，若不加尺寸相似约束，
/// 会把单颗棋子误判成并集。相邻两子虽然大小可有差异，但长/短边都在
/// 同一量级（实测两子长边比 ≤1.1、短边比 ≤1.2）。
bool _similarPieceSize(RectCandidate a, RectCandidate b) {
  final as = a.sideA < a.sideB ? (a.sideA, a.sideB) : (a.sideB, a.sideA);
  final bs = b.sideA < b.sideB ? (b.sideA, b.sideB) : (b.sideB, b.sideA);
  final longRatio = math.max(as.$2, bs.$2) / math.min(as.$2, bs.$2);
  final shortRatio = math.max(as.$1, bs.$1) / math.min(as.$1, bs.$1);
  return longRatio <= 1.25 && shortRatio <= 1.30;
}

bool _isComposite(RectCandidate parent, RectCandidate a, RectCandidate b) {
  if ((a.area + b.area - parent.area).abs() > parent.area * 0.20) return false;
  if (!_similarPieceSize(a, b)) return false;
  final ea = _localExtent(parent, a);
  final eb = _localExtent(parent, b);
  final u = parent.sideA, v = parent.sideB;

  bool nearlyFull(double len, double target) =>
      len >= target * 0.72 && len <= target * 1.28;

  // 沿 v 轴拼接：两子都横跨整个 u，v 方向长度相加。
  final splitV =
      nearlyFull(ea.uLen, u) &&
      nearlyFull(eb.uLen, u) &&
      ea.vLen > v * 0.15 &&
      eb.vLen > v * 0.15 &&
      ea.vLen < v * 0.85 &&
      eb.vLen < v * 0.85 &&
      (ea.vLen + eb.vLen - v).abs() <= v * 0.15 &&
      ea.cu.abs() <= u * 0.20 &&
      eb.cu.abs() <= u * 0.20 &&
      ea.cv * eb.cv < 0 &&
      ((ea.cv - eb.cv).abs() - (ea.vLen + eb.vLen) / 2).abs() <= v * 0.20;

  // 沿 u 轴拼接：两子都纵跨整个 v，u 方向长度相加。
  final splitU =
      nearlyFull(ea.vLen, v) &&
      nearlyFull(eb.vLen, v) &&
      ea.uLen > u * 0.15 &&
      eb.uLen > u * 0.15 &&
      ea.uLen < u * 0.85 &&
      eb.uLen < u * 0.85 &&
      (ea.uLen + eb.uLen - u).abs() <= u * 0.15 &&
      ea.cv.abs() <= v * 0.20 &&
      eb.cv.abs() <= v * 0.20 &&
      ea.cu * eb.cu < 0 &&
      ((ea.cu - eb.cu).abs() - (ea.uLen + eb.uLen) / 2).abs() <= u * 0.20;

  return splitV || splitU;
}

class _LocalExtent {
  final double uMin, uMax, vMin, vMax;
  const _LocalExtent(this.uMin, this.uMax, this.vMin, this.vMax);
  double get uLen => uMax - uMin;
  double get vLen => vMax - vMin;
  double get cu => (uMin + uMax) / 2;
  double get cv => (vMin + vMax) / 2;
}

/// 子候选在父候选局部坐标系（u 沿父 sideA，v 沿父 sideB）中的范围。
_LocalExtent _localExtent(RectCandidate parent, RectCandidate child) {
  final t = parent.angleDeg * math.pi / 180.0;
  final c = math.cos(t), s = math.sin(t);
  final pu = parent.cx * c + parent.cy * s;
  final pv = -parent.cx * s + parent.cy * c;
  var uMin = double.infinity, uMax = -double.infinity;
  var vMin = double.infinity, vMax = -double.infinity;
  for (final p in child.corners()) {
    final u = p.$1 * c + p.$2 * s - pu;
    final v = -p.$1 * s + p.$2 * c - pv;
    if (u < uMin) uMin = u;
    if (u > uMax) uMax = u;
    if (v < vMin) vMin = v;
    if (v > vMax) vMax = v;
  }
  return _LocalExtent(uMin, uMax, vMin, vMax);
}

double _angDiff(double a, double b) {
  var d = (a - b).abs() % 180.0;
  if (d > 90) d = 180 - d;
  return d;
}

/// 限制参与组矩形的线数，控制 [candidateRects] 的 O(n⁴) 代价。
///
/// 做法：先按 support（落在该线上的梯度像素数）取前 [maxLines] 条。
/// 这**不是**"排除法"——它不按任何类别筛掉东西，只是限制计算量；
/// support 低本就是弱边（不构成"强边界"，与用户判据一致）。
List<LineSegment> selectLinesForRects(
  List<LineSegment> lines, {
  int maxLines = 40,
}) {
  if (lines.length <= maxLines) return lines;
  final sorted = [...lines]..sort((a, b) => b.support.compareTo(a.support));
  return sorted.take(maxLines).toList();
}

/// 四条线围成的矩形中心：两组的交点取平均。
(double, double)? _intersectCenter(
  LineSegment a1,
  LineSegment a2,
  LineSegment b1,
  LineSegment b2,
) {
  double sx = 0, sy = 0;
  var n = 0;
  for (final a in [a1, a2]) {
    for (final b in [b1, b2]) {
      final p = _intersect(a, b);
      if (p == null) continue;
      sx += p.$1;
      sy += p.$2;
      n++;
    }
  }
  if (n == 0) return null;
  return (sx / n, sy / n);
}

/// 两条法式直线的交点：`x·cos(normalDeg) + y·sin(normalDeg) = rho`。
(double, double)? _intersect(LineSegment l1, LineSegment l2) {
  final t1 = l1.normalDeg * math.pi / 180.0;
  final t2 = l2.normalDeg * math.pi / 180.0;
  final det = math.cos(t1) * math.sin(t2) - math.sin(t1) * math.cos(t2);
  if (det.abs() < 1e-6) return null; // 平行
  final x = (l1.rho * math.sin(t2) - l2.rho * math.sin(t1)) / det;
  final y = (l2.rho * math.cos(t1) - l1.rho * math.cos(t2)) / det;
  return (x, y);
}

/// 四条边落在**强边缘且方向一致**的采样比例 —— 即用户说的"强边界"。
///
/// 沿每条边等距采样；在每个采样点的 **±[searchRadius] 邻域**内取最强梯度像素，
/// 若其 `mag >= magThreshold` 且线段方向与这条边的方向差在 [angleTolDeg] 内，记为命中。
/// 返回四边命中的总比例。
///
/// **为什么必须做邻域搜索（不是可选优化）**：
/// 上游直线检测有量化误差——法线角桶宽 5°（±2.5°）、rho 桶 3px。
/// 对一条长 L 的边，法线角误差会让检出的线相对真实边缘偏移最多
/// `L·sin(2.5°) ≈ L/23`（L=60 时约 2.6px）。若采样点只按 `round()` 取单像素，
/// 大量采样点会落进棋子**面内**（此处无梯度）而不是落在 1~3px 宽的真实边缘上，
/// 导致真方块的支持率被严重低估（实测仅 0.275）。
/// 邻域搜索正是"这条边附近有没有强边缘"的忠实实现。
double edgeSupport(
  RectCandidate r,
  Gradients g,
  int w,
  int h, {
  // 虽已切到颜色梯度，但此阈值在 d98c1d8 上调为 120 后 A/B 净回归
  // （PASS 21→20、仅颜色错 22→24，仅少子 1→0），按评审判据**保持 48** 原值；
  // 颜色 mag 大只会让本就不受限的命中更稳，阈值 48 已被 0.35 分数门约束。
  double magThreshold = 48,
  double angleTolDeg = 20,
  int searchRadius = 3,
}) {
  final cs = r.corners();
  var hit = 0, total = 0;
  for (var e = 0; e < 4; e++) {
    final p0 = cs[e];
    final p1 = cs[(e + 1) % 4];
    final dx = p1.$1 - p0.$1;
    final dy = p1.$2 - p0.$2;
    final len = math.sqrt(dx * dx + dy * dy);
    final steps = math.max(8, len ~/ 3);
    // 该边方向（模 180）
    var edgeAng = math.atan2(dy, dx) * 180.0 / math.pi % 180.0;
    if (edgeAng < 0) edgeAng += 180.0;
    for (var s = 0; s < steps; s++) {
      final t = s / (steps - 1);
      final x0 = (p0.$1 + dx * t).round();
      final y0 = (p0.$2 + dy * t).round();
      total++;
      // 在 ±searchRadius 邻域内找最强且方向一致者
      var ok = false;
      for (var oy = -searchRadius; oy <= searchRadius && !ok; oy++) {
        for (var ox = -searchRadius; ox <= searchRadius; ox++) {
          final x = x0 + ox, y = y0 + oy;
          if (x < 0 || y < 0 || x >= w || y >= h) continue;
          final i = y * w + x;
          if (g.mag[i] < magThreshold) continue;
          if (_angDiff(g.lineAngleDeg[i], edgeAng) <= angleTolDeg) {
            ok = true;
            break;
          }
        }
      }
      if (ok) hit++;
    }
  }
  return total == 0 ? 0 : hit / total;
}

/// 给候选打分（当前 `score = edgeSupport`）。
RectCandidate scoreRect(RectCandidate r, Gradients g, int w, int h) {
  final s = edgeSupport(r, g, w, h);
  return r.copyWith(edgeSupport: s, score: s);
}

double _rectIou(RectCandidate a, RectCandidate b) {
  // 用轴对齐包围盒近似（候选可旋转，但 IoU 只用于去重，近似足够）
  List<double> bbox(RectCandidate r) {
    final cs = r.corners();
    var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
    for (final c in cs) {
      if (c.$1 < x0) x0 = c.$1;
      if (c.$1 > x1) x1 = c.$1;
      if (c.$2 < y0) y0 = c.$2;
      if (c.$2 > y1) y1 = c.$2;
    }
    return [x0, y0, x1, y1];
  }

  final A = bbox(a), B = bbox(b);
  final l = math.max(A[0], B[0]);
  final t = math.max(A[1], B[1]);
  final r = math.min(A[2], B[2]);
  final bo = math.min(A[3], B[3]);
  if (r <= l || bo <= t) return 0;
  final inter = (r - l) * (bo - t);
  final ua = (A[2] - A[0]) * (A[3] - A[1]);
  final ub = (B[2] - B[0]) * (B[3] - B[1]);
  return inter / (ua + ub - inter);
}

/// 两个四边形（凸、顶点有序）的真实交并比（Sutherland–Hodgman 裁剪）。
///
/// `_rectIou` 用轴对齐包围盒近似；旋转棋子相邻时 AABB 会重叠过多，可能把
/// 两颗不同的棋子误判为重叠。紧四边形选择与最终两颗互斥检查用本函数。
double _quadIou(RectCandidate a, RectCandidate b) =>
    _quadIouPts(a.corners(), b.corners());

double _quadIouPts(
  List<(double, double)> a,
  List<(double, double)> b,
) {
  final areaA = _polyArea(a).abs();
  final areaB = _polyArea(b).abs();
  if (areaA < 1e-9 || areaB < 1e-9) return 0;
  final inter = _polyIntersectArea(a, b);
  return inter / math.max(1e-9, areaA + areaB - inter);
}

double _polyArea(List<(double, double)> p) {
  var s = 0.0;
  for (var i = 0; i < p.length; i++) {
    final q = p[(i + 1) % p.length];
    s += p[i].$1 * q.$2 - q.$1 * p[i].$2;
  }
  return s / 2;
}

double _polyIntersectArea(
  List<(double, double)> a,
  List<(double, double)> b,
) {
  var clip = _ccw(a);
  final subject = _ccw(b);
  for (var i = 0; i < subject.length && clip.isNotEmpty; i++) {
    final p1 = subject[i], p2 = subject[(i + 1) % subject.length];
    final input = clip;
    clip = <(double, double)>[];
    double cross((double, double) p) =>
        (p2.$1 - p1.$1) * (p.$2 - p1.$2) -
        (p2.$2 - p1.$2) * (p.$1 - p1.$1);
    for (var j = 0; j < input.length; j++) {
      final cur = input[j], prev = input[(j + input.length - 1) % input.length];
      final curIn = cross(cur) >= -1e-9;
      final prevIn = cross(prev) >= -1e-9;
      if (curIn) {
        if (!prevIn) clip.add(_lineIntersect(prev, cur, p1, p2));
        clip.add(cur);
      } else if (prevIn) {
        clip.add(_lineIntersect(prev, cur, p1, p2));
      }
    }
  }
  return clip.isEmpty ? 0.0 : _polyArea(clip).abs();
}

List<(double, double)> _ccw(List<(double, double)> p) =>
    _polyArea(p) < 0 ? p.reversed.toList() : p;

(double, double) _lineIntersect(
  (double, double) a,
  (double, double) b,
  (double, double) c,
  (double, double) d,
) {
  final rX = b.$1 - a.$1, rY = b.$2 - a.$2;
  final sX = d.$1 - c.$1, sY = d.$2 - c.$2;
  final den = rX * sY - rY * sX;
  if (den.abs() < 1e-9) return b;
  final t = ((c.$1 - a.$1) * sY - (c.$2 - a.$2) * sX) / den;
  return (a.$1 + t * rX, a.$2 + t * rY);
}

/// 重叠候选去重：IoU 超阈者只留分高者（打分相同则留先出现的）。
List<RectCandidate> suppressOverlaps(
  List<RectCandidate> rs, {
  double iouThreshold = 0.5,
}) {
  final sorted = [...rs]..sort((a, b) => b.score.compareTo(a.score));
  final kept = <RectCandidate>[];
  for (final r in sorted) {
    if (kept.any((k) => _rectIou(k, r) > iouThreshold)) continue;
    kept.add(r);
  }
  return kept;
}

class _TightPick {
  final RectCandidate rect;
  final PieceColor color;
  final double purity;
  final double quality;
  const _TightPick(this.rect, this.color, this.purity, this.quality);
}

/// Classify a pixel into one of the four piece-background colours.
/// Text/glare/table pixels return null.
PieceColor? _pieceBgColorOf(HSVColor c) {
  if (c.v > 0.70 && c.s < 0.25) return PieceColor.white;
  if (c.h >= 190 && c.h < 270 && c.b > c.g * 1.1) return PieceColor.blue;
  if (c.h >= 80 && c.h < 190) return PieceColor.green;
  if (c.h < 80 && c.r > c.g * 1.02) return PieceColor.yellow;
  return null;
}

/// Dominant piece-background colour inside [r] and its share of all sampled
/// quad pixels. A tight per-piece quad is dominated by one colour; a union of
/// two pieces (or a box that includes the table) is mixed and scores low.
///
/// When the whole-quad fill is low (edge/occluded piece), the 4–14px-equivalent
/// inner ring is also measured: a single piece is still one clean face there,
/// while a union splits the ring between both pieces.
({PieceColor color, double purity, double bandPurity})? tightQuadFill(
  RectCandidate r,
  Uint8List rgba,
  int w,
  int h,
) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final p in cs) {
    if (p.$1 < x0) x0 = p.$1;
    if (p.$1 > x1) x1 = p.$1;
    if (p.$2 < y0) y0 = p.$2;
    if (p.$2 > y1) y1 = p.$2;
  }
  final counts = <PieceColor, int>{};
  var total = 0;
  for (var y = y0.round(); y <= y1.round(); y += 2) {
    for (var x = x0.round(); x <= x1.round(); x += 2) {
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      if (!_pointInQuadPts(x.toDouble(), y.toDouble(), cs)) continue;
      total++;
      final i = (y * w + x) * 4;
      final c = _pieceBgColorOf(
          HSVColor.fromRgb(rgba[i], rgba[i + 1], rgba[i + 2]));
      if (c != null) counts[c] = (counts[c] ?? 0) + 1;
    }
  }
  if (total < 80) return null;
  var best = PieceColor.unknown;
  var bestN = 0;
  for (final e in counts.entries) {
    if (e.value > bestN) {
      best = e.key;
      bestN = e.value;
    }
  }
  if (best == PieceColor.unknown) return null;
  // 纯度只在**被归为棋子底色的像素**里算（与主机原型 fmax/(fmax+other) 同口径）。
  // 若分母用四边形内全部像素，文字/眩光/桌面等 null 像素会把一颗正常棋子
  // 的纯度压到 0.3–0.5（CAP1471 蓝子），可信门就会误杀真紧四边形。
  final classified = counts.values.fold<int>(0, (a, b) => a + b);
  final purity = classified == 0 ? 0.0 : bestN / classified;

  var bandPurity = 1.0;
  var bandColor = best;
  if (purity < 0.55) {
    // Match the colour detector's 4–14px original-resolution inner ring
    // (working resolution is ~1/3.5 of the original here).
    final shortSide = math.min(r.sideA, r.sideB);
    final lo = shortSide * 0.015;
    final hi = shortSide * 0.05;
    final bandCounts = <PieceColor, int>{};
    var bandTotal = 0;
    for (var y = y0.round(); y <= y1.round(); y += 2) {
      for (var x = x0.round(); x <= x1.round(); x += 2) {
        if (x < 0 || y < 0 || x >= w || y >= h) continue;
        final d = _distToQuadPts(x.toDouble(), y.toDouble(), cs);
        if (d < lo || d > hi) continue;
        bandTotal++;
        final i = (y * w + x) * 4;
        final c = _pieceBgColorOf(
            HSVColor.fromRgb(rgba[i], rgba[i + 1], rgba[i + 2]));
        if (c != null) bandCounts[c] = (bandCounts[c] ?? 0) + 1;
      }
    }
    if (bandTotal >= 8) {
      var bandBest = 0;
      for (final e in bandCounts.entries) {
        if (e.value > bandBest) {
          bandBest = e.value;
          bandColor = e.key;
        }
      }
      bandPurity = bandBest / bandTotal;
    }
  }
  return (
    color: bandPurity > purity ? bandColor : best,
    purity: purity,
    bandPurity: bandPurity,
  );
}

double _distToQuadPts(double x, double y, List<(double, double)> cs) {
  var best = double.infinity;
  for (var i = 0; i < cs.length; i++) {
    final a = cs[i];
    final b = cs[(i + 1) % cs.length];
    final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
    final l2 = dx * dx + dy * dy;
    var t = l2 < 1e-9 ? 0.0 : ((x - a.$1) * dx + (y - a.$2) * dy) / l2;
    t = t.clamp(0.0, 1.0);
    final qx = a.$1 + t * dx, qy = a.$2 + t * dy;
    final d = math.sqrt((x - qx) * (x - qx) + (y - qy) * (y - qy));
    if (d < best) best = d;
  }
  return best;
}

/// Purity/shape gate for the "trusted tight quad".
///
/// Only a quad that is a single, well-filled piece may be used for the direct
/// colour read and the direct OCR crop. A legacy fallback box, a union of two
/// pieces, a text-local crop or a mixed box fails here and uses the previous
/// path instead.
bool isTrustedTightQuad(
  RectCandidate r,
  Uint8List rgba,
  int w,
  int h, {
  double minPurity = 0.55,
  double minBandPurity = 0.60,
  double minScore = 0.55,
  double maxAspect = 3.2,
  double minAreaRatio = 0.45,
  double maxAreaRatio = 2.5,
  double? pairMaxArea,
}) {
  if (r.score < minScore) return false;
  final longSide = math.max(r.sideA, r.sideB);
  final shortSide = math.min(r.sideA, r.sideB);
  if (shortSide < 1 || longSide / shortSide > maxAspect) return false;
  if (pairMaxArea != null) {
    // [pairMaxArea] is the median selected-piece area (see locate): reject a
    // text-local crop (too small) and a two-piece union (too large).
    if (r.area < pairMaxArea * minAreaRatio ||
        r.area > pairMaxArea * maxAreaRatio) {
      return false;
    }
  }
  final fill = tightQuadFill(r, rgba, w, h);
  if (fill == null) return false;
  // A high whole-quad fill is enough; a low fill (occluded/edge piece) is
  // still trusted when its inner ring is a single piece face.
  if (fill.purity < minPurity && fill.bandPurity < minBandPurity) {
    return false;
  }
  return true;
}

/// Split a wide union quad (two pieces short-edge stacked) into two per-piece
/// quads along the seam perpendicular to its long axis.
///
/// The seam is found from the colour transition inside the union: thin strips
/// perpendicular to the long axis vote for the dominant piece-face colour, and
/// the boundary between two different dominant colours is the split. This
/// handles unequal piece sizes (the split is not assumed at the midpoint).
///
/// Fallbacks when both sides share the same colour:
/// 1. strongest internal colour edge parallel to the short sides;
/// 2. the midpoint.
///
/// Returns `[r]` unchanged when the aspect is not that of a two-piece union,
/// otherwise exactly two sub-quads.
List<RectCandidate> splitUnionQuadBySeam(
  RectCandidate r,
  Uint8List rgba,
  int w,
  int h, {
  double minAspect = 2.0,
}) {
  final longSide = math.max(r.sideA, r.sideB);
  final shortSide = math.min(r.sideA, r.sideB);
  if (shortSide < 1 || longSide / shortSide <= minAspect) return [r];

  final t = r.angleDeg * math.pi / 180.0;
  final ux = math.cos(t), uy = math.sin(t); // sideA direction
  final vx = -uy, vy = ux; // sideB direction
  final longIsA = r.sideA >= r.sideB;
  final lx = longIsA ? ux : vx;
  final ly = longIsA ? uy : vy;
  final sx = longIsA ? vx : ux;
  final sy = longIsA ? vy : uy;
  final int lenL = longSide.round();

  final n = math.max(12, math.min(48, lenL ~/ 3));
  final colors = List<PieceColor?>.filled(n, null);
  final frac = List<double>.filled(n, 0.0);
  final meanR = List<double>.filled(n, 0.0);
  final meanG = List<double>.filled(n, 0.0);
  final meanB = List<double>.filled(n, 0.0);
  final pos = List<double>.filled(n, 0.0);
  final stripHalfLen = math.max(1.0, longSide / n * 0.20);

  for (var i = 0; i < n; i++) {
    final f = n == 1 ? 0.5 : i / (n - 1);
    final d = (f - 0.5) * 0.84 * longSide;
    pos[i] = d;
    final counts = <PieceColor, int>{};
    var sr = 0.0, sg = 0.0, sb = 0.0, np = 0;
    final across = math.max(3, (shortSide * 0.30).round());
    for (var a = -across; a <= across; a++) {
      final offS = a / across * (shortSide * 0.40);
      for (var e = -1; e <= 1; e++) {
        final offL = d + e * stripHalfLen;
        final x = (r.cx + lx * offL + sx * offS).round();
        final y = (r.cy + ly * offL + sy * offS).round();
        if (x < 0 || y < 0 || x >= w || y >= h) continue;
        final o = (y * w + x) * 4;
        final rr = rgba[o], gg = rgba[o + 1], bb = rgba[o + 2];
        sr += rr;
        sg += gg;
        sb += bb;
        np++;
        final c = _pieceBgColorOf(HSVColor.fromRgb(rr, gg, bb));
        if (c != null) counts[c] = (counts[c] ?? 0) + 1;
      }
    }
    if (np > 0) {
      meanR[i] = sr / np;
      meanG[i] = sg / np;
      meanB[i] = sb / np;
    }
    if (counts.isEmpty) continue;
    var best = PieceColor.unknown;
    var bestN = 0;
    var classified = 0;
    for (final e in counts.entries) {
      classified += e.value;
      if (e.value > bestN) {
        bestN = e.value;
        best = e.key;
      }
    }
    if (classified > 0 && best != PieceColor.unknown) {
      colors[i] = best;
      frac[i] = bestN / classified;
    }
  }

  double? splitT;
  // Colour transition: score each internal boundary by the purity of the two
  // sides, requiring both sides to be single-coloured and different.
  var bestScore = 0.0;
  for (var k = 2; k < n - 1; k++) {
    final leftCounts = <PieceColor, int>{};
    var leftTotal = 0;
    var leftClassified = 0;
    for (var i = 0; i < k; i++) {
      leftTotal++;
      final c = colors[i];
      if (c == null) continue;
      leftClassified++;
      leftCounts[c] = (leftCounts[c] ?? 0) + 1;
    }
    final rightCounts = <PieceColor, int>{};
    var rightTotal = 0;
    var rightClassified = 0;
    for (var i = k; i < n; i++) {
      rightTotal++;
      final c = colors[i];
      if (c == null) continue;
      rightClassified++;
      rightCounts[c] = (rightCounts[c] ?? 0) + 1;
    }
    if (leftTotal < 2 || rightTotal < 2) continue;
    var leftN = 0, rightN = 0;
    var leftDom = PieceColor.unknown, rightDom = PieceColor.unknown;
    for (final e in leftCounts.entries) {
      if (e.value > leftN) {
        leftN = e.value;
        leftDom = e.key;
      }
    }
    for (final e in rightCounts.entries) {
      if (e.value > rightN) {
        rightN = e.value;
        rightDom = e.key;
      }
    }
    if (leftDom == PieceColor.unknown ||
        rightDom == PieceColor.unknown ||
        leftDom == rightDom) {
      continue;
    }
    if (leftClassified * 2 < leftTotal ||
        rightClassified * 2 < rightTotal) {
      continue;
    }
    final lf = leftN / leftTotal, rf = rightN / rightTotal;
    final spanL = pos[k - 1] - pos[0];
    final spanR = pos[n - 1] - pos[k];
    if (spanL < longSide * 0.12 || spanR < longSide * 0.12) continue;
    final score = lf * rf;
    if (score > bestScore) {
      bestScore = score;
      splitT = (pos[k - 1] + pos[k]) / 2;
    }
  }

  // Fallback: strongest internal colour edge (same-bg pieces).
  if (splitT == null) {
    var bestDiff = 0.0;
    var bestI = -1;
    for (var i = 1; i < n - 1; i++) {
      final d = ((meanR[i] - meanR[i - 1]).abs() +
              (meanG[i] - meanG[i - 1]).abs() +
              (meanB[i] - meanB[i - 1]).abs()) /
          3.0;
      final at = (pos[i - 1] + pos[i]) / 2;
      if (at.abs() > longSide * 0.40) continue;
      if (d > bestDiff) {
        bestDiff = d;
        bestI = i;
      }
    }
    if (bestI >= 0 && bestDiff >= 10.0) {
      splitT = (pos[bestI - 1] + pos[bestI]) / 2;
    }
  }

  // Final fallback: the midpoint.
  final margin = longSide * 0.12;
  final split = (splitT ?? 0.0)
      .clamp(-(longSide / 2 - margin), longSide / 2 - margin)
      .toDouble();

  final len1 = longSide / 2 + split;
  final len2 = longSide / 2 - split;
  if (len1 < 8 || len2 < 8) return [r];

  RectCandidate part(double len, double off) => RectCandidate(
    cx: r.cx + lx * off,
    cy: r.cy + ly * off,
    sideA: longIsA ? len : r.sideA,
    sideB: longIsA ? r.sideB : len,
    angleDeg: r.angleDeg,
    score: r.score,
    edgeSupport: r.edgeSupport,
    minX: r.minX,
    minY: r.minY,
    maxX: r.maxX,
    maxY: r.maxY,
  );

  return [
    part(len1, (split - longSide / 2) / 2),
    part(len2, (split + longSide / 2) / 2),
  ];
}

bool _pointInQuadPts(double x, double y, List<(double, double)> cs) {
  var inside = false;
  for (var i = 0, j = cs.length - 1; i < cs.length; j = i++) {
    final xi = cs[i].$1, yi = cs[i].$2;
    final xj = cs[j].$1, yj = cs[j].$2;
    if ((yi > y) != (yj > y) &&
        x < (xj - xi) * (y - yi) / (yj - yi) + xi) {
      inside = !inside;
    }
  }
  return inside;
}

bool _pointInOffsetQuad(Offset p, List<Offset> cs) {
  var inside = false;
  for (var i = 0, j = cs.length - 1; i < cs.length; j = i++) {
    final xi = cs[i].dx, yi = cs[i].dy;
    final xj = cs[j].dx, yj = cs[j].dy;
    if ((yi > p.dy) != (yj > p.dy) &&
        p.dx < (xj - xi) * (p.dy - yi) / (yj - yi) + xi) {
      inside = !inside;
    }
  }
  return inside;
}

/// 棋子底色分类（0=非底色, 1=blue, 2=green, 3=yellow, 4=white）。
class _ColorBodies {
  final Uint8List labels;

  /// 每个像素所属连通域 id（0=不在任何连通域）；id 从 1 开始，全局唯一。
  final Int32List compId;
  final List<int> compLabel = <int>[0];
  final List<int> compSize = <int>[0];
  final List<int> compEvenSize = <int>[0];

  _ColorBodies(this.labels, int n) : compId = Int32List(n);
}

PieceColor _colorOfLabel(int l) {
  switch (l) {
    case 1:
      return PieceColor.blue;
    case 2:
      return PieceColor.green;
    case 3:
      return PieceColor.yellow;
    default:
      return PieceColor.white;
  }
}

/// 紧四边形选择专用的底色掩码（对齐主机原型的 cv2 HSV 范围）。
///
/// 不能用 [_pieceBgColorOf] 的全量分类：它把暖色木桌/背景也算成 yellow
/// （h<80 且 r>g），导致背景连通域巨大，棋子的 recall 被压到 0.05。
/// 这里的范围更严（黄 36–80°、S≥0.39、V≥0.35；绿 70–170°；蓝 170–230°；
/// 白 = 低饱和高亮），只用于"哪块区域是棋子实体"的参照，不参与最终取色。
int _maskLabel(HSVColor c) {
  if (c.s <= 0.20 && c.v >= 0.75) return 4; // white
  if (c.h >= 170 && c.h < 230 && c.s >= 0.31 && c.v >= 0.27) return 1;
  if (c.h >= 70 && c.h < 170 && c.s >= 0.31 && c.v >= 0.16 && c.v <= 0.92) {
    return 2;
  }
  if (c.h >= 36 && c.h < 80 && c.s >= 0.39 && c.v >= 0.35) return 3;
  return 0;
}

/// 全图底色分类 + 每种底色的**所有**连通域（对应主机原型的 color component）。
///
/// 用连通域而不是"每种底色只留最大域"：同一张照片里可能有两颗同色棋子
/// （例如两个白子），只留最大域会让第二颗的 recall 恒为 0。
/// recall 取"与该四边形重叠最多的同色连通域"的覆盖率。
_ColorBodies _buildColorBodies(Uint8List rgba, int w, int h) {
  final n = w * h;
  final labels = Uint8List(n);
  for (var i = 0; i < n; i++) {
    final o = i * 4;
    labels[i] = _maskLabel(
      HSVColor.fromRgb(rgba[o], rgba[o + 1], rgba[o + 2]),
    );
  }
  final bodies = _ColorBodies(labels, n);
  final queue = Int32List(n);
  var nextId = 1;
  for (var start = 0; start < n; start++) {
    final label = labels[start];
    if (label == 0 || bodies.compId[start] != 0) continue;
    final id = nextId++;
    bodies.compId[start] = id;
    var qh = 0, qt = 0;
    queue[qt++] = start;
    var compSize = 0, compEven = 0;
    while (qh < qt) {
      final idx = queue[qh++];
      compSize++;
      final x = idx % w, y = idx ~/ w;
      if ((x & 1) == 0 && (y & 1) == 0) compEven++;
      for (var dy = -1; dy <= 1; dy++) {
        final yy = y + dy;
        if (yy < 0 || yy >= h) continue;
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final xx = x + dx;
          if (xx < 0 || xx >= w) continue;
          final ni = yy * w + xx;
          if (labels[ni] != label || bodies.compId[ni] != 0) continue;
          bodies.compId[ni] = id;
          queue[qt++] = ni;
        }
      }
    }
    bodies.compLabel.add(label);
    bodies.compSize.add(compSize);
    bodies.compEvenSize.add(compEven);
  }
  return bodies;
}

class _TightMetrics {
  final PieceColor color;
  final double fmax, recall, purity, score;
  const _TightMetrics(this.color, this.fmax, this.recall, this.purity, this.score);
}

/// 主机原型同口径的紧四边形打分：填充分数 + 颜色实体 recall + 边支持 +
/// 形状/尺寸先验。recall 是关键项：它让"覆盖整颗棋子实体"的框胜过
///  inscribed（只盖住一部分）或 loose（盖到邻子/桌面）的框。
_TightMetrics? _tightQuadMetrics(
  RectCandidate r,
  _ColorBodies bodies,
  int w,
  int h,
) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final p in cs) {
    if (p.$1 < x0) x0 = p.$1;
    if (p.$1 > x1) x1 = p.$1;
    if (p.$2 < y0) y0 = p.$2;
    if (p.$2 > y1) y1 = p.$2;
  }
  final counts = List<int>.filled(5, 0);
  final compHits = <int, int>{};
  var total = 0;
  // 采样网格与 _buildColorBodies 的 evenSize 同奇偶（x/y 均为偶数），
  // 否则 recall 的分母（偶数网格像素）与分子（偏移 1px 的网格）不一致，
  // 会出现 recall>1 的假高分。
  final yStart = (y0.round() + 1) ~/ 2 * 2;
  final xStart = (x0.round() + 1) ~/ 2 * 2;
  for (var y = yStart; y <= y1.round(); y += 2) {
    for (var x = xStart; x <= x1.round(); x += 2) {
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      if (!_pointInQuadPts(x.toDouble(), y.toDouble(), cs)) continue;
      total++;
      final i = y * w + x;
      final label = bodies.labels[i];
      if (label == 0) continue;
      counts[label]++;
      final id = bodies.compId[i];
      if (id != 0) compHits[id] = (compHits[id] ?? 0) + 1;
    }
  }
  if (total < 80) return null;
  var dom = 0, domN = 0;
  for (var l = 1; l <= 4; l++) {
    if (counts[l] > domN) {
      dom = l;
      domN = counts[l];
    }
  }
  if (dom == 0) return null;
  var secondN = 0;
  for (var l = 1; l <= 4; l++) {
    if (l != dom && counts[l] > secondN) secondN = counts[l];
  }
  final fmax = domN / total;
  final second = secondN / total;
  // 与该四边形重叠最多的同底色连通域（按绝对命中数选，避免小而噪的
  // 连通域用极小分母刷出 recall>1）。同色双子各自成域，不能只取最大域。
  var recall = 0.0;
  var bestHits = 0, bestEven = 0;
  for (final e in compHits.entries) {
    final id = e.key;
    if (bodies.compLabel[id] != dom) continue;
    if (e.value > bestHits) {
      bestHits = e.value;
      bestEven = bodies.compEvenSize[id];
    }
  }
  if (bestEven > 0) recall = bestHits / bestEven;
  recall = recall.clamp(0.0, 1.0);
  final purity = second <= 0 ? 1.0 : fmax / (fmax + second);

  final longSide = math.max(r.sideA, r.sideB);
  final shortSide = math.min(r.sideA, r.sideB);
  final scale = math.max(w, h) / 480.0;
  var sizeScore = 1.0;
  if (shortSide < 55 * scale) {
    sizeScore *= math.max(0, (shortSide - 45 * scale) / (10 * scale));
  }
  if (longSide > 130 * scale) {
    sizeScore *= math.max(0, 1 - (longSide - 130 * scale) / (45 * scale));
  }
  final aspect = longSide / math.max(1e-6, shortSide);
  final aspectScore = math.max(0, 1 - (aspect - 1) / 0.95);
  final score = 0.20 * math.min(fmax / 0.65, 1.0) +
      0.28 * math.min(recall / 0.95, 1.0) +
      0.22 * r.edgeSupport +
      0.10 * 1.0 + // 候选已通过 70°–110° 角检查
      0.06 * aspectScore +
      0.06 * sizeScore +
      0.08 * purity;
  return _TightMetrics(_colorOfLabel(dom), fmax, recall, purity, score);
}

/// 选紧 per-piece 四边形（主机原型同口径）。
///
/// 不再按 `edgeScore * purity² * area` 排（那会偏向"大而纯"的桌面/并集框），
/// 而是按"覆盖颜色实体 recall + 填充 fmax + 边支持 + 尺寸/形状"打分；
/// 过滤 `fmax < 0.25 || recall < 0.55`，再按颜色做 IoU 去重（同一物理棋子只留
/// 分数最高的一个）。返回的 `RectCandidate.score` 是综合分，供下游可信门使用。
List<RectCandidate> selectTightPieceCandidates(
  List<RectCandidate> rs,
  Uint8List rgba,
  int w,
  int h, {
  double minPurity = 0.55,
  double minBandPurity = 0.50,
  int maxPerColor = 3,
  int maxTotal = 12,
}) {
  if (rs.isEmpty) return const [];
  final bodies = _buildColorBodies(rgba, w, h);
  final picks = <_TightPick>[];
  for (final r in rs) {
    if (r.edgeSupport < 0.35) continue;
    final m = _tightQuadMetrics(r, bodies, w, h);
    if (m == null) continue;
    if (m.fmax < 0.25 || m.recall < 0.55) continue;
    picks.add(_TightPick(
      r.copyWith(score: m.score),
      m.color,
      m.purity,
      m.score,
    ));
  }
  if (picks.isEmpty) return const [];
  picks.sort((a, b) => b.quality.compareTo(a.quality));

  final uniq = <_TightPick>[];
  for (final p in picks) {
    final dup = uniq.any(
      (u) => u.color == p.color && _quadIou(u.rect, p.rect) > 0.55,
    );
    if (!dup) uniq.add(p);
    if (uniq.length >= maxTotal) break;
  }
  if (uniq.isEmpty) return const [];
  if (uniq.length == 1) return [uniq.single.rect];

  // 选"一对"：不重叠、中心距与尺寸可比（同色双子也可配对）。
  // 返回两颗而不是全部候选，避免下游对同一颗棋子的局部框重复 OCR。
  final long = math.max(w, h).toDouble();
  final minDist = 0.07 * long, maxDist = 0.55 * long;
  _TightPick? bestA, bestB;
  var bestScore = double.negativeInfinity;
  for (var i = 0; i < uniq.length; i++) {
    for (var j = i + 1; j < uniq.length; j++) {
      final a = uniq[i], b = uniq[j];
      if (a.color == b.color &&
          (a.rect.cx - b.rect.cx).abs() < 1 &&
          (a.rect.cy - b.rect.cy).abs() < 1) {
        continue;
      }
      final iou = _quadIou(a.rect, b.rect);
      if (iou > 0.20) continue;
      final d = math.sqrt(
        math.pow(a.rect.cx - b.rect.cx, 2) +
            math.pow(a.rect.cy - b.rect.cy, 2),
      );
      if (d < minDist || d > maxDist) continue;
      final la = math.max(a.rect.sideA, a.rect.sideB);
      final lb = math.max(b.rect.sideA, b.rect.sideB);
      if ((math.log(la / math.max(1e-6, lb))).abs() > 0.35) continue;
      final s = a.quality + b.quality - 0.35 * iou;
      if (s > bestScore) {
        bestScore = s;
        bestA = a;
        bestB = b;
      }
    }
  }
  if (bestA == null || bestB == null) return [uniq.first.rect];
  return [bestA.rect, bestB.rect];
}

/// 从候选里选一对：面积相近 + 中心距不过远 + 不重叠，取分数和最大者。
///
/// 面积比以两候选自身边长为尺度（`max(A,B)/min(A,B)`），
/// 中心距以较大者的对角线为尺度（[maxCenterDistFactor] 倍），
/// **两者都与绝对像素尺寸无关** —— 对应"棋子尺寸无规范"这一约束。
///
/// **默认阈值的取值依据**（Task 8 诊断：对 12 张 rank 不同的实拍照按真值对账）：
/// - `maxAreaRatio = 2.5`：正确对 `CAP5044` 实测面积比 **2.03**，原 2.0 会误杀（差 1.5%）。
/// - IoU 门 **0.35**：正确对 `CAP3588` 实测 IoU **0.212**，原 0.2 会误杀——两颗**相邻**棋子
///   的检测框本就会自然重叠，"重叠的不算两颗"用 0.2 过严。
/// - `maxCenterDistFactor = 3.0` **保持不变**：诊断显示该条件在 609 对里一次都没触发。
(RectCandidate, RectCandidate)? bestPair(
  List<RectCandidate> rs, {
  double maxAreaRatio = 2.5,
  double maxCenterDistFactor = 3.0,
}) {
  (RectCandidate, RectCandidate)? best;
  var bestScore = -1.0;
  for (var i = 0; i < rs.length; i++) {
    for (var j = i + 1; j < rs.length; j++) {
      final a = rs[i], b = rs[j];
      final areaA = a.area, areaB = b.area;
      if (areaA <= 0 || areaB <= 0) {
        continue;
      }
      final ratio = math.max(areaA, areaB) / math.min(areaA, areaB);
      if (ratio > maxAreaRatio) {
        continue;
      }

      final dist = math.sqrt(
        math.pow(a.cx - b.cx, 2) + math.pow(a.cy - b.cy, 2),
      );
      final diagA = math.sqrt(a.sideA * a.sideA + a.sideB * a.sideB);
      final diagB = math.sqrt(b.sideA * b.sideA + b.sideB * b.sideB);
      if (dist > maxCenterDistFactor * math.max(diagA, diagB)) {
        continue;
      }

      if (_rectIou(a, b) > 0.35) {
        continue; // 重叠的不算两颗（0.35：实测 0.212 的相邻真对不该被拒）
      }

      final s = a.score + b.score;
      if (s > bestScore) {
        bestScore = s;
        best = (a, b);
      }
    }
  }
  return best;
}

/// 兜底选取：按分数降序，贪心取两两互不重叠（IoU ≤ [iouThreshold]）者，至多 [max] 颗。
///
/// 用于 [PieceLocator.locate] 在 [bestPair] 选不出对时的返回。
/// 应用只需要两颗，**绝不能把 `confirmed` 全量（实测可达 9 颗）吐给下游**——那必然过检。
/// 若连一颗都取不到（`confirmed` 为空）返回 `[]`。
///
/// 注意：这是"绕开几何门"（选不出时也不超发），与"放宽 [bestPair] 几何门"
/// （让真对能被选上）互补，两者都要。
List<LocatedPiece> _topNonOverlapping(
  List<LocatedPiece> items, {
  int max = 2,
  double iouThreshold = 0.5,
}) {
  final sorted = [...items]
    ..sort((a, b) => b.rect.score.compareTo(a.rect.score));
  final kept = <LocatedPiece>[];
  for (final e in sorted) {
    if (kept.any((k) => _quadIou(k.rect, e.rect) > iouThreshold)) continue;
    kept.add(e);
    if (kept.length >= max) break;
  }
  return kept;
}

/// 一颗被定位并确认了军衔的棋子。
class LocatedPiece {
  final RectCandidate rect;
  final String rawText;
  final Rank rank;

  /// True only for a quad that passed [isTrustedTightQuad]. Downstream may
  /// direct-read colour and crop OCR straight from [rect.corners()] only when
  /// this is true.
  final bool tightTrusted;
  const LocatedPiece({
    required this.rect,
    required this.rawText,
    required this.rank,
    this.tightTrusted = false,
  });
}

/// 工作分辨率长边（像素）。所有几何阈值相对它，故与棋子绝对尺寸无关。
///
/// 取值依据：`integration_test/experiments/probe_locator_test.dart` 在 51 张实拍
/// 上遍历 `[0,480,640,720,960,1280,1600]` 的实测结果（`pieces==2` 照片数 / 51）：
/// `0→45, 480→50, 640→48, 720→48, 960→48, 1280→47, 1600→48`，错误均为 0。
/// 480 档最高（50/51），故取之。**不得凭直觉改这个值。**
const int kWorkingLongSide = 480;

/// Enable finite-segment endpoint assembly (tight per-piece quads) as the
/// primary candidate source for located pieces.
///
/// 2026-10-17 prototype: two tight quads (blue+yellow) instead of the union.
/// Downstream colour is read directly from the tight quad, so enabling this
/// is no longer gated on the legacy PASS count.
const bool kEnableTightQuadAssembly = true;

/// 【实验】用"底色色块 → 连续像素外轮廓 → 四边形"作为定位框（接缝共享、贴边）。
/// 默认关闭；经 51 张回放验证取色/OCR 不回退后再默认开启。
const bool kUseBlobQuads = true;

/// 【主路径】用"边缘区域 → 相似相邻区域配对 → 四边形"定位棋子。
/// 先于色块/Hough 路径尝试，失败再回退。
const bool kUseRegionQuads = true;

class PieceLocator {
  PieceLocator({required OcrService ocr, required void Function(String) log})
    : _ocr = ocr,
      _log = log;

  final OcrService _ocr;
  final void Function(String) _log;

  /// 检测成功门：定位结果里至少 2 个可信紧四边形，才算真正"看到两颗棋子"。
  ///
  /// 中心区变化 >20% 的门太宽松（墙角/阴影/手都会触发），生产在开闪光灯前
  /// 用本判据把关，避免误触发与空跑。
  static bool hasTwoTrustedPieces(List<LocatedPiece> pieces) =>
      pieces.where((p) => p.tightTrusted).length >= 2;

  /// 军衔判定：与生产同口径（`ocr_processor.dart` 的 `blockRanks` 收集），
  /// 覆盖全部合法军衔，不做任何特殊化。
  ///
  /// 生产是**三重门**：`filterToKnownChars` 清洗 → `isValidTextForAnyRank`
  /// （长度 ≤2、字属某军衔标签）→ `fromText != unknown`。三者缺一不可，
  /// 否则 `fromText` 的子串匹配会把 `'司令长'` 这类跨子噪声错误救成 commander。
  static bool hasValidRank(String raw) {
    final cleaned = CharDeduction.filterToKnownChars(raw);
    if (cleaned.isEmpty) return false;
    if (!CharDeduction.isValidTextForAnyRank(cleaned)) return false;
    return RankMapping.fromText(cleaned) != Rank.unknown;
  }

  /// 定位两颗棋子。
  ///
  /// **坐标空间（关键）**：线段/矩形检测在**缩放后**的工作分辨率下进行（快），
  /// 但**返回值统一换算回原图像素坐标**。这样下游的 `processImageRegion`
  /// 与 `processPhoto(imagePath: 原图)` 始终在同一个坐标系里，不会错位。
  ///
  /// [workingLongSide]：所有几何阈值都相对它，故与棋子绝对尺寸无关。
  /// 传 `<= 0` 表示"用原图长边"（不缩放）。
  Future<List<LocatedPiece>> locate(
    String imagePath, {
    int workingLongSide = kWorkingLongSide,
  }) async {
    final file = File(imagePath);
    if (!await file.exists()) return [];

    late final int origW, origH;
    late int w, h;
    late final double back;
    late final Uint8List rgba;
    try {
      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame0 = await codec.getNextFrame();
      origW = frame0.image.width;
      origH = frame0.image.height;
      final origLong = origW > origH ? origW : origH;

      // 工作分辨率
      final target = workingLongSide <= 0 ? origLong : workingLongSide;
      var frame = frame0;
      if (origLong != target) {
        final k = target / origLong;
        w = (origW * k).round();
        h = (origH * k).round();
        frame = await (await instantiateImageCodec(
          bytes,
          targetWidth: w,
          targetHeight: h,
        )).getNextFrame();
      } else {
        w = origW;
        h = origH;
      }
      // 工作坐标 -> 原图坐标的倍率（用于把结果换算回去）
      back = origW / w;

      final bd = await frame.image.toByteData(format: ImageByteFormat.rawRgba);
      if (bd == null) {
        _log('PieceLocator: decode produced no pixels for $imagePath');
        return [];
      }
      rgba = bd.buffer.asUint8List();
    } catch (e) {
      _log('PieceLocator: decode failed for $imagePath: $e');
      return [];
    }

    // 【主路径】边缘区域四边形：先聚出块状区域，再挑最像同一颗棋子的一对。
    if (kUseRegionQuads) {
      final regions = edgeRegions(rgba, w, h);
      // 配对时先用 OCR 结果做校验，筛掉读不出军衔的区域。
      final pair = await selectRegionPair(
        regions,
        (r) async => (await _confirmRect(
          imagePath,
          _rectFromQuad(r.quad),
          back,
          origW,
          origH,
          trusted: true,
        ))?.rawText,
      );
      if (pair != null) {
        // 配对成功后再各确认一次，拿到最终的 LocatedPiece。
        final confirmed = <LocatedPiece>[];
        for (final r in [pair.a, pair.b]) {
          final p = await _confirmRect(
            imagePath,
            _rectFromQuad(r.quad),
            back,
            origW,
            origH,
            trusted: true,
          );
          if (p != null) confirmed.add(p);
        }
        if (confirmed.length >= 2) {
          _log('PieceLocator: region-quad path -> ${confirmed.length}');
          return _topNonOverlapping(confirmed);
        }
        _log('PieceLocator: region-quad confirm insufficient '
            '(n=${confirmed.length}), legacy fallback');
      } else {
        _log('PieceLocator: region-quad no pair '
            '(regions=${regions.length}), legacy fallback');
      }
    }

    // 【实验】色块连续轮廓四边形：接缝共享、贴边、略内收。
    if (kUseBlobQuads) {
      final bq = colorBlobQuads(rgba, w, h);
      // 出框棋子（框角贴画面边）用色块最小外接矩形取色不稳，回退 Hough
      // （Hough 的钳制路径已验证能处理出框）。
      var anyBorder = false;
      for (final q in bq.take(2)) {
        for (final c in q) {
          if (c.$1 <= 1 || c.$2 <= 1 || c.$1 >= w - 2 || c.$2 >= h - 2) {
            anyBorder = true;
            break;
          }
        }
        if (anyBorder) break;
      }
      if (bq.length >= 2 && !anyBorder) {
        final confirmed = <LocatedPiece>[];
        for (final q in bq.take(2)) {
          final p = await _confirmRect(
            imagePath,
            _rectFromQuad(q),
            back,
            origW,
            origH,
            trusted: true,
          );
          if (p != null) confirmed.add(p);
        }
        if (confirmed.length >= 2) {
          _log('PieceLocator: blob-quad path -> ${confirmed.length}');
          return _topNonOverlapping(confirmed);
        }
      }
      _log('PieceLocator: blob-quad insufficient '
          '(n=${bq.length}, border=$anyBorder), Hough fallback');
    }

    // 逐通道颜色梯度：能抓住以**色差**为主的边（如两枚相贴棋子的接缝），
    // 灰度 Sobel 会漏掉它。其余流程（候选/打分/去重/配对）不变。
    final grad = sobelGradientsColor(rgba, w, h);

    // 标准 rho–theta Hough 有限线段：不依赖每像素梯度方向，能找回
    // 两子相贴接缝（颜色边）这类被 [detectLines] 角度分桶拆散的线段。
    // Hough 不依赖像素梯度方向，能找到接缝这类颜色边；detectLines 按方向
    // 分桶，能补上 Hough 漏掉的整族边（实测短边相接并集缺 ~45° 法线族）。
    final hough = detectHoughSegments(grad, w, h);
    final oriented = detectLines(grad, w, h);
    final lines = mergeLineSegments(hough, oriented);
    _log('PieceLocator: ${hough.length}+${oriented.length}->${lines.length} '
        'merged segments @${w}x$h');

    // 限制线数，控制组矩形的 O(n⁴) 代价（不是排除法，只是限计算量）
    // 限制线数，控制组矩形的 O(n⁴) 代价（不是排除法，只是限计算量）。
    // 上限 40（原 80）：candidateRects 是 O(n⁴)，80→40 约快 16 倍；只影响
    // 色块路径失败后的 Hough 回退，画面内棋子仍走快速的色块路径。
    final picked = selectLinesForRects(lines, maxLines: 40);

    // 尺寸阈值与主机原型同口径（工作长边 480 下：短边 45、长边 175）。
    final scale = math.max(w, h) / 480.0;
    final minSide = 45.0 * scale;
    final maxSide = 175.0 * scale;

    List<RectCandidate> rects;
    var tightOrdered = false;
    if (kEnableTightQuadAssembly) {
      final scored =
          candidateRects(
                picked,
                minSidePx: minSide,
                maxSidePx: maxSide,
                maxAspectRatio: 3.2,
              )
              .map((r) => scoreRect(r, grad, w, h))
              .where((r) => r.score >= 0.35)
              .toList();
      final selected = selectTightPieceCandidates(scored, rgba, w, h);
      if (selected.isEmpty) {
        // 大框兜底没有价值：没有可信紧四边形就报少子，不再用错误框取色/裁字。
        _log('PieceLocator: no trusted tight quad (${scored.length} candidates)');
        return const [];
      }
      // 短边相接时先得到的是两颗棋子的并集（长宽比 ~2.8）。按内部颜色
      // 过渡/内部边切成两颗，再走既有的逐子取色 + OCR。
      final expanded = <RectCandidate>[];
      for (final r in selected) {
        final aspect = math.max(r.sideA, r.sideB) /
            math.max(1e-6, math.min(r.sideA, r.sideB));
        if (aspect > 2.0) {
          final parts = splitUnionQuadBySeam(r, rgba, w, h);
          if (parts.length == 2) {
            for (final p in parts) {
              final ps = scoreRect(p, grad, w, h);
              expanded.add(ps.copyWith(score: math.max(ps.score, r.score)));
            }
            continue;
          }
        }
        expanded.add(r);
      }
      rects = expanded;
      tightOrdered = true;
      _log('PieceLocator: tight ${scored.length}->${rects.length}');
    } else {
      rects =
          _candidateRectsFromLines(
                picked,
                angleTolDeg: 12,
                minSidePx: minSide,
                maxSidePx: maxSide,
              )
              .map((r) => scoreRect(r, grad, w, h))
              .where((r) => r.score >= 0.35)
              .toList();
      rects = suppressOverlaps(rects);
    }
    _log('PieceLocator: ${rects.length} rects after score+suppress');

    // 按分数取前若干（限制 OCR 次数：每次 OCR 都要 IO + ML Kit）
    if (!tightOrdered) {
      rects.sort((a, b) => b.score.compareTo(a.score));
    }
    final top = rects.take(12).toList();

    // Trust is judged against the typical selected piece size (median), so a
    // text-local crop and a two-piece union both fail the area gate.
    final topAreas = top.map((r) => r.area).toList()..sort();
    final pairMaxArea =
        topAreas.isEmpty ? 0.0 : topAreas[topAreas.length ~/ 2].toDouble();

    // OCR 确认：**在原图坐标下**裁剪 + 识别
    final confirmed = <LocatedPiece>[];
    final confirmedIdx = <int>{};
    for (var i = 0; i < top.length; i++) {
      final trusted = tightOrdered &&
          isTrustedTightQuad(top[i], rgba, w, h,
              pairMaxArea: pairMaxArea);
      // 没有可信紧四边形就不取色/裁字（大框兜底没有价值），直接报少子。
      if (tightOrdered && !trusted) continue;
      final p = await _confirmRect(
        imagePath,
        top[i],
        back,
        origW,
        origH,
        trusted: trusted,
      );
      if (p != null) {
        confirmed.add(p);
        confirmedIdx.add(i);
      }
    }

    // Fallback for a tight quad whose per-quad OCR failed (embossed white-on-
    // blue ranks are hard for ML Kit): use full-image OCR and assign a text
    // line to a quad when the line centre lies strictly inside that *oriented*
    // quad. Never use the quad's AABB: for rotated pieces it overlaps the
    // neighbour (e.g. the green 团长 got the yellow 司令). A line inside a
    // sibling oriented quad is always rejected, so the neighbour cannot leak.
    if (confirmed.length < 2 && confirmed.length < top.length) {
      List<RecognizedText> full = const [];
      try {
        full = await _ocr.processImage(imagePath);
      } catch (_) {}
      for (var i = 0; i < top.length && confirmed.length < 2; i++) {
        if (confirmedIdx.contains(i)) continue;
        // 只允许可信紧四边形参与全图 OCR 归属。
        if (tightOrdered &&
            !isTrustedTightQuad(top[i], rgba, w, h,
                pairMaxArea: pairMaxArea)) {
          continue;
        }
        final quad = _quadScaled(top[i], back);
        final others = <List<Offset>>[
          for (var j = 0; j < top.length; j++)
            if (j != i) _quadScaled(top[j], back),
        ];
        final texts = <String>[];
        for (final o in full) {
          final c = o.boundingBox.center;
          if (others.any((q) => _pointInOffsetQuad(c, q))) continue;
          if (!_pointInOffsetQuad(c, quad)) continue;
          final t = o.text.trim();
          if (t.isNotEmpty) texts.add(t);
        }
        final valid = texts.where(hasValidRank).toList();
        if (valid.isEmpty) {
          for (var a = 0; a < texts.length; a++) {
            for (var b = 0; b < texts.length; b++) {
              if (a == b) continue;
              final joined = texts[a] + texts[b];
              if (hasValidRank(joined)) valid.add(joined);
            }
          }
          final joinedAll = texts.join();
          if (hasValidRank(joinedAll)) valid.add(joinedAll);
        }
        final rk = voteRankFromTexts(valid);
        if (rk == Rank.unknown) continue;
        _log('PieceLocator: full-image fallback rank for '
            '${top[i].cx.toStringAsFixed(0)},${top[i].cy.toStringAsFixed(0)}');
        confirmed.add(LocatedPiece(
          rect: _rectScaled(top[i], back),
          rawText: bestRawFromTexts(valid, rk),
          rank: rk,
          tightTrusted: tightOrdered,
        ));
      }
    }

    _log('PieceLocator: ${confirmed.length} confirmed pieces');

    if (tightOrdered) {
      // 只返回可信紧四边形；不信的（大框/并集/局部框）一律丢弃报少子。
      final trustedConfirmed =
          confirmed.where((p) => p.tightTrusted).toList(growable: false);
      return _topNonOverlapping(trustedConfirmed);
    }

    final cand = confirmed.map((e) => e.rect).toList();
    final pair = bestPair(cand);
    // bestPair 选不出时**不再全量返回** `confirmed`（可�?9 �?�?下游过检）�?
    // 兜底：按分数取两两互不重叠者，最�?2 颗（应用只需要两颗）。见 _topNonOverlapping�?
    if (pair == null) return _topNonOverlapping(confirmed);
    return confirmed
        .where((e) => identical(e.rect, pair.$1) || identical(e.rect, pair.$2))
        .toList();
  }

  /// 对一个候选框做 OCR 军衔确认，成功返回 [LocatedPiece]，失败返回 null。
  ///
  /// 多重试次：基础 3 试次（shrinkRatio 0/0.15/0.25）——每试次的候选文本全部
  /// 丢给 [voteRankFromTexts] 投票，[hasValidRank] 过滤噪音（与生产三重门一致）。
  /// 若基础 3 试次一个有效军衔都没读出（棋子文字可能大角度倾斜，实测斜排
  /// ~45°），追加旋转试次（把裁剪旋到水平再 OCR）；仅在前 3 试次全空时触发，
  /// 正常候选零额外开销。
  ///
  Future<LocatedPiece?> _confirmRect(
    String imagePath,
    RectCandidate r,
    double back,
    int origW,
    int origH, {
    required bool trusted,
  }) async {
    // OCR the oriented quad with everything outside it masked. A rotated
    // piece's axis-aligned bbox (and 12% pad) reaches into the adjacent piece,
    // so ML Kit merges two ranks ("排长排长") and confirmation fails.
    final quad = _quadScaled(r, back);
    final scan = _bboxOfQuad(quad, origW, origH);
    if (scan.width < 8 || scan.height < 8) return null;
    final rawTexts = <String>[];
    final allTexts = <String>[];
    void collect(List<RecognizedText> out) {
      for (final o in out) {
        final t = o.text.trim();
        if (t.isEmpty) continue;
        allTexts.add(t);
        if (hasValidRank(t)) rawTexts.add(t);
      }
    }

    // Only a trusted tight quad is the physical piece boundary, so only it may
    // be used directly as the rank crop. A bad/legacy box must not guide OCR.
    if (trusted) {
      final base = _expandQuad(quad, 1.04);
      // Oriented crop only. Try the exact quad, a small pad, and a higher
      // rectification scale. No axis-aligned fallback: a rotated piece's AABB
      // includes its neighbour and can assign the neighbour's rank.
      final attempts = <({List<Offset> q, double pad, double scale})>[
        (q: base, pad: 0.0, scale: 360),
        (q: base, pad: 0.05, scale: 360),
        (q: base, pad: 0.10, scale: 360),
        (q: quad, pad: 0.05, scale: 360),
        (q: quad, pad: 0.10, scale: 360),
        (q: quad, pad: 0.16, scale: 360),
        (q: base, pad: 0.10, scale: 560),
        (q: base, pad: 0.16, scale: 560),
      ];
      for (final a in attempts) {
        try {
          collect(await _ocr.processQuadRegion(
            imagePath,
            a.q,
            padRatio: a.pad,
            minShortSide: a.scale,
          ));
        } catch (_) {}
        if (rawTexts.isNotEmpty) break;
      }
    }
    if (!trusted && rawTexts.isEmpty) {
      final pad = 0.12 * math.max(r.sideA, r.sideB) * back;
      final legacy = Rect.fromLTRB(
        (scan.left - pad).clamp(0, origW.toDouble()),
        (scan.top - pad).clamp(0, origH.toDouble()),
        (scan.right + pad).clamp(0, origW.toDouble()),
        (scan.bottom + pad).clamp(0, origH.toDouble()),
      );
      for (final sh in const [0.0, 0.15, 0.25]) {
        List<RecognizedText> out;
        try {
          out =
              await _ocr.processImageRegion(imagePath, legacy, shrinkRatio: sh);
        } catch (_) {
          continue;
        }
        collect(out);
      }
      if (rawTexts.isEmpty) {
        for (final angle in const [225.0, 45.0, 135.0, 90.0, 180.0, 270.0]) {
          List<RecognizedText> out;
          try {
            out = await _ocr.processImageRegion(
              imagePath,
              legacy,
              shrinkRatio: 0.15,
              rotations: [angle],
            );
          } catch (_) {
            continue;
          }
          collect(out);
          if (rawTexts.isNotEmpty) break;
        }
      }
    }
    if (rawTexts.isEmpty && allTexts.isNotEmpty) {
      // Vertical ranks are often split by ML Kit into one character per line
      // ("排" + "长"). Try every ordered pair and the full concatenation.
      for (var i = 0; i < allTexts.length; i++) {
        for (var j = 0; j < allTexts.length; j++) {
          if (i == j) continue;
          final joined = allTexts[i] + allTexts[j];
          if (hasValidRank(joined)) rawTexts.add(joined);
        }
      }
      final joinedAll = allTexts.join();
      if (hasValidRank(joinedAll)) rawTexts.add(joinedAll);
    }
    _log('confirm center=(${r.cx.toStringAsFixed(0)},'
        '${r.cy.toStringAsFixed(0)}) '
        'sides=${r.sideA.toStringAsFixed(0)}x${r.sideB.toStringAsFixed(0)} '
        'texts=$allTexts valid=$rawTexts');
    final rk = voteRankFromTexts(rawTexts);
    if (rk == Rank.unknown) return null;
    // 不在这里钳制返回矩形：钳制只应作用于"本棋子采样"（在 analyzeColor
    // 内对角点做），不能改变定位框的原始几何——否则一颗探出画面的棋子的
    // 钳制会改动它相邻那颗棋子的接缝/邻域几何，把邻居结果也带翻（解耦）。
    return LocatedPiece(
      rect: _rectScaled(r, back),
      rawText: bestRawFromTexts(rawTexts, rk),
      rank: rk,
      tightTrusted: trusted,
    );
  }
}

/// 把候选的包围盒按 [k] 缩放到目标坐标空间。
List<Offset> _quadScaled(RectCandidate r, double k) => [
  for (final c in r.corners()) Offset(c.$1 * k, c.$2 * k),
];

List<Offset> _expandQuad(List<Offset> quad, double scale) {
  var cx = 0.0, cy = 0.0;
  for (final p in quad) {
    cx += p.dx;
    cy += p.dy;
  }
  cx /= quad.length;
  cy /= quad.length;
  return [
    for (final p in quad)
      Offset(cx + (p.dx - cx) * scale, cy + (p.dy - cy) * scale),
  ];
}

Rect _bboxOfQuad(List<Offset> quad, int w, int h) {
  var x0 = double.infinity, y0 = double.infinity;
  var x1 = double.negativeInfinity, y1 = double.negativeInfinity;
  for (final p in quad) {
    if (p.dx < x0) x0 = p.dx;
    if (p.dx > x1) x1 = p.dx;
    if (p.dy < y0) y0 = p.dy;
    if (p.dy > y1) y1 = p.dy;
  }
  return Rect.fromLTRB(
    x0.clamp(0, w.toDouble()),
    y0.clamp(0, h.toDouble()),
    x1.clamp(0, w.toDouble()),
    y1.clamp(0, h.toDouble()),
  );
}

/// 把候选（中心/边长/朝向）按 [k] 缩放到目标坐标空间。
RectCandidate _rectScaled(RectCandidate r, double k) => RectCandidate(
  cx: r.cx * k,
  cy: r.cy * k,
  sideA: r.sideA * k,
  sideB: r.sideB * k,
  angleDeg: r.angleDeg,
  score: r.score,
  edgeSupport: r.edgeSupport,
);
