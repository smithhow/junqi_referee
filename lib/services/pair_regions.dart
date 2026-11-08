import 'dart:math' as math;

import 'region_quad.dart';

/// 一对相似且相邻的区域，score 越大表示越可能属于同一颗棋子。
class RegionPair {
  final RegionQuad a, b;
  final double score;

  RegionPair(this.a, this.b, this.score);
}

/// 从边缘区域中选出最可能成对的一对。
///
/// 候选条件：面积比 ≥ 1/1.3、长宽比差值 ≤ 0.4、bbox 最小间距 < 10px。
/// 按 score 降序，最多对前 8 对调用 [ocrValid]；先校验 a，再校验 b，
/// 两者都非空即返回，否则返回 null。
Future<RegionPair?> selectRegionPair(
  List<RegionQuad> regions,
  Future<String?> Function(RegionQuad) ocrValid, {
  double minAreaRatio = 1 / 1.3,
}) async {
  if (regions.length < 2) return null;

  final candidates = <_Candidate>[];
  for (var i = 0; i < regions.length; i++) {
    for (var j = i + 1; j < regions.length; j++) {
      final a = regions[i], b = regions[j];
      // 面积比过小说明尺寸差异大，不视为同一颗棋子
      final ratio = _areaRatio(a.area, b.area);
      if (ratio < minAreaRatio) continue;
      // 长宽比差异过大说明形状不同
      final aspectDiff = (a.aspect - b.aspect).abs();
      if (aspectDiff > 0.4) continue;
      // bbox 间距过大说明不相邻
      final gap = _bboxGap(a, b);
      if (gap >= 10.0) continue;
      // 综合评分：面积越接近、形状越像、间距越小，分数越高
      final score = ratio + 1 / (1 + aspectDiff) + 1 / (1 + gap);
      candidates.add(_Candidate(a, b, score));
    }
  }

  candidates.sort((x, y) => y.score.compareTo(x.score));

  // 只对分数最高的若干对做 OCR 校验，避免无谓开销
  final limit = math.min(8, candidates.length);
  for (var i = 0; i < limit; i++) {
    final c = candidates[i];
    final textA = await ocrValid(c.a);
    if (textA == null) continue;
    final textB = await ocrValid(c.b);
    if (textB == null) continue;
    return RegionPair(c.a, c.b, c.score);
  }
  return null;
}

class _Candidate {
  final RegionQuad a, b;
  final double score;

  _Candidate(this.a, this.b, this.score);
}

/// 两个区域的面积比，始终在 (0, 1] 之间；任一面为 0 时返回 0。
double _areaRatio(int a, int b) {
  if (a <= 0 || b <= 0) return 0;
  final mn = math.min(a, b);
  final mx = math.max(a, b);
  return mn / mx;
}

/// 两个 bbox 的最小间距：逐轴取区间空隙，再求欧氏距离。
double _bboxGap(RegionQuad a, RegionQuad b) {
  final dx = math.max(0, math.max(a.minX - b.maxX, b.minX - a.maxX));
  final dy = math.max(0, math.max(a.minY - b.maxY, b.minY - a.maxY));
  return math.sqrt(dx * dx + dy * dy);
}
