import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../models/rank.dart';
import '../utils/char_knowledge.dart';
import '../utils/rank_mapping.dart';
import '../utils/rank_voting.dart';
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

  const RectCandidate({
    required this.cx,
    required this.cy,
    required this.sideA,
    required this.sideB,
    required this.angleDeg,
    required this.score,
    required this.edgeSupport,
  });

  RectCandidate copyWith({double? score, double? edgeSupport}) => RectCandidate(
        cx: cx,
        cy: cy,
        sideA: sideA,
        sideB: sideB,
        angleDeg: angleDeg,
        score: score ?? this.score,
        edgeSupport: edgeSupport ?? this.edgeSupport,
      );

  /// 四角点，顺序 左上→右上→右下→左下（相对 angleDeg 的局部坐标）。
  List<(double, double)> corners() {
    final t = angleDeg * math.pi / 180.0;
    final ux = math.cos(t), uy = math.sin(t); // 沿 sideA
    final vx = -uy, vy = ux; // 法向，沿 sideB
    final ha = sideA / 2, hb = sideB / 2;
    return [
      (cx - ux * ha - vx * hb, cy - uy * ha - vy * hb),
      (cx + ux * ha - vx * hb, cy + uy * ha - vy * hb),
      (cx + ux * ha + vx * hb, cy + uy * ha + vy * hb),
      (cx - ux * ha + vx * hb, cy - uy * ha + vy * hb),
    ];
  }

  double get area => sideA * sideB;

  @override
  String toString() => 'Rect(θ=${angleDeg.toStringAsFixed(0)}° '
      '${sideA.toStringAsFixed(0)}x${sideB.toStringAsFixed(0)} '
      '@(${cx.toStringAsFixed(0)},${cy.toStringAsFixed(0)}) '
      'support=${edgeSupport.toStringAsFixed(2)})';
}

/// 由直线段构造矩形候选。
///
/// 判据（用户口述的"找像"）：一颗棋子 = 一对平行边 + 垂直的一对平行边围成的
/// 紧致格。任取两组线 `(a1,a2)` 与 `(b1,b2)`，若 a 组方向与 b 组方向近似垂直、
/// 且各自两条线近似平行，则四线围成一矩形。**候选生成保持全枚举**——正确紧致格
/// 与"两子并集"都产自这里；并集的剔除不能放在这一层，见 [dropContainers] 及
/// [PieceLocator.locate] 里的调用点。
///
/// 为什么不能在这一层按"并集=容器"剔除：实测诊断
/// （`.superpowers/.../diag-cands.md` + `test/diag_cands_test.dart` 的线端点转储）显示
/// 真棋子**内部**常有同族边线——文字笔画/反光/卡面压痕形成与真边同长的平行线
/// （CAP4736 的 ρ=27.6/64.0 落在子格内部 s 区间、ρ=64.0 贯穿整子，把子格平铺成
/// 两块 56%/44%；CAP5477 的 ρ=241.3/320.1 长 89px 与真边等长）。于是"ρ 相邻成对"
/// "内含 ≥25% 单胞"“被 ≥2 胞平铺”三种几何判据在原始候选层都会把正确紧致格一并
/// 杀掉（已逐一遍历：CAP4736/CAP5477 的 69×110/78×102/72.8×103.9 紧致格实测消失）。
/// 并集↔紧致格在原始候选层几何上**不可分**；唯一无歧义的区分点在 OCR 确认之后：
/// 并集读得出完整军衔，而子格内部的字区胞（部分笔画）确认不了军衔，不会进入
/// `confirmed`。故并集剔除放在 [dropContainers]（对已确认列表执行）。
///
/// 纯几何，**不涉及颜色**。所有长度阈值为绝对像素（调用方按工作分辨率给）。
///
/// **复杂度**：本实现是四重循环（O(n⁴)），故**调用前必须先限制线数**
/// —— 见 [selectLinesForRects]。直接喂几十条线会产出上百万候选。
List<RectCandidate> candidateRects(
  List<LineSegment> lines, {
  double angleTolDeg = 12,
  double minSidePx = 40,
  double maxSidePx = 1e9,
}) {
  final out = <RectCandidate>[];
  for (var i = 0; i < lines.length; i++) {
    for (var j = i + 1; j < lines.length; j++) {
      final a1 = lines[i], a2 = lines[j];
      if (_angDiff(a1.normalDeg, a2.normalDeg) > angleTolDeg) continue; // 需平行
      final sideA = (a1.rho - a2.rho).abs();
      if (sideA < minSidePx || sideA > maxSidePx) continue;

      for (var k = 0; k < lines.length; k++) {
        for (var l = k + 1; l < lines.length; l++) {
          final b1 = lines[k], b2 = lines[l];
          if (_angDiff(b1.normalDeg, b2.normalDeg) > angleTolDeg) continue;
          // b 组须与 a 组垂直
          if ((_angDiff(b1.normalDeg, a1.normalDeg) - 90).abs() > angleTolDeg) {
            continue;
          }
          final sideB = (b1.rho - b2.rho).abs();
          if (sideB < minSidePx || sideB > maxSidePx) continue;

          final c = _intersectCenter(a1, a2, b1, b2);
          if (c == null) continue;
          out.add(RectCandidate(
            cx: c.$1,
            cy: c.$2,
            sideA: sideA,
            sideB: sideB,
            angleDeg: a1.normalDeg,
            score: 0,
            edgeSupport: 0,
          ));
        }
      }
    }
  }
  return out;
}

/// 最紧致格判据的**最终关口**：剔除"容器"格。
///
/// 规则：若候选 `r` 的四边形几乎完全装下（[_quadInside]，四角点全在 `r` 内）另一个
/// 候选胞 `inner`，且 `inner` 的面积占 `r` 的 [minInnerFrac]~[maxInnerFrac]（显著小
/// 于 `r` 又足够大），则 `r` 不是"不含其它棋子胞的最紧致格"，被剔除。这专治两子
/// "并集"格：并集恰好按一颗子（~50% 面积、完全内含）被识别为容器并清除；真正更大
/// 的容器（子只占 ~20%+）同样被清。而真正的单颗紧致格之间两两重叠度 ≤0.35
/// （`bestPair` 的 IoU 门实测），互不内含，全部保留。
///
/// **必须作用在 OCR 确认之后**（[PieceLocator.locate] 在 [bestPair] 前调用）：
/// 原始候选里子格内部还有字区胞（占子格 30~44%、完全内含），但它们读不出完整
/// 军衔、进不了 `confirmed`，所以在确认集里只有"并集↔紧致子"这类真的内含关系
/// 存在，这里剔除并集是安全且无歧义的。
List<RectCandidate> dropContainers(
  List<RectCandidate> rs, {
  double minInnerFrac = 0.2,
  double maxInnerFrac = 2.0 / 3.0,
}) {
  final kept = <RectCandidate>[];
  for (final r in rs) {
    var containsCell = false;
    for (final inner in rs) {
      if (identical(inner, r)) continue;
      if (inner.area < r.area * minInnerFrac) continue;
      if (inner.area >= r.area * maxInnerFrac) continue;
      if (_quadInside(inner, r)) {
        containsCell = true;
        break;
      }
    }
    if (!containsCell) kept.add(r);
  }
  return kept;
}

/// [inner] 的四个角点是否全部落在 [outer] 的凸四边形内（容差为 [tolFrac]×outer 短边）。
///
/// 用凸多边形的叉积符号判定（角点顺序 [RectCandidate.corners] 为一致的
/// 左上→右上→右下→左下）。为什么不用包围盒：候选可旋转，旋转格的 bbox 有
/// 观景 padding，bbox 内含判定会漏判真内含关系；角点判定与旋转无关、对凸四边形
/// 精确。为什么要有容差：紧致子与并集格可能由**不同**的检出线围成（密度/角度
/// 量化的极小差异），子角点会比并集边外凸亚像素~几像素（实测 CAP4736 右子角点
/// 外凸 0.1px、可能更大）；容差按 outer 短边比例取（工作/原图坐标分辨率无关，
/// 调用方在**原图坐标**下执行 dropContainers）。比例上限由"两子间距"约束：相邻
/// 子沿接缝方向的角点距 ~半子宽（远大于 8% 短边），不会把子误认为内含另一子。
bool _quadInside(RectCandidate inner, RectCandidate outer, {double tolFrac = 0.08}) {
  final tol = tolFrac * math.min(outer.sideA, outer.sideB);
  final q = outer.corners();
  for (final c in inner.corners()) {
    if (!_pointInQuadTol(c, q, tol)) return false;
  }
  return true;
}

/// 点是否在凸四边形内：到每条边的**有符号距离** ≥ -[tol]（容差放行近边/亚像素外凸）。
bool _pointInQuadTol((double, double) p, List<(double, double)> q, double tol) {
  for (var i = 0; i < 4; i++) {
    final a = q[i], b = q[(i + 1) % 4];
    final ex = b.$1 - a.$1, ey = b.$2 - a.$2;
    final cross = ex * (p.$2 - a.$2) - ey * (p.$1 - a.$1);
    final len = math.sqrt(ex * ex + ey * ey);
    if (len < 1e-9) continue;
    if (cross / len < -tol) return false;
  }
  return true;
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
List<LineSegment> selectLinesForRects(List<LineSegment> lines, {int maxLines = 40}) {
  if (lines.length <= maxLines) return lines;
  final sorted = [...lines]..sort((a, b) => b.support.compareTo(a.support));
  return sorted.take(maxLines).toList();
}

/// 四条线围成的矩形中心：两组的交点取平均。
(double, double)? _intersectCenter(
    LineSegment a1, LineSegment a2, LineSegment b1, LineSegment b2) {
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

/// 四边各自的"落在强边缘且方向一致"的采样命中比例（长度恒为 4）。
///
/// 与 [edgeSupport] 同一套邻域搜索口径，只是**按边分别统计**，供分数层的
/// "手指遮挡容差"判定用：若恰好一条边弱、其余三条强，则该条边的低支持
/// 不应把整颗棋子判死（见 [scoreRect]）。
List<double> edgeHitRatios(
  RectCandidate r,
  Gradients g,
  int w,
  int h, {
  double magThreshold = 48,
  double angleTolDeg = 20,
  int searchRadius = 3,
}) {
  final cs = r.corners();
  final ratios = <double>[];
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
    var hit = 0;
    for (var s = 0; s < steps; s++) {
      final t = s / (steps - 1);
      final x0 = (p0.$1 + dx * t).round();
      final y0 = (p0.$2 + dy * t).round();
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
    ratios.add(steps == 0 ? 0 : hit / steps);
  }
  return ratios;
}

/// 四条边落在**强边缘且方向一致**的采样比例 —— 即用户说的"强边界"。
///
/// 四边命中比例的平均。沿每条边等距采样；在每个采样点的 **±[searchRadius] 邻域**内
/// 取最强梯度像素，若其 `mag >= magThreshold` 且线段方向与这条边的方向差在
/// [angleTolDeg] 内，记为命中。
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
  final es = edgeHitRatios(r, g, w, h,
      magThreshold: magThreshold, angleTolDeg: angleTolDeg, searchRadius: searchRadius);
  if (es.isEmpty) return 0;
  return es.reduce((a, b) => a + b) / es.length;
}

/// 手指遮挡容差：判定"弱边"的边支持阈值。
const double kWeakEdgeSupport = 0.35;

/// 给候选打分。
///
/// `score` 默认 = [edgeSupport]（四边命中平均），但在**恰好一条**边弱
/// （`< [kWeakEdgeSupport]`）而其余三条强时，按"手指挡住一条边"处理：
/// 用**最强三条边的平均**作为分数（该弱边不参与平均），四边原始平均仍存入
/// [RectCandidate.edgeSupport] 供诊断。
///
/// 为什么需要该容差：判据要求"连接边连续/直线明确（反光可容忍）"，且手指
/// 可能压住一个子的一条边。若仍用四边平均，一条被挡住的真边会把分数拉到
/// ~0.75 以下、与"两条以上弱边"的真实噪格难以区分，运气差就被 0.35 门或
/// 排序挤掉。只容差**一条**弱边：两条以上弱边仍按原口径打分（真弱格）。
RectCandidate scoreRect(RectCandidate r, Gradients g, int w, int h) {
  final es = edgeHitRatios(r, g, w, h);
  final mean4 = es.isEmpty ? 0.0 : es.reduce((a, b) => a + b) / es.length;
  var score = mean4;
  if (es.length == 4 &&
      es.where((e) => e < kWeakEdgeSupport).length == 1) {
    final s = [...es]..sort();
    score = (s[1] + s[2] + s[3]) / 3;
  }
  return r.copyWith(edgeSupport: mean4, score: score);
}

List<double> _bboxOf(RectCandidate r) {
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

double _rectIou(RectCandidate a, RectCandidate b) {
  // 用轴对齐包围盒近似（候选可旋转，但 IoU 只用于去重，近似足够）
  final A = _bboxOf(a), B = _bboxOf(b);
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

      final dist = math.sqrt(math.pow(a.cx - b.cx, 2) + math.pow(a.cy - b.cy, 2));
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
  final sorted = [...items]..sort((a, b) => b.rect.score.compareTo(a.rect.score));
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
  const LocatedPiece({required this.rect, required this.rawText, required this.rank});
}

/// 工作分辨率长边（像素）。所有几何阈值相对它，故与棋子绝对尺寸无关。
///
/// 取值依据：`integration_test/experiments/probe_locator_test.dart` 在 51 张实拍
/// 上遍历 `[0,480,640,720,960,1280,1600]` 的实测结果（`pieces==2` 照片数 / 51）：
/// `0→45, 480→50, 640→48, 720→48, 960→48, 1280→47, 1600→48`，错误均为 0。
/// 480 档最高（50/51），故取之。**不得凭直觉改这个值。**
const int kWorkingLongSide = 480;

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
        frame = await (await instantiateImageCodec(bytes,
                targetWidth: w, targetHeight: h))
            .getNextFrame();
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

    final allRects = candidateRects(picked, minSidePx: minSide, maxSidePx: maxSide);
    var rects = allRects.map((r) => scoreRect(r, grad, w, h)).toList();
    // 去掉"强边界"不成立的（支持率阈值与分辨率无关，是比例）
    rects = rects.where((r) => r.score >= 0.35).toList();
    rects = suppressOverlaps(rects);
    _log('PieceLocator: ${rects.length} rects after score+suppress');

    // 按分数取前若干（限制 OCR 次数：每次 OCR 都要 IO + ML Kit）
    rects.sort((a, b) => b.score.compareTo(a.score));
    final top = rects.take(12).toList();

    // OCR 确认：**在原图坐标下**裁剪 + 识别
    final confirmed = <LocatedPiece>[];
    for (final r in top) {
      final box = _bboxScaled(r, back);
      if (box.width < 8 || box.height < 8) {
        continue;
      }
      // 外扩 12%（相对自身边长），把棋子完整边缘纳入
      final pad = 0.12 * math.max(r.sideA, r.sideB) * back;
      final scan = Rect.fromLTRB(
        (box.left - pad).clamp(0, origW.toDouble()),
        (box.top - pad).clamp(0, origH.toDouble()),
        (box.right + pad).clamp(0, origW.toDouble()),
        (box.bottom + pad).clamp(0, origH.toDouble()),
      );
      // 每候选：3 试次 OCR（shrinkRatio 0/0.15/0.25），把每试次的候选文本全部
      // 丢给 voteRankFromTexts 投票；hasValidRank 过滤掉无需入读的噪音文本
      // （与生产三重门一致，hasValidRank 保留）。
      final trials = [0.0, 0.15, 0.25];
      final rawTexts = <String>[];
      for (final sh in trials) {
        List<RecognizedText> out;
        try {
          out = await _ocr.processImageRegion(imagePath, scan, shrinkRatio: sh);
        } catch (_) {
          continue;
        }
        for (final o in out) {
          if (hasValidRank(o.text)) rawTexts.add(o.text);
        }
      }
      final rk = voteRankFromTexts(rawTexts);
      if (rk == Rank.unknown) continue;
      confirmed.add(LocatedPiece(
          rect: _rectScaled(r, back),
          rawText: bestRawFromTexts(rawTexts, rk),
          rank: rk));
    }
    _log('PieceLocator: ${confirmed.length} confirmed pieces');

    // 剔除"并集"容器格：两子并集格也能 OCR 出完整军衔而进入 confirmed，但它包含
    // 真正的紧致子格（IoU≈0.5 在 suppressOverlaps 的 0.5 门边上，若单颗子未被
    // OCR 确认，兜底 _topNonOverlapping 会给出重叠的 {子, 并集}——设备 diag2 实测
    // CAP4736 正是如此）。此时只有"并集↔紧致子"是唯一无歧义的包含关系（字区胞
    // 确认不了军衔，不会进来），dropContainers 据此把并集格清走，再交给 bestPair。
    final cand = dropContainers(confirmed.map((e) => e.rect).toList());
    final pair = bestPair(cand);
    // bestPair 选不出时**不再全量返回** `confirmed`（可达 9 颗 → 下游过检）。
    // 兜底：按分数取两两互不重叠者，最多 2 颗（应用只需要两颗）。见 _topNonOverlapping。
    if (pair == null) return _topNonOverlapping(confirmed);
    return confirmed
        .where((e) => identical(e.rect, pair.$1) || identical(e.rect, pair.$2))
        .toList();
  }
}

/// 把候选的包围盒按 [k] 缩放到目标坐标空间。
Rect _bboxScaled(RectCandidate r, double k) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final c in cs) {
    if (c.$1 < x0) x0 = c.$1;
    if (c.$1 > x1) x1 = c.$1;
    if (c.$2 < y0) y0 = c.$2;
    if (c.$2 > y1) y1 = c.$2;
  }
  return Rect.fromLTRB(x0 * k, y0 * k, x1 * k, y1 * k);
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
