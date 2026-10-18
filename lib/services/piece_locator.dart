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
import 'ocr_service.dart';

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
  );

  /// 四角点，顺序 左上→右上→右下→左下（相对 angleDeg 的局部坐标）。
  /// 若设置了 [minX]~[maxY] 钳制范围，则每个角点先按平行四边形算出，
  /// 再各自钳到范围内（保证在画面内）。
  List<(double, double)> corners() {
    final t = angleDeg * math.pi / 180.0;
    final ux = math.cos(t), uy = math.sin(t); // 沿 sideA
    final vx = -uy, vy = ux; // 法向，沿 sideB
    final ha = sideA / 2, hb = sideB / 2;
    double c(double v, double lo, double hi) => math.min(math.max(v, lo), hi);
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
      final sideA = (a1.rho - a2.rho).abs();
      if (sideA < minSidePx || sideA > maxSidePx) continue;

      final aLo = math.min(a1.rho, a2.rho);
      final aHi = math.max(a1.rho, a2.rho);
      final a1Span = _span(a1, a1.normalDeg, alongNormal: false);
      final a2Span = _span(a2, a1.normalDeg, alongNormal: false);

      for (var k = 0; k < bounded.length; k++) {
        for (var l = k + 1; l < bounded.length; l++) {
          final b1 = bounded[k], b2 = bounded[l];
          if (_angDiff(b1.normalDeg, b2.normalDeg) > angleTolDeg) continue;
          if ((_angDiff(b1.normalDeg, a1.normalDeg) - 90).abs() > angleTolDeg) {
            continue;
          }
          final sideB = (b1.rho - b2.rho).abs();
          if (sideB < minSidePx || sideB > maxSidePx) continue;

          final aspect = sideA > sideB ? sideA / sideB : sideB / sideA;
          if (aspect < minAspectRatio || aspect > maxAspectRatio) continue;

          // 两条 A 边沿 B 方向的跨度（端点决定，不是无限直线）
          final b1T = _project(b1, a1.normalDeg, alongNormal: false);
          final b2T = _project(b2, a1.normalDeg, alongNormal: false);
          final bLo = math.min(b1T, b2T);
          final bHi = math.max(b1T, b2T);
          final ca1 = _coverage(a1Span.$1, a1Span.$2, bLo, bHi);
          final ca2 = _coverage(a2Span.$1, a2Span.$2, bLo, bHi);
          if (ca1 < minExtentFrac || ca2 < minExtentFrac) continue;

          // 两条 B 边沿 A 方向的跨度
          final b1Span = _span(b1, a1.normalDeg, alongNormal: true);
          final b2Span = _span(b2, a1.normalDeg, alongNormal: true);
          final cb1 = _coverage(b1Span.$1, b1Span.$2, aLo, aHi);
          final cb2 = _coverage(b2Span.$1, b2Span.$2, aLo, aHi);
          if (cb1 < minExtentFrac || cb2 < minExtentFrac) continue;

          final c = _intersectCenter(a1, a2, b1, b2);
          if (c == null) continue;
          out.add(
            _QuadSeed(
              RectCandidate(
                cx: c.$1,
                cy: c.$2,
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
  final seeds = _dropInscribedSeeds(_dedupeSeeds(out));
  return [for (final s in seeds) s.rect];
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

/// 去掉“被更大的同向候选包住、且四边覆盖更差”的小候选。
///
/// 同一颗棋子可能因强边/文字边组合出多个近似框；若小框几乎落在大框内部
/// （bbox IoU ≥0.70）、短边几乎相同、长边被截短，并且大框的四边线段覆盖
/// 质量更高，则小框只是局部框。用覆盖质量而不是分数，避免把“用外边界围成
/// 的紧四边形”让位给“用内部短线围成的局部框”。
List<_QuadSeed> _dropInscribedSeeds(List<_QuadSeed> seeds) {
  final keep = List<bool>.filled(seeds.length, true);
  for (var i = 0; i < seeds.length; i++) {
    final small = seeds[i].rect;
    final ss = small.sideA < small.sideB
        ? (small.sideA, small.sideB)
        : (small.sideB, small.sideA);
    for (var j = 0; j < seeds.length; j++) {
      if (i == j) continue;
      final big = seeds[j].rect;
      if (big.area < small.area * 1.15) continue;
      if (_rectAngDiff(big.angleDeg, small.angleDeg) > 8) continue;
      if (_rectIou(big, small) <= 0.70) continue;
      if (seeds[j].coverage <= seeds[i].coverage + 0.03) continue;
      final bs = big.sideA < big.sideB
          ? (big.sideA, big.sideB)
          : (big.sideB, big.sideA);
      // 只丢掉“短边相同、长边被截短”的局部框；若长短边一起变大，
      // 那是另一条更松的候选，交给 suppressOverlaps 按分数处理。
      if (bs.$1 < ss.$1 * 0.92 || bs.$1 > ss.$1 * 1.08) continue;
      if (bs.$2 < ss.$2 * 1.08) continue;
      keep[i] = false;
      break;
    }
  }
  return [
    for (var i = 0; i < seeds.length; i++)
      if (keep[i]) seeds[i],
  ];
}

/// 同一矩形的朝向差（矩形 90° 旋转等价）。
double _rectAngDiff(double a, double b) {
  final d = _angDiff(a, b) % 90.0;
  return math.min(d, 90.0 - d);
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
  final purity = bestN / total;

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
  double minBandPurity = 0.50,
  double minScore = 0.55,
  double maxAspect = 1.85,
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

/// Pick tight per-piece quads by colour purity, not by edge score alone.
///
/// The union of two adjacent pieces and loose partial boxes can have a higher
/// edge score than the true piece, and `suppressCompositeRects` can mistake a
/// full piece for a composition of two text-local boxes. A tight piece quad is
/// dominated by one background colour (purity ~0.65-0.85), while a union mixes
/// two colours plus background (purity ~0.35-0.45). Ranking by
/// `score * purity^2 * area` therefore prefers the full tight quad. Return up
/// to [maxPerColor] alternatives for each of the two strongest colours so OCR
/// confirmation can fall back without re-introducing a union.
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
  final strict = <_TightPick>[];
  final lowFill = <_TightPick>[];
  for (final r in rs) {
    if (r.score < 0.35) continue;
    final fill = tightQuadFill(r, rgba, w, h);
    if (fill == null) continue;
    final quality = r.score * fill.purity * fill.purity * r.area;
    if (fill.purity >= minPurity) {
      strict.add(_TightPick(r, fill.color, fill.purity, quality));
    } else if (fill.bandPurity >= minBandPurity) {
      // Edge/occluded piece: the whole quad is mixed but the inner ring is one
      // clean face (CAP7668 green). Only used when that colour has no strict
      // candidate, so loose boxes cannot displace the normal tight quads.
      lowFill.add(_TightPick(r, fill.color, fill.purity, quality));
    }
  }
  final strictColors = strict.map((p) => p.color).toSet();
  final picks = <_TightPick>[
    ...strict,
    ...lowFill.where((p) => !strictColors.contains(p.color)),
  ];
  if (picks.isEmpty) return const [];

  // Pieces come in one physical size per photo. Drop size outliers before
  // choosing colours: a two-piece union is much larger than the median,
  // while a text-local/partial crop is much smaller.
  if (picks.length >= 6) {
    final areas = picks.map((p) => p.rect.area).toList()..sort();
    final median = areas[areas.length ~/ 2];
    picks.removeWhere((p) =>
        p.rect.area > median * 2.0 || p.rect.area < median * 0.45);
  }
  if (picks.isEmpty) return const [];
  picks.sort((a, b) => b.quality.compareTo(a.quality));

  final deduped = <_TightPick>[];
  for (final p in picks) {
    final dup = deduped.any(
      (k) =>
          k.color == p.color &&
          (k.rect.cx - p.rect.cx).abs() <= 3 &&
          (k.rect.cy - p.rect.cy).abs() <= 3 &&
          (k.rect.sideA - p.rect.sideA).abs() <= 3 &&
          (k.rect.sideB - p.rect.sideB).abs() <= 3,
    );
    if (!dup) deduped.add(p);
  }
  if (deduped.isEmpty) return const [];

  final bestByColor = <PieceColor, double>{};
  for (final p in deduped) {
    final cur = bestByColor[p.color];
    if (cur == null || p.quality > cur) bestByColor[p.color] = p.quality;
  }
  final colors = bestByColor.keys.toList()
    ..sort((a, b) => bestByColor[b]!.compareTo(bestByColor[a]!));
  if (colors.length < 2) return const [];
  final topColors = colors.take(2).toList();
  final perColor = <PieceColor, List<_TightPick>>{
    for (final c in topColors) c: <_TightPick>[],
  };
  for (final p in deduped) {
    final list = perColor[p.color];
    if (list != null && list.length < maxPerColor) list.add(p);
  }

  final out = <RectCandidate>[];
  for (var i = 0; i < maxPerColor; i++) {
    for (final c in topColors) {
      final list = perColor[c]!;
      if (i >= list.length) continue;
      final cand = list[i].rect;
      if (out.any((o) => _rectIou(o, cand) > 0.35)) continue;
      out.add(cand);
      if (out.length >= maxTotal) return out;
    }
  }
  return out;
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
    if (kept.any((k) => _rectIou(k.rect, e.rect) > iouThreshold)) continue;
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

class PieceLocator {
  PieceLocator({required OcrService ocr, required void Function(String) log})
    : _ocr = ocr,
      _log = log;

  final OcrService _ocr;
  final void Function(String) _log;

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

    // 逐通道颜色梯度：能抓住以**色差**为主的边（如两枚相贴棋子的接缝），
    // 灰度 Sobel 会漏掉它。其余流程（候选/打分/去重/配对）不变。
    final grad = sobelGradientsColor(rgba, w, h);

    final lines = detectLines(grad, w, h);
    _log('PieceLocator: ${lines.length} lines @${w}x$h');

    // 限制线数，控制组矩形的 O(n⁴) 代价（不是排除法，只是限计算量）
    final picked = selectLinesForRects(lines);

    // 边长阈值相对工作分辨率：0.04 ~ 0.6 长边（覆盖大范围尺寸，不锁死）
    final minSide = w * 0.04;
    final maxSide = w * 0.60;

    List<RectCandidate> rects;
    var tightOrdered = false;
    if (kEnableTightQuadAssembly) {
      final scored =
          candidateRects(picked, minSidePx: minSide, maxSidePx: maxSide)
              .map((r) => scoreRect(r, grad, w, h))
              .where((r) => r.score >= 0.35)
              .toList();
      final selected = selectTightPieceCandidates(scored, rgba, w, h);
      if (selected.isNotEmpty) {
        rects = selected;
        tightOrdered = true;
        _log('PieceLocator: tight ${scored.length}->${rects.length}');
      } else {
        rects = suppressOverlaps(suppressCompositeRects(scored));
        _log('PieceLocator: tight fallback ${scored.length}->${rects.length}');
      }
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
    // line to a quad when the line centre lies inside that quad.
    if (confirmed.length < 2 && confirmed.length < top.length) {
      List<RecognizedText> full = const [];
      try {
        full = await _ocr.processImage(imagePath);
      } catch (_) {}
      for (var i = 0; i < top.length && confirmed.length < 2; i++) {
        if (confirmedIdx.contains(i)) continue;
        final quad = _quadScaled(top[i], back);
        final grown = _expandQuad(quad, 1.25);
        final others = <List<Offset>>[
          for (var j = 0; j < top.length; j++)
            if (j != i) _quadScaled(top[j], back),
        ];
        final texts = <String>[];
        for (final o in full) {
          final c = o.boundingBox.center;
          if (others.any((q) => _pointInOffsetQuad(c, q))) continue;
          if (!_pointInOffsetQuad(c, grown)) continue;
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
        ));
      }
    }

    _log('PieceLocator: ${confirmed.length} confirmed pieces');

    if (tightOrdered) {
      // Prefer a pair of trusted tight quads; only then fall back to any
      // non-overlapping pair (untrusted pieces still use the previous path).
      for (final requireTrusted in const [true, false]) {
        for (var i = 0; i < confirmed.length; i++) {
          if (requireTrusted && !confirmed[i].tightTrusted) continue;
          for (var j = i + 1; j < confirmed.length; j++) {
            if (requireTrusted && !confirmed[j].tightTrusted) continue;
            if (_rectIou(confirmed[i].rect, confirmed[j].rect) <= 0.35) {
              return [confirmed[i], confirmed[j]];
            }
          }
        }
      }
      return _topNonOverlapping(confirmed);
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
    final grown = _expandQuad(quad, 1.04);
    final scan = _bboxOfQuad(grown, origW, origH);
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
      try {
        collect(await _ocr.processQuadRegion(imagePath, grown));
      } catch (_) {}
    }
    if (rawTexts.isEmpty) {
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
