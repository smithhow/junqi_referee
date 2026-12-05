// 颜色色块 / 凸包对照实验（Task 1）�?
//
// 说明：本文件是实验分支的独立实现，不改动主线�?
// 其中 _convexHull / _minAreaRect / _d2 / _centroid / _pointInPoly 复制�?
// lib/services/region_quad.dart 的私有实现；_perimeter / _area /
// _simplifyClosed / _dp / _dpRec 为该实验补齐的几何辅助函数�?

import 'dart:math' as math;
import 'dart:typed_data';

/// 聚类质心合并阈值（RGB 欧氏距离）�?
const double _kMergeDist = 12.0;

/// k-means 最大迭代次数�?
const int _kMaxIter = 12;

/// 质心移动量（灰阶）小于该值时提前收敛�?
const double _kMoveEps = 1.5;

/// 配对时长边/短边各自允许的最小比值。
const double _kMinSideRatio = 0.8;

/// 两个 minRect 的最大允许重叠比（交集 / 较小矩形面积）。
const double _kMaxOverlapRatio = 0.25;

class BlobRegion {
  /// 4~6 顶点，工作坐标�?
  final List<(double, double)> polygon;

  /// 4 顶点，工作坐标�?
  final List<(double, double)> minAreaRect;

  /// 连通域像素数（用于调试/显示；不能直接当棋子面积做配对）�?
  final int area;

  /// 配对用的面积：正常块为多边形面积；出框块按可见边补全缺失角后估算�?
  final double matchArea;

  /// minAreaRect 长边/短边�?
  final double aspect;

  final int minX, minY, maxX, maxY;

  /// 该块所属的颜色聚类编号�?
  final int colorCluster;

  /// 环形色块：反光把面拆成外�?内部异簇。环形块�?minAreaRect 为边界，
  /// 周边环带取底色，内部反光/文字保留，最终由 OCR 验真�?
  final bool ring;

  BlobRegion(this.polygon, this.minAreaRect, this.area, this.matchArea,
      this.aspect, this.minX, this.minY, this.maxX, this.maxY, this.colorCluster,
      {this.ring = false});

  int get vertexCount => polygon.length;
}

/// 无预设颜色名的色块提取：k-means 颜色聚类 �?每簇连通域 �?凸包 �?近似四边形�?
///
/// 几何门槛之后做成对唯一性过滤（剔除手指/背景/孤立块）�?
/// 再按面积降序最多返�?[maxCandidates] 个候选�?
///
/// [applyPairFilter] �?false 时跳过成对唯一性过滤与候选数截断�?
/// 仅按面积降序返回所有通过几何门槛的块；默�?true 保持生产行为�?
List<BlobRegion> colorBlobRegions(
  Uint8List rgba,
  int w,
  int h, {
  // k=6 会把暗绿/黄/蓝和手/背景暗部并簇；实测 k=10 在 51+18 上
  // 蓝/白/黄/绿候选都明显提升（REAL18 全中），k=12 反而过分割。
  int k = 10,
  double minAreaFrac = 0.008,
  double maxAreaFrac = 0.20,
  double maxAspect = 2.6,
  double simplifyFrac = 0.04,
  double minQuadAreaRatio = 0.84,
  int maxCandidates = 5,
  bool applyPairFilter = true,
  double ringTrim = 0.0,
  double ringColorDist = 60,
}) {
  final n = w * h;
  if (n <= 0) return const [];

  final centroids = _initCentroids(rgba, n, math.max(1, k));
  if (centroids.isEmpty) return const [];
  _kmeans(rgba, n, centroids);

  final labels = _assignLabels(rgba, n, centroids);
  final remap = _mergeCentroids(centroids);

  // �?remap 归一化标签：同一连通分量统一取最小簇 id�?
  final clusterCount = centroids.length ~/ 3;
  for (var i = 0; i < n; i++) {
    labels[i] = remap[labels[i]];
  }

  final minArea = (n * minAreaFrac).round();
  final maxArea = (n * maxAreaFrac).round();
  final out = <BlobRegion>[];

  for (var c = 0; c < clusterCount; c++) {
    if (remap[c] != c) continue; // 仅处理合并后的代表簇
    final mask = Uint8List(n);
    var any = false;
    for (var i = 0; i < n; i++) {
      if (labels[i] == c) {
        mask[i] = 1;
        any = true;
      }
    }
    if (!any) continue;
    final closed = _close3x3(mask, w, h);
    out.addAll(_regionsForCluster(closed, rgba, w, h, c, minArea, maxArea,
        maxAspect, simplifyFrac, minQuadAreaRatio, ringTrim, ringColorDist));
  }

  // 对比实验�?raw 列表：跳过包含过滤、成对过滤与截断，仅按面积降序�?
  if (!applyPairFilter) {
    out.sort(_compareAreaDesc);
    return out;
  }

  // 包含过滤：质心落在更大候选多边形内的小块先剔除，
  // 与边缘路径的 contained-region removal 保持一致�?
  final candidates = _removeContained(out);

  // 成对唯一性：取“互相是对方最佳伙伴”的配对，避免假块抢走真块�?
  final pairs = _mutualBestPairs(candidates);
  pairs.sort((a, b) {
    final s = b.score.compareTo(a.score);
    if (s != 0) return s;
    // 分数相同时优先保留更大的那一对，保证截断结果稳定�?
    final am = math.max(a.a.matchArea, a.b.matchArea);
    final bm = math.max(b.a.matchArea, b.b.matchArea);
    return bm.compareTo(am);
  });

  if (maxCandidates <= 0) {
    final all = <BlobRegion>[];
    for (final p in pairs) {
      all.add(p.a);
      all.add(p.b);
    }
    all.sort(_compareAreaDesc);
    return all;
  }

  // 按整对截断：有效上限取偶数，保证不会拆散一对�?
  final cap = maxCandidates.isEven ? maxCandidates : maxCandidates - 1;
  if (cap <= 0) return const [];

  final kept = <BlobRegion>[];
  for (final p in pairs) {
    if (kept.length + 2 > cap) break;
    kept.add(p.a);
    kept.add(p.b);
  }
  kept.sort(_compareAreaDesc);
  return kept;
}

/// 一对互相最佳匹配的候选�?
typedef _BlobPair = ({BlobRegion a, BlobRegion b, double score});

/// 互相是对方最高分配偶的块对�?
List<_BlobPair> _mutualBestPairs(List<BlobRegion> all) {
  final n = all.length;
  final bestJ = List<int>.filled(n, -1);
  final bestScore = List<double>.filled(n, -1);
  for (var i = 0; i < n; i++) {
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final s = blobPairScore(all[i], all[j]);
      if (s != null && s > bestScore[i]) {
        bestScore[i] = s;
        bestJ[i] = j;
      }
    }
  }
  final out = <_BlobPair>[];
  for (var i = 0; i < n; i++) {
    final j = bestJ[i];
    if (j > i && bestJ[j] == i) {
      out.add((a: all[i], b: all[j], score: bestScore[i]));
    }
  }
  return out;
}

/// 配对分数：长边比 + 短边比 + 相邻；不满足硬条件返回 null。
///
/// 用两个 minRect 的长、短边分别比较，而不是面积/长宽比/顶点数：
/// 面积接近但一边明显更长的假块（如手指环）会被长边比直接排除。

double? blobPairScore(BlobRegion a, BlobRegion b) {
  if (!_isPartner(a, b)) return null;
  final (la, sa) = _longShortSides(a);
  final (lb, sb) = _longShortSides(b);
  final longRatio =
      math.max(la, lb) <= 0 ? 0.0 : math.min(la, lb) / math.max(la, lb);
  final shortRatio =
      math.max(sa, sb) <= 0 ? 0.0 : math.min(sa, sb) / math.max(sa, sb);
  final gap = _bboxGap(a, b);
  return longRatio + shortRatio + 1 / (1 + gap);
}

/// 稳定排序：面积降序，再按 minY、minX、colorCluster 升序�?
int _compareAreaDesc(BlobRegion a, BlobRegion b) {
  final c = b.matchArea.compareTo(a.matchArea);
  if (c != 0) return c;
  final y = a.minY.compareTo(b.minY);
  if (y != 0) return y;
  final x = a.minX.compareTo(b.minX);
  if (x != 0) return x;
  return a.colorCluster.compareTo(b.colorCluster);
}

/// 包含过滤：质心落在更大的候选多边形内则剔除（镜像边缘路径）�?
///
/// 仅用于成对过滤分支；raw 列表仍保留全部几何有效块�?
List<BlobRegion> _removeContained(List<BlobRegion> all) {
  final kept = <BlobRegion>[];
  for (final r in all) {
    final c = _centroid(r.polygon);
    final contained = all.any((o) =>
        !identical(o, r) &&
        // 环形块（背景/手的外圈）不能把真实实心棋子“包含”掉�?
        !o.ring &&
        o.matchArea > r.matchArea * 1.1 &&
        o.polygon.length >= 3 &&
        _pointInPoly(c, o.polygon));
    if (!contained) kept.add(r);
  }
  return kept;
}

/// 两个块外接矩形之间的最近距离；重叠时返�?0�?
double _bboxGap(BlobRegion a, BlobRegion b) {
  final dx = math.max(0, math.max(a.minX - b.maxX, b.minX - a.maxX));
  final dy = math.max(0, math.max(a.minY - b.maxY, b.minY - a.maxY));
  return math.sqrt(dx * dx + dy * dy);
}

/// 两个块是否满足配对硬条件：
/// 颜色簇不同、长边比/短边比 >= 0.8、bbox 间距 < 10、minRect 重叠 <= 25%。
bool _isPartner(BlobRegion a, BlobRegion b) {
  if (a.colorCluster == b.colorCluster) return false;
  final (la, sa) = _longShortSides(a);
  final (lb, sb) = _longShortSides(b);
  final longRatio =
      math.max(la, lb) <= 0 ? 0.0 : math.min(la, lb) / math.max(la, lb);
  final shortRatio =
      math.max(sa, sb) <= 0 ? 0.0 : math.min(sa, sb) / math.max(sa, sb);
  if (longRatio < _kMinSideRatio || shortRatio < _kMinSideRatio) return false;
  if (_bboxGap(a, b) >= 10) return false;
  if (_overlapRatio(a, b) > _kMaxOverlapRatio) return false;
  return true;
}

/// minRect 的长边和短边。
(double, double) _longShortSides(BlobRegion r) {
  final q = r.minAreaRect;
  if (q.length < 2) return (0, 0);
  final s0 = math.sqrt(_d2(q[0], q[1]));
  final s1 = math.sqrt(_d2(q[1], q[2 % q.length]));
  return s0 >= s1 ? (s0, s1) : (s1, s0);
}

/// 两个 minRect 的交集面积 / 较小 minRect 面积。
double _overlapRatio(BlobRegion a, BlobRegion b) {
  final aa = _area(a.minAreaRect);
  final ab = _area(b.minAreaRect);
  final mn = math.min(aa, ab);
  if (mn <= 0) return 0;
  return _polygonIntersectionArea(a.minAreaRect, b.minAreaRect) / mn;
}

/// 两个凸多边形的交集面积（Sutherland–Hodgman 裁剪）。
double _polygonIntersectionArea(
    List<(double, double)> subject, List<(double, double)> clip) {
  if (subject.length < 3 || clip.length < 3) return 0;
  var clipPoly = clip;
  if (_signedArea(clipPoly) < 0) clipPoly = clipPoly.reversed.toList();
  var output = <(double, double)>[...subject];
  for (var i = 0; i < clipPoly.length && output.isNotEmpty; i++) {
    final a = clipPoly[i];
    final b = clipPoly[(i + 1) % clipPoly.length];
    final input = output;
    output = [];
    var s = input.last;
    for (final e in input) {
      final sIn = _cross(a, b, s) >= -1e-9;
      final eIn = _cross(a, b, e) >= -1e-9;
      if (eIn) {
        if (!sIn) {
          final p = _segmentIntersection(s, e, a, b);
          if (p != null) output.add(p);
        }
        output.add(e);
      } else if (sIn) {
        final p = _segmentIntersection(s, e, a, b);
        if (p != null) output.add(p);
      }
      s = e;
    }
  }
  return _area(output);
}

double _signedArea(List<(double, double)> poly) {
  if (poly.length < 3) return 0;
  var a = 0.0;
  for (var i = 0; i < poly.length; i++) {
    final j = (i + 1) % poly.length;
    a += poly[i].$1 * poly[j].$2 - poly[j].$1 * poly[i].$2;
  }
  return a / 2;
}

double _cross((double, double) a, (double, double) b, (double, double) p) =>
    (b.$1 - a.$1) * (p.$2 - a.$2) - (b.$2 - a.$2) * (p.$1 - a.$1);

(double, double)? _segmentIntersection(
    (double, double) p1,
    (double, double) p2,
    (double, double) p3,
    (double, double) p4) {
  final dx1 = p2.$1 - p1.$1, dy1 = p2.$2 - p1.$2;
  final dx2 = p4.$1 - p3.$1, dy2 = p4.$2 - p3.$2;
  final den = dx1 * dy2 - dy1 * dx2;
  if (den.abs() < 1e-12) return null;
  final t = ((p3.$1 - p1.$1) * dy2 - (p3.$2 - p1.$2) * dx2) / den;
  return (p1.$1 + t * dx1, p1.$2 + t * dy1);
}

/// 确定�?k-means 初始化�?
///
/// 首个质心取全图像素中最接近均值颜色的像素；后续质心取“到已选质心最小距离�?
/// 最大的像素（farthest-point）；当最小距离为 0 时提前停止�?
List<double> _initCentroids(Uint8List rgba, int n, int k) {
  var mr = 0.0, mg = 0.0, mb = 0.0;
  for (var i = 0; i < n; i++) {
    final o = i * 4;
    mr += rgba[o];
    mg += rgba[o + 1];
    mb += rgba[o + 2];
  }
  mr /= n;
  mg /= n;
  mb /= n;

  var bestIdx = 0;
  var bestD = double.infinity;
  for (var i = 0; i < n; i++) {
    final o = i * 4;
    final dr = rgba[o] - mr;
    final dg = rgba[o + 1] - mg;
    final db = rgba[o + 2] - mb;
    final d = dr * dr + dg * dg + db * db;
    if (d < bestD) {
      bestD = d;
      bestIdx = i;
    }
  }

  final centroids = <double>[];
  final o0 = bestIdx * 4;
  centroids.addAll([
    rgba[o0].toDouble(),
    rgba[o0 + 1].toDouble(),
    rgba[o0 + 2].toDouble(),
  ]);

  final minD = Float64List(n)..fillRange(0, n, double.infinity);
  _updateMinDist(minD, rgba, n, centroids, 0);

  var m = 1;
  while (m < k) {
    var farIdx = -1;
    var farD = 0.0;
    for (var i = 0; i < n; i++) {
      if (minD[i] > farD) {
        farD = minD[i];
        farIdx = i;
      }
    }
    if (farIdx < 0 || farD <= 0) break; // 距离�?0：所有像素已被覆�?
    final o = farIdx * 4;
    centroids.addAll([
      rgba[o].toDouble(),
      rgba[o + 1].toDouble(),
      rgba[o + 2].toDouble(),
    ]);
    _updateMinDist(minD, rgba, n, centroids, m);
    m++;
  }
  return centroids;
}

/// 用第 [ci] 个质心更新每个像素到已选质心的最小平方距离�?
void _updateMinDist(
    Float64List minD, Uint8List rgba, int n, List<double> centroids, int ci) {
  final cr = centroids[ci * 3];
  final cg = centroids[ci * 3 + 1];
  final cb = centroids[ci * 3 + 2];
  for (var i = 0; i < n; i++) {
    final o = i * 4;
    final dr = rgba[o] - cr;
    final dg = rgba[o + 1] - cg;
    final db = rgba[o + 2] - cb;
    final d = dr * dr + dg * dg + db * db;
    if (d < minD[i]) minD[i] = d;
  }
}

/// 迭代重心更新，最�?[_kMaxIter] 次；质心移动 < [_kMoveEps] 灰阶提前停止�?
void _kmeans(Uint8List rgba, int n, List<double> centroids) {
  final m = centroids.length ~/ 3;
  final sumR = Float64List(m);
  final sumG = Float64List(m);
  final sumB = Float64List(m);
  final counts = Int32List(m);

  for (var iter = 0; iter < _kMaxIter; iter++) {
    sumR.fillRange(0, m, 0);
    sumG.fillRange(0, m, 0);
    sumB.fillRange(0, m, 0);
    counts.fillRange(0, m, 0);

    for (var i = 0; i < n; i++) {
      final o = i * 4;
      final r = rgba[o].toDouble();
      final g = rgba[o + 1].toDouble();
      final b = rgba[o + 2].toDouble();
      var best = 0;
      var bestD = double.infinity;
      for (var c = 0; c < m; c++) {
        final dr = r - centroids[c * 3];
        final dg = g - centroids[c * 3 + 1];
        final db = b - centroids[c * 3 + 2];
        final d = dr * dr + dg * dg + db * db;
        if (d < bestD) {
          bestD = d;
          best = c;
        }
      }
      sumR[best] += r;
      sumG[best] += g;
      sumB[best] += b;
      counts[best]++;
    }

    var maxMove = 0.0;
    for (var c = 0; c < m; c++) {
      if (counts[c] == 0) continue;
      final nr = sumR[c] / counts[c];
      final ng = sumG[c] / counts[c];
      final nb = sumB[c] / counts[c];
      final dr = nr - centroids[c * 3];
      final dg = ng - centroids[c * 3 + 1];
      final db = nb - centroids[c * 3 + 2];
      final mv = math.sqrt(dr * dr + dg * dg + db * db);
      if (mv > maxMove) maxMove = mv;
      centroids[c * 3] = nr;
      centroids[c * 3 + 1] = ng;
      centroids[c * 3 + 2] = nb;
    }
    if (maxMove < _kMoveEps) break;
  }
}

Uint8List _assignLabels(Uint8List rgba, int n, List<double> centroids) {
  final m = centroids.length ~/ 3;
  final labels = Uint8List(n);
  for (var i = 0; i < n; i++) {
    final o = i * 4;
    final r = rgba[o].toDouble();
    final g = rgba[o + 1].toDouble();
    final b = rgba[o + 2].toDouble();
    var best = 0;
    var bestD = double.infinity;
    for (var c = 0; c < m; c++) {
      final dr = r - centroids[c * 3];
      final dg = g - centroids[c * 3 + 1];
      final db = b - centroids[c * 3 + 2];
      final d = dr * dr + dg * dg + db * db;
      if (d < bestD) {
        bestD = d;
        best = c;
      }
    }
    labels[i] = best;
  }
  return labels;
}

/// 合并欧氏距离 < [_kMergeDist] 的质心；并查集求连通分量，标签取最小簇 id�?
List<int> _mergeCentroids(List<double> centroids) {
  final m = centroids.length ~/ 3;
  final parent = List<int>.generate(m, (i) => i);

  int find(int x) {
    var root = x;
    while (parent[root] != root) {
      root = parent[root];
    }
    while (parent[x] != x) {
      final next = parent[x];
      parent[x] = root;
      x = next;
    }
    return root;
  }

  void union(int a, int b) {
    final ra = find(a);
    final rb = find(b);
    if (ra == rb) return;
    // 代表始终取较�?id，保证合并后标签最小�?
    if (ra < rb) {
      parent[rb] = ra;
    } else {
      parent[ra] = rb;
    }
  }

  final limit = _kMergeDist * _kMergeDist;
  for (var i = 0; i < m; i++) {
    for (var j = i + 1; j < m; j++) {
      final dr = centroids[i * 3] - centroids[j * 3];
      final dg = centroids[i * 3 + 1] - centroids[j * 3 + 1];
      final db = centroids[i * 3 + 2] - centroids[j * 3 + 2];
      if (dr * dr + dg * dg + db * db < limit) {
        union(i, j);
      }
    }
  }

  return List<int>.generate(m, find);
}

/// 3×3 闭运算：先膨胀后腐蚀，画面边界外�?0 处理�?
Uint8List _close3x3(Uint8List src, int w, int h) {
  return _erode3(_dilate3(src, w, h), w, h);
}

Uint8List _dilate3(Uint8List src, int w, int h) {
  final dst = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var on = false;
      for (var dy = -1; dy <= 1 && !on; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
          if (src[yy * w + xx] != 0) {
            on = true;
            break;
          }
        }
      }
      dst[y * w + x] = on ? 1 : 0;
    }
  }
  return dst;
}

Uint8List _erode3(Uint8List src, int w, int h) {
  final dst = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var on = true;
      for (var dy = -1; dy <= 1 && on; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) {
            on = false;
            break;
          }
          if (src[yy * w + xx] == 0) {
            on = false;
            break;
          }
        }
      }
      dst[y * w + x] = on ? 1 : 0;
    }
  }
  return dst;
}

/// 对单簇闭运算后的 mask �?8 邻域连通域提取 + 几何门槛过滤�?
List<BlobRegion> _regionsForCluster(
  Uint8List closed,
  Uint8List rgba,
  int w,
  int h,
  int cluster,
  int minArea,
  int maxArea,
  double maxAspect,
  double simplifyFrac,
  double minQuadAreaRatio,
  double ringTrim,
  double ringColorDist,
) {
  final n = w * h;
  final visited = Uint8List(n);
  final queue = Int32List(n);
  final out = <BlobRegion>[];

  for (var start = 0; start < n; start++) {
    if (closed[start] == 0 || visited[start] != 0) continue;
    visited[start] = 1;
    var qh = 0, qt = 0;
    queue[qt++] = start;

    var compSize = 0;
    var tooBig = false;
    var touchBorder = false;
    var minX = w, minY = h, maxX = -1, maxY = -1;
    final boundary = <(double, double)>[];

    while (qh < qt) {
      final idx = queue[qh++];
      compSize++;
      final x = idx % w, y = idx ~/ w;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
      if (compSize > maxArea) tooBig = true;

      // 出框块的色块常因抗锯�?闭运算停在离边界 1~2px 处，这里放宽�?2px�?
      var isBoundary = (x <= 2 || y <= 2 || x >= w - 3 || y >= h - 3);
      if (isBoundary) touchBorder = true;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final xx = x + dx, yy = y + dy;
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) {
            isBoundary = true;
            touchBorder = true;
            continue;
          }
          final ni = yy * w + xx;
          if (closed[ni] == 0) {
            isBoundary = true;
          } else if (visited[ni] == 0) {
            visited[ni] = 1;
            queue[qt++] = ni;
          }
        }
      }
      if (isBoundary && !tooBig) {
        boundary.add((x.toDouble(), y.toDouble()));
      }
    }

    if (tooBig) continue;
    if (boundary.length < 4) continue;

    final hull = _convexHull(boundary);
    if (hull.length < 3) continue;

    final poly = _simplifyClosed(hull, simplifyFrac * _perimeter(hull));
    // 出框棋子被画面截断时，DP 可能只剩 3 个顶点；它仍可能是完整可读的棋子�?
    // 贴边块允�?3~6 顶点；画面内仍要�?4~6�?
    final minVertices = touchBorder ? 3 : 4;
    if (poly.length < minVertices || poly.length > 6) continue;

    final rect = _minAreaRect(hull);
    if (rect.length != 4) continue;
    final rectArea = _area(rect);
    if (rectArea <= 0) continue;
    // 出框块的可见面本来就不完整，DP/矩形比会很低；以红色 minRect 为准�?
    // 不再用这个比值删贴边块。画面内块仍保留近似四边形门槛�?
    final sides = <double>[
      for (var i = 0; i < 4; i++)
        math.sqrt(_d2(rect[i], rect[(i + 1) % 4])),
    ];
    final mn = sides.reduce(math.min);
    final mx = sides.reduce(math.max);
    if (mn <= 0) continue;
    final aspect = mx / mn;
    if (aspect > maxAspect) continue;

    // 环形色块：外圈像素数远小于外接矩形（中间是反�?文字的另一簇）�?
    // �?minRect 作为整颗棋子边界，不�?DP/矩形比，也不强求连续边；
    // 最终由 OCR 军衔 + 周边环带取色验真（手/阴影环没有文字会被淘汰）�?
    final fill = rectArea <= 0 ? 1.0 : compSize / rectArea;
    if (fill < 0.35 && compSize >= minArea) {
      // 先用“与环主色接近”过滤边界，去掉连到手指的颜色桥�?
      // 再沿矩形两轴 2% 分位内收，去掉剩余离群点�?
      final med = _medianBoundaryColor(rgba, w, boundary);
      final clean = <(double, double)>[
        for (final p in boundary)
          if (_colorDist(rgba, w, p, med) <= ringColorDist) p,
      ];
      final use = clean.length >= 6 ? clean : boundary;
      final baseRect = clean.length >= 6
          ? _minAreaRect(_convexHull(clean))
          : rect;
      final tq = ringTrim <= 0
          ? baseRect
          : _trimQuad(use, baseRect, ringTrim);
      final tArea = _area(tq);
      final rcen = _centroid(tq);
      if (rcen.$1 < 0.05 * w ||
          rcen.$1 > 0.95 * w ||
          rcen.$2 < 0.05 * h ||
          rcen.$2 > 0.95 * h) {
        continue;
      }
      if (tArea < minArea || tArea > maxArea) continue;
      final tsides = <double>[
        for (var i = 0; i < 4; i++)
          math.sqrt(_d2(tq[i], tq[(i + 1) % 4])),
      ];
      final tmn = tsides.reduce(math.min);
      final tmx = tsides.reduce(math.max);
      if (tmn <= 0 || tmx / tmn > maxAspect) continue;
      var tx0 = tq[0].$1, tx1 = tq[0].$1;
      var ty0 = tq[0].$2, ty1 = tq[0].$2;
      for (final p in tq) {
        if (p.$1 < tx0) tx0 = p.$1;
        if (p.$1 > tx1) tx1 = p.$1;
        if (p.$2 < ty0) ty0 = p.$2;
        if (p.$2 > ty1) ty1 = p.$2;
      }
      out.add(BlobRegion(tq, tq, compSize, tArea, tmx / tmn,
          tx0.round().clamp(0, w - 1), ty0.round().clamp(0, h - 1),
          tx1.round().clamp(0, w - 1), ty1.round().clamp(0, h - 1), cluster,
          ring: true));
      continue;
    }

    if (!touchBorder && _area(poly) / rectArea < minQuadAreaRatio) continue;

    final cen = _centroid(poly);
    if (cen.$1 < 0.05 * w ||
        cen.$1 > 0.95 * w ||
        cen.$2 < 0.05 * h ||
        cen.$2 > 0.95 * h) {
      continue;
    }

    final matchArea = _matchArea(poly, w, h, touchBorder);
    // 面积带也�?matchArea（与配对口径一致）；连通域像素数会被文�?高光压低�?
    if (matchArea < minArea || matchArea > maxArea) continue;
    out.add(BlobRegion(poly, rect, compSize, matchArea, aspect, minX, minY,
        maxX, maxY, cluster));
  }
  return out;
}

/// 边界像素的中�?RGB�?
(int, int, int) _medianBoundaryColor(
    Uint8List rgba, int w, List<(double, double)> pts) {
  final rs = <int>[], gs = <int>[], bs = <int>[];
  for (final p in pts) {
    final x = p.$1.round(), y = p.$2.round();
    if (x < 0 || y < 0 || x >= w) continue;
    final o = (y * w + x) * 4;
    if (o + 2 >= rgba.length) continue;
    rs.add(rgba[o]);
    gs.add(rgba[o + 1]);
    bs.add(rgba[o + 2]);
  }
  int med(List<int> v) {
    if (v.isEmpty) return 0;
    v.sort();
    return v[v.length ~/ 2];
  }

  return (med(rs), med(gs), med(bs));
}

/// 像素颜色与参考色的欧氏距离�?
double _colorDist(
    Uint8List rgba, int w, (double, double) p, (int, int, int) ref) {
  final x = p.$1.round(), y = p.$2.round();
  if (x < 0 || y < 0 || x >= w) return double.infinity;
  final o = (y * w + x) * 4;
  if (o + 2 >= rgba.length) return double.infinity;
  final dr = rgba[o] - ref.$1;
  final dg = rgba[o + 1] - ref.$2;
  final db = rgba[o + 2] - ref.$3;
  return math.sqrt((dr * dr + dg * dg + db * db).toDouble());
}

/// 沿矩形两轴按分位内收，丢掉离群边界像素（如连到手指的细桥）�?
List<(double, double)> _trimQuad(
    List<(double, double)> boundary,
    List<(double, double)> rect,
    double trim) {
  if (boundary.length < 8 || rect.length != 4) return rect;
  final c = _centroid(rect);
  var ux = rect[1].$1 - rect[0].$1;
  var uy = rect[1].$2 - rect[0].$2;
  final ul = math.sqrt(ux * ux + uy * uy);
  if (ul < 1e-6) return rect;
  ux /= ul;
  uy /= ul;
  final vx = -uy, vy = ux;
  final us = <double>[], vs = <double>[];
  for (final p in boundary) {
    final dx = p.$1 - c.$1, dy = p.$2 - c.$2;
    us.add(dx * ux + dy * uy);
    vs.add(dx * vx + dy * vy);
  }
  us.sort();
  vs.sort();
  final i0 = (us.length * trim).floor().clamp(0, us.length - 1).toInt();
  final i1 =
      (us.length * (1 - trim)).ceil().clamp(0, us.length - 1).toInt() - 1;
  if (i1 <= i0) return rect;
  final umin = us[i0], umax = us[i1];
  final vmin = vs[i0], vmax = vs[i1];
  if (umax - umin < 2 || vmax - vmin < 2) return rect;
  (double, double) pt(double u, double v) =>
      (c.$1 + u * ux + v * vx, c.$2 + u * uy + v * vy);
  return [pt(umin, vmin), pt(umax, vmin), pt(umax, vmax), pt(umin, vmax)];
}

/// 配对用面积�?
///
/// 普通块直接用多边形面积（不是连通域像素数：文字/高光/反光会把
/// 像素数显著压低，导致“看起来一样大”的两块面积比失真）�?
/// 出框块如果被画面截掉一个角，用可见边延长线补出缺失角，再加三角形面积�?
double _matchArea(
    List<(double, double)> poly, int w, int h, bool touchBorder) {
  final visible = _area(poly);
  if (!touchBorder || poly.length < 4) return visible;
  final completed = _completeMissingCorner(poly, w, h);
  return completed ?? visible;
}

/// 补全被画面截掉的角：找到唯一的“贴边”边，延长它两侧的棋子边�?
/// 交点即缺失角；返回可见多边形面积 + 缺失三角形面积�?
double? _completeMissingCorner(
    List<(double, double)> poly, int w, int h) {
  const tol = 2.5;
  final n = poly.length;
  bool onLeft((double, double) p) => p.$1 <= tol;
  bool onRight((double, double) p) => p.$1 >= w - 1 - tol;
  bool onTop((double, double) p) => p.$2 <= tol;
  bool onBottom((double, double) p) => p.$2 >= h - 1 - tol;

  var frameEdges = <int>[];
  for (var i = 0; i < n; i++) {
    final a = poly[i], b = poly[(i + 1) % n];
    if ((onLeft(a) && onLeft(b)) ||
        (onRight(a) && onRight(b)) ||
        (onTop(a) && onTop(b)) ||
        (onBottom(a) && onBottom(b))) {
      frameEdges.add(i);
    }
  }
  if (frameEdges.length != 1) return null; // 多边截断/完整贴边：不强行�?
  final k = frameEdges.first;
  final a = poly[k], b = poly[(k + 1) % n];
  final prev = poly[(k - 1 + n) % n];
  final next = poly[(k + 2) % n];
  final m = _lineIntersection(prev, a, b, next);
  if (m == null) return null;
  // 缺失角应在画面外；若在画面内，说明不是我们要补的截角�?
  if (m.$1 > tol && m.$1 < w - 1 - tol && m.$2 > tol && m.$2 < h - 1 - tol) {
    return null;
  }
  final tri = _area([a, b, m]);
  final visible = _area(poly);
  if (tri <= 0 || tri > visible * 1.5) return null;
  return visible + tri;
}

/// 两条直线 p1-p2 �?p3-p4 的交点；平行时返�?null�?
(double, double)? _lineIntersection(
    (double, double) p1,
    (double, double) p2,
    (double, double) p3,
    (double, double) p4) {
  final dx1 = p2.$1 - p1.$1, dy1 = p2.$2 - p1.$2;
  final dx2 = p4.$1 - p3.$1, dy2 = p4.$2 - p3.$2;
  final den = dx1 * dy2 - dy1 * dx2;
  if (den.abs() < 1e-9) return null;
  final t = ((p3.$1 - p1.$1) * dy2 - (p3.$2 - p1.$2) * dx2) / den;
  return (p1.$1 + t * dx1, p1.$2 + t * dy1);
}

// ---- 以下几何辅助函数复制/补齐�?region_quad.dart 的私有实�?----

List<(double, double)> _convexHull(List<(double, double)> pts) {
  final p = [...pts]
    ..sort((a, b) =>
        a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  if (p.length < 3) return p;
  double cross((double, double) o, (double, double) a, (double, double) b) =>
      (a.$1 - o.$1) * (b.$2 - o.$2) - (a.$2 - o.$2) * (b.$1 - o.$1);
  final lower = <(double, double)>[];
  for (final q in p) {
    while (lower.length >= 2 &&
        cross(lower[lower.length - 2], lower.last, q) <= 0) {
      lower.removeLast();
    }
    lower.add(q);
  }
  final upper = <(double, double)>[];
  for (final q in p.reversed) {
    while (upper.length >= 2 &&
        cross(upper[upper.length - 2], upper.last, q) <= 0) {
      upper.removeLast();
    }
    upper.add(q);
  }
  lower.removeLast();
  upper.removeLast();
  return [...lower, ...upper];
}

List<(double, double)> _minAreaRect(List<(double, double)> hull) {
  if (hull.length < 3) return hull;
  var bestArea = double.infinity;
  var best = <(double, double)>[];
  for (var i = 0; i < hull.length; i++) {
    final a = hull[i], b = hull[(i + 1) % hull.length];
    final ang = math.atan2(b.$2 - a.$2, b.$1 - a.$1);
    final ca = math.cos(ang), sa = math.sin(ang);
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (final p in hull) {
      final x = p.$1 * ca + p.$2 * sa;
      final y = -p.$1 * sa + p.$2 * ca;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
    final ar = (maxX - minX) * (maxY - minY);
    if (ar < bestArea) {
      bestArea = ar;
      (double, double) back(double x, double y) =>
          (x * ca - y * sa, x * sa + y * ca);
      best = [
        back(minX, minY),
        back(maxX, minY),
        back(maxX, maxY),
        back(minX, maxY),
      ];
    }
  }
  return best;
}

double _d2((double, double) a, (double, double) b) {
  final dx = a.$1 - b.$1, dy = a.$2 - b.$2;
  return dx * dx + dy * dy;
}

(double, double) _centroid(List<(double, double)> q) {
  var x = 0.0, y = 0.0;
  for (final p in q) {
    x += p.$1;
    y += p.$2;
  }
  return (x / q.length, y / q.length);
}

// �?region_quad 的私有几何辅助保持一致，用于包含过滤�?
bool _pointInPoly((double, double) p, List<(double, double)> poly) {
  var inside = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final xi = poly[i].$1, yi = poly[i].$2;
    final xj = poly[j].$1, yj = poly[j].$2;
    if (((yi > p.$2) != (yj > p.$2)) &&
        (p.$1 < (xj - xi) * (p.$2 - yi) / (yj - yi) + xi)) {
      inside = !inside;
    }
  }
  return inside;
}

/// 闭合多边形周长�?
double _perimeter(List<(double, double)> poly) {
  if (poly.length < 2) return 0;
  var sum = 0.0;
  for (var i = 0; i < poly.length; i++) {
    sum += math.sqrt(_d2(poly[i], poly[(i + 1) % poly.length]));
  }
  return sum;
}

/// 多边形面积（鞋带公式，取绝对值）�?
double _area(List<(double, double)> poly) {
  if (poly.length < 3) return 0;
  var a = 0.0;
  for (var i = 0; i < poly.length; i++) {
    final j = (i + 1) % poly.length;
    a += poly[i].$1 * poly[j].$2 - poly[j].$1 * poly[i].$2;
  }
  return a.abs() / 2;
}

/// 闭合多边�?Douglas–Peucker 简化�?
///
/// 先找相距最远的两点把环拆成两条链，分别 DP 后拼接�?
List<(double, double)> _simplifyClosed(
    List<(double, double)> pts, double eps) {
  final n = pts.length;
  if (n <= 3) return [...pts];

  var i0 = 0, i1 = 0;
  var best = -1.0;
  for (var i = 0; i < n; i++) {
    for (var j = i + 1; j < n; j++) {
      final d = _d2(pts[i], pts[j]);
      if (d > best) {
        best = d;
        i0 = i;
        i1 = j;
      }
    }
  }

  final chain1 = pts.sublist(i0, i1 + 1);
  final chain2 = <(double, double)>[
    ...pts.sublist(i1),
    ...pts.sublist(0, i0 + 1),
  ];
  final s1 = _dp(chain1, eps);
  final s2 = _dp(chain2, eps);

  final out = <(double, double)>[...s1];
  for (var i = 1; i < s2.length - 1; i++) {
    out.add(s2[i]);
  }
  return out;
}

List<(double, double)> _dp(List<(double, double)> pts, double eps) {
  final n = pts.length;
  if (n < 3) return [...pts];
  final keep = List<bool>.filled(n, false);
  keep[0] = true;
  keep[n - 1] = true;
  _dpRec(pts, 0, n - 1, eps, keep);
  final out = <(double, double)>[];
  for (var i = 0; i < n; i++) {
    if (keep[i]) out.add(pts[i]);
  }
  return out;
}

void _dpRec(List<(double, double)> pts, int first, int last, double eps,
    List<bool> keep) {
  if (last <= first + 1) return;
  final a = pts[first], b = pts[last];
  final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
  final len2 = dx * dx + dy * dy;

  var maxD = -1.0;
  var idx = -1;
  for (var i = first + 1; i < last; i++) {
    double d;
    if (len2 == 0) {
      d = math.sqrt(_d2(pts[i], a));
    } else {
      final cross = dx * (pts[i].$2 - a.$2) - dy * (pts[i].$1 - a.$1);
      d = cross.abs() / math.sqrt(len2);
    }
    if (d > maxD) {
      maxD = d;
      idx = i;
    }
  }
  if (maxD > eps && idx > first) {
    keep[idx] = true;
    _dpRec(pts, first, idx, eps, keep);
    _dpRec(pts, idx, last, eps, keep);
  }
}



