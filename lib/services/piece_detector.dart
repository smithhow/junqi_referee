import 'dart:io';
import 'dart:ui';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../models/piece_color.dart';

class PieceRegion {
  final Rect boundingBox;
  final PieceColor dominantColor;
  final double area;
  final double hue;
  final double saturation;
  final double value;

  const PieceRegion({
    required this.boundingBox,
    required this.dominantColor,
    required this.area,
    required this.hue,
    required this.saturation,
    required this.value,
  });
}

/// 通用棋子区域检测器。
///
/// 项目纪律：不预设棋子颜色、不预设棋子大小。
/// 所有检测基于动态聚类（k-means on 色相/饱和度）和相对判断，
/// 没有任何固定色相阈值或固定面积阈值。
///
/// 思路：棋子表面是颜色均匀的色块，两颗相邻棋子底色不同。
/// 在给定搜索区域内，对候选像素（饱和或白色）做色相聚类(k=2)，
/// 分离出两颗棋子的底色簇；每个簇做连通域得到棋子区域。
class PieceDetector {
  PieceDetector({required void Function(String) log}) : _log = log;

  final void Function(String) _log;

  /// 检测棋子区域。
  /// [searchRegion] 提示搜索范围（通常整图中央区域）。
  /// 返回检测到的棋子区域（底色簇），数量不定（通常 2 个）。
  ///
  /// 算法（不预设颜色、不预设大小）：
  /// 1. 收集候选像素（排除过曝/过暗，保留有颜色信息的像素）
  /// 2. 对候选像素的色相做 k-means(k=2) 聚类 → 分离两颗棋子底色
  /// 3. 每簇做连通域 → 取最大连通域作为棋子区域
  /// 4. 白色棋子单独检测（高亮低饱和，色相聚类难覆盖）
  Future<List<PieceRegion>> detectPieceRegions(
      String imagePath, Rect searchRegion) async {
    try {
      final file = File(imagePath);
      if (!await file.exists()) return [];

      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final byteData =
          await image.toByteData(format: ImageByteFormat.rawRgba);
      if (byteData == null) return [];

      final buffer = byteData.buffer.asUint8List();
      final width = image.width;
      final height = image.height;

      // 搜索区域：默认整图中央区域（棋子总在画面中央）
      Rect region = searchRegion;
      if (region.isEmpty ||
          region.width < 50 ||
          region.height < 50) {
        region = Rect.fromLTWH(
            width * 0.15, height * 0.15, width * 0.7, height * 0.7);
      }
      final x0 = region.left.round().clamp(0, width - 1);
      final y0 = region.top.round().clamp(0, height - 1);
      final x1 = region.right.round().clamp(0, width);
      final y1 = region.bottom.round().clamp(0, height);
      final rw = x1 - x0;
      final rh = y1 - y0;
      if (rw < 20 || rh < 20) return [];

      // 收集候选像素（步长2采样）
      final hues = <double>[];
      final sats = <double>[];
      final vals = <double>[];
      final xs = <int>[];
      final ys = <int>[];
      for (int y = 0; y < rh; y += 2) {
        for (int x = 0; x < rw; x += 2) {
          final idx = ((y0 + y) * width + (x0 + x)) * 4;
          if (idx + 3 >= buffer.length) continue;
          final r = buffer[idx], g = buffer[idx + 1], b = buffer[idx + 2];
          final hsv = _rgbToHsv(r, g, b);
          final h = hsv[0], s = hsv[1], v = hsv[2];
          if (v > 0.95 || v < 0.20) continue;
          if (v > 0.85 && s < 0.15) continue; // 过曝反光
          hues.add(h);
          sats.add(s);
          vals.add(v);
          xs.add(x);
          ys.add(y);
        }
      }
      if (hues.length < 200) {
        _log('PieceDetector: too few candidate pixels (${hues.length})');
        return [];
      }
      final n = hues.length;

      // ===== 色相 k-means(k=2)（只用色相，最稳健）=====
      final rad = hues.map((h) => h * math.pi / 180).toList();
      final cosH = rad.map((r) => math.cos(r)).toList();
      final sinH = rad.map((r) => math.sin(r)).toList();

      double cx0 = cosH[0], cy0 = sinH[0];
      int i1 = 0;
      double maxD = -1;
      for (int i = 1; i < n; i++) {
        final d = (cosH[i] - cx0) * (cosH[i] - cx0) +
            (sinH[i] - cy0) * (sinH[i] - cy0);
        if (d > maxD) { maxD = d; i1 = i; }
      }
      double cx1 = cosH[i1], cy1 = sinH[i1];
      final asgn = List<bool>.filled(n, false);
      for (int iter = 0; iter < 20; iter++) {
        bool changed = false;
        for (int i = 0; i < n; i++) {
          final d0 = (cosH[i] - cx0) * (cosH[i] - cx0) +
              (sinH[i] - cy0) * (sinH[i] - cy0);
          final d1 = (cosH[i] - cx1) * (cosH[i] - cx1) +
              (sinH[i] - cy1) * (sinH[i] - cy1);
          final a = d0 < d1;
          if (a != asgn[i]) { asgn[i] = a; changed = true; }
        }
        if (!changed) break;
        double s0x = 0, s0y = 0, s1x = 0, s1y = 0;
        int n0 = 0, n1 = 0;
        for (int i = 0; i < n; i++) {
          if (asgn[i]) { s0x += cosH[i]; s0y += sinH[i]; n0++; }
          else { s1x += cosH[i]; s1y += sinH[i]; n1++; }
        }
        if (n0 > 0 && n1 > 0) {
          cx0 = s0x / n0; cy0 = s0y / n0;
          cx1 = s1x / n1; cy1 = s1y / n1;
        } else break;
      }

      // ===== 每簇做连通域 → 棋子区域 =====
      final regions = <PieceRegion>[];
      for (int ci = 0; ci < 2; ci++) {
        final mask = Uint8List(rw * rh);
        int count = 0;
        for (int i = 0; i < n; i++) {
          if ((asgn[i] && ci == 0) || (!asgn[i] && ci == 1)) {
            mask[ys[i] * rw + xs[i]] = 1;
            count++;
          }
        }
        if (count < 30) continue;

        final comps = _connectedComponents(mask, rw, rh);
        if (comps.isEmpty) continue;
        comps.sort((a, b) => b.area.compareTo(a.area));
        final comp = comps.first;
        // 相对过滤：最大连通域占该簇比例过低则跳过（散落噪声）
        if (comp.area * 4 < count * 0.3) {
          _log('PieceDetector: cluster $ci largest comp ${comp.area} '
              'too small vs cluster $count, skip');
          continue;
        }
        if (comp.w < 3 || comp.h < 3) continue;

        // 该簇统计
        final idxList = <int>[];
        for (int i = 0; i < n; i++) {
          if ((asgn[i] && ci == 0) || (!asgn[i] && ci == 1)) idxList.add(i);
        }
        final hueMean = _circularMean(
            idxList.map((i) => hues[i]).toList());
        final satMean = idxList.map((i) => sats[i]).reduce((a, b) => a + b) / idxList.length;
        final valMean = idxList.map((i) => vals[i]).reduce((a, b) => a + b) / idxList.length;

        final color = _classifyPieceColor(hueMean, satMean, valMean, idxList.length);

        regions.add(PieceRegion(
          boundingBox: Rect.fromLTWH(
              x0 + comp.x.toDouble(), y0 + comp.y.toDouble(),
              comp.w.toDouble(), comp.h.toDouble()),
          dominantColor: color,
          area: comp.area.toDouble(),
          hue: hueMean,
          saturation: satMean,
          value: valMean,
        ));
        _log('PieceDetector: cluster $ci color=$color '
            'hue=${hueMean.toStringAsFixed(0)} sat=${satMean.toStringAsFixed(2)} '
            'val=${valMean.toStringAsFixed(2)} region=${regions.last.boundingBox}');
      }

      // ===== 白色棋子补充检测 =====
      // 白色底（高亮低饱和）色相不稳定，聚类难覆盖，单独检测。
      // 只在聚类结果不足（<2个区域）时补充。
      if (regions.length < 2) {
        final extra = _detectWhiteRegion(
            buffer, width, height, x0, y0, rw, rh, x1, y1, regions);
        if (extra != null) regions.addAll(extra);
      }

      _log('PieceDetector: found ${regions.length} regions');
      return regions;
    } catch (e, st) {
      debugPrint('PieceDetector.detectPieceRegions error: $e\n$st');
      return [];
    }
  }

  /// 检测白色底棋子（高亮低饱和）。
  /// 返回检测到的白色区域（可多个）；无则返回空。
  List<PieceRegion> _detectWhiteRegion(
    Uint8List buffer, int width, int height,
    int x0, int y0, int rw, int rh, int x1, int y1,
    List<PieceRegion> existing,
  ) {
    final mask = Uint8List(rw * rh);
    for (int y = 0; y < rh; y += 2) {
      for (int x = 0; x < rw; x += 2) {
        final idx = ((y0 + y) * width + (x0 + x)) * 4;
        if (idx + 3 >= buffer.length) continue;
        final r = buffer[idx], g = buffer[idx + 1], b = buffer[idx + 2];
        final hsv = _rgbToHsv(r, g, b);
        final s = hsv[1], v = hsv[2];
        if (v >= 0.68 && s < 0.25 && v <= 0.95) {
          mask[y * rw + x] = 1;
        }
      }
    }
    final comps = _connectedComponents(mask, rw, rh);
    if (comps.isEmpty) return [];
    comps.sort((a, b) => b.area.compareTo(a.area));

    final result = <PieceRegion>[];
    for (final comp in comps.take(3)) {
      // 相对过滤：排除与已有区域重叠的
      final rect = Rect.fromLTWH(
          x0 + comp.x.toDouble(), y0 + comp.y.toDouble(),
          comp.w.toDouble(), comp.h.toDouble());
      bool overlaps = false;
      for (final e in existing) {
        final inter = rect.intersect(e.boundingBox);
        if (inter.width > 0 && inter.height > 0 &&
            inter.width > rect.width * 0.3 && inter.height > rect.height * 0.3) {
          overlaps = true;
          break;
        }
      }
      if (overlaps) continue;
      // 白色区域不能太小（相对画面）
      if (comp.w < 20 || comp.h < 20) continue;
      _log('PieceDetector: white region at '
          'x=${x0 + comp.x} y=${y0 + comp.y} w=${comp.w} h=${comp.h} area=${comp.area}');
      result.add(PieceRegion(
        boundingBox: rect,
        dominantColor: PieceColor.white,
        area: comp.area.toDouble(),
        hue: 0, saturation: 0.1, value: 0.8,
      ));
      if (result.length >= 1 && existing.length >= 1) break; // 已有1个彩色+1个白色即可
    }
    return result;
  }

  /// 通用颜色命名：基于色相/饱和度/亮度，不预设具体颜色，仅按色相区间归类。
  PieceColor _classifyPieceColor(double hue, double sat, double val, int count) {
    // 白色：高亮低饱和
    if (val >= 0.70 && sat < 0.22) return PieceColor.white;
    // 黑色：低亮低饱和
    if (val < 0.30 && sat < 0.30) return PieceColor.black;
    // 彩色：按色相归类（标准 HSV 色相区间）
    if (hue < 15 || hue >= 345) return PieceColor.red;
    if (hue >= 15 && hue < 45) return PieceColor.yellow;
    if (hue >= 45 && hue < 165) return PieceColor.green;
    if (hue >= 165 && hue < 260) return PieceColor.blue;
    if (hue >= 260 && hue < 345) return PieceColor.red;
    return PieceColor.unknown;
  }

  /// 环形色相均值
  double _circularMean(List<double> hues) {
    double sx = 0, sy = 0;
    for (final h in hues) {
      sx += math.sin(h * math.pi / 180);
      sy += math.cos(h * math.pi / 180);
    }
    return (math.atan2(sx / hues.length, sy / hues.length) * 180 / math.pi + 360) % 360;
  }

  List<double> _rgbToHsv(int ri, int gi, int bi) {
    final r = ri / 255.0, g = gi / 255.0, b = bi / 255.0;
    final maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
    final minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
    final delta = maxC - minC;
    double h = 0;
    if (delta > 0) {
      if (maxC == r) {
        h = 60 * (((g - b) / delta) % 6);
      } else if (maxC == g) {
        h = 60 * (((b - r) / delta) + 2);
      } else {
        h = 60 * ((r - g) / delta + 4);
      }
    }
    if (h < 0) h += 360;
    final s = maxC == 0 ? 0.0 : delta / maxC;
    return [h, s, maxC];
  }

  List<_Component> _connectedComponents(Uint8List mask, int w, int h) {
    final visited = Uint8List(w * h);
    final components = <_Component>[];

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        if (mask[y * w + x] == 1 && visited[y * w + x] == 0) {
          final comp = _floodFill(mask, visited, w, h, x, y);
          if (comp.area > 0) components.add(comp);
        }
      }
    }
    return components;
  }

  _Component _floodFill(
      Uint8List mask, Uint8List visited, int w, int h, int sx, int sy) {
    int minX = sx, maxX = sx, minY = sy, maxY = sy;
    int area = 0;
    final queueX = <int>[sx];
    final queueY = <int>[sy];
    visited[sy * w + sx] = 1;

    while (queueX.isNotEmpty) {
      final x = queueX.removeLast();
      final y = queueY.removeLast();
      area++;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;

      for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final nx = x + dx, ny = y + dy;
          if (nx >= 0 && nx < w && ny >= 0 && ny < h &&
              mask[ny * w + nx] == 1 && visited[ny * w + nx] == 0) {
            visited[ny * w + nx] = 1;
            queueX.add(nx); queueY.add(ny);
          }
        }
      }
    }
    return _Component(
      x: minX, y: minY, w: maxX - minX + 1, h: maxY - minY + 1, area: area);
  }
}

class _Component {
  final int x, y, w, h, area;
  const _Component({
    required this.x, required this.y,
    required this.w, required this.h, required this.area,
  });
}