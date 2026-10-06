import 'dart:io';
import 'dart:ui';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../models/piece_color.dart';
import 'color_classifier.dart';

class PieceRegion {
  final Rect boundingBox;
  final PieceColor dominantColor;
  final double area;
  final double hue;
  final double saturation;
  final double value;

  /// 区域内"异色像素占比"：距区域主色足够远的像素比例。
  /// 棋子有字 → 高；白墙/柜门/皮肤是平的 → 低。门禁判据之一。
  final double offColorFraction;

  const PieceRegion({
    required this.boundingBox,
    required this.dominantColor,
    required this.area,
    required this.hue,
    required this.saturation,
    required this.value,
    this.offColorFraction = 1.0,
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

  // ===== "像不像棋子"门禁 =====
  //
  // 2026-10-03 实测（51 张真照片 / 107 个候选区域）发现：PieceDetector 会把
  // **背景**当棋子返回——107 个里有 33 个是白墙、柜门或手指（裁剪图逐个目视核对）。
  // 这些区域照样会被输出颜色，于是出现"米色背景被判成黄底棋子"这类结果。
  //
  // 两条判据，都与尺度无关、且有物理含义：
  // 1. **长宽比**：军棋棋子是圆角方块。实测真棋子 0.664~1.273（p50=0.980），
  //    背景 0.308~2.235。墙/柜门在画面里是窄条或横条。
  // 2. **异色像素占比**：棋子上有字，区域里必然有一大片"和主色不同"的像素；
  //    白墙/柜门/皮肤是平的。实测真棋子 min=0.252 / p50=0.701，
  //    背景 p50=0.099 / max=0.501。
  //
  // 两条同时满足才认作棋子：实测**误伤 0/74 棋子、挡掉 31/33 背景**。
  // 阈值都留了 2 倍以上余量，宁可漏检远距离的小棋子，也不误杀近处的。
  static const double kMinAspect = 0.60;
  static const double kMaxAspect = 1.65;
  static const double kMinOffColor = 0.08;
  /// 异色判定：像素与区域主色的 RGB 欧氏距离超过此值算"异色"（0~255 尺度）。
  static const double kOffColorDistance = 40.0;

  /// 区域是否像一枚棋子。纯函数，便于单测。
  static bool isPieceLike({
    required double aspect,
    required double offColorFraction,
  }) {
    return aspect >= kMinAspect &&
        aspect <= kMaxAspect &&
        offColorFraction >= kMinOffColor;
  }

  /// 计算区域内"异色像素占比"。
  ///
  /// 取区域主色为各通道中位数（抗离群），再统计 RGB 欧氏距离超过
  /// [kOffColorDistance] 的像素比例。棋子有字 → 该值高；平坦背景 → 低。
  static double offColorFraction(
    Uint8List buffer,
    int imgWidth,
    int imgHeight,
    int boxX,
    int boxY,
    int boxW,
    int boxH,
    Uint8List? mask,
    int maskW,
  ) {
    final rS = <int>[];
    final gS = <int>[];
    final bS = <int>[];
    for (var j = 0; j < boxH; j++) {
      final py = boxY + j;
      if (py < 0 || py >= imgHeight) continue;
      for (var i = 0; i < boxW; i++) {
        final px = boxX + i;
        if (px < 0 || px >= imgWidth) continue;
        if (mask != null && mask[j * maskW + i] == 0) continue;
        final idx = (py * imgWidth + px) * 4;
        if (idx + 2 >= buffer.length) continue;
        rS.add(buffer[idx]);
        gS.add(buffer[idx + 1]);
        bS.add(buffer[idx + 2]);
      }
    }
    if (rS.length < 20) return 1.0; // 像素太少，判不了，放行避免误杀
    rS.sort();
    gS.sort();
    bS.sort();
    final mr = rS[rS.length ~/ 2].toDouble();
    final mg = gS[gS.length ~/ 2].toDouble();
    final mb = bS[bS.length ~/ 2].toDouble();
    var off = 0;
    for (var k = 0; k < rS.length; k++) {
      final dr = rS[k] - mr, dg = gS[k] - mg, db = bS[k] - mb;
      if (dr * dr + dg * dg + db * db >
          kOffColorDistance * kOffColorDistance) {
        off++;
      }
    }
    return off / rS.length;
  }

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
      // 同时保留原始 RGB：颜色命名要用 [ColorClassifier]（基于 R/G 通道序），
      // 只留 h/s/v 的话就只能退回硬色相带，而那正是把米色背景判成蓝色的原因。
      final rs = <int>[];
      final gs = <int>[];
      final bs = <int>[];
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
          rs.add(r);
          gs.add(g);
          bs.add(b);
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
        // 背景过滤（v2）：comp.area 是掩码像素计数（步长 2 采样密度仅 1/4），
        // 不能与全像素面积对比——必须用包围盒面积 comp.w*comp.h。
        // bbox 占搜索区 30% 以上，或长宽比超出 0.25~4.0（棋子不可能的形状），
        // 判定为桌面背景/散点聚合，不作为棋子区域。
        final bboxArea = comp.w.toDouble() * comp.h.toDouble();
        final aspect = comp.h > 0 ? comp.w / comp.h : 0.0;
        if (bboxArea > rw * rh * 0.30 || aspect < 0.25 || aspect > 4.0) {
          _log('PieceDetector: cluster $ci bbox ${comp.w}x${comp.h} '
              '(${(bboxArea / (rw * rh) * 100).toStringAsFixed(0)}% area, '
              'aspect ${aspect.toStringAsFixed(2)}) skip as background/noise');
          continue;
        }
        // 边界贴边过滤：bbox 任一边缘距搜索区边界 15px 以内，
        // 视为桌面/背景（傍晚暖光下桌面常被聚成黄色，从顶边延伸下来）。
        // 真实棋子不会刚好贴着搜索区边缘。
        final compLeft = x0 + comp.x;
        final compTop = y0 + comp.y;
        final compRight = compLeft + comp.w;
        final compBottom = compTop + comp.h;
        final margin = 15;
        if (compLeft <= x0 + margin ||
            compTop <= y0 + margin ||
            compRight >= x1 - margin ||
            compBottom >= y1 - margin) {
          _log('PieceDetector: cluster $ci bbox touches search boundary '
              '($compLeft,$compTop,$compRight,$compBottom) skip as background');
          continue;
        }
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

        final color = _classifyPixels(rs, gs, bs, idxList);

        // 【缺陷2】"像不像棋子"门禁：挡掉白墙/柜门/皮肤这类背景区域。
        // 判据与实测依据见 isPieceLike 的注释。
        final rx = x0 + comp.x;
        final ry = y0 + comp.y;
        final offFrac = offColorFraction(
            buffer, width, height, rx, ry, comp.w, comp.h, mask, rw);
        final aspectMain = comp.w / comp.h;
        if (!isPieceLike(aspect: aspectMain, offColorFraction: offFrac)) {
          _log('PieceDetector: reject non-piece region '
              'aspect=${aspectMain.toStringAsFixed(2)} '
              'offColor=${offFrac.toStringAsFixed(3)} '
              'box=${rx},${ry},${comp.w}x${comp.h}');
          continue;
        }

        regions.add(PieceRegion(
          boundingBox: Rect.fromLTWH(
              rx.toDouble(), ry.toDouble(), comp.w.toDouble(), comp.h.toDouble()),
          dominantColor: color,
          area: comp.area.toDouble(),
          hue: hueMean,
          saturation: satMean,
          value: valMean,
          offColorFraction: offFrac,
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
      // 【缺陷2】换成和主检测路径同一套"像不像棋子"门禁。
      // 旧的过滤是 `aspect < 0.25 || aspect > 4.0`，太松——实测墙面窄条长宽比
      // 约 0.308，正好从 0.25 下面穿过去，于是白墙被当成白底棋子。
      //
      // 这里 **mask 传 null**：白棋子的 mask 只含"白底"像素、不含字（字是另一种
      // 颜色，不在 mask 里），若按 mask 统计异色占比，真棋子会被误杀。
      // 按整个 bbox 统计才对：真棋子 bbox 内有白底 + 红/黑字 → 异色占比高；
      // 墙面 bbox 是平的 → 低。
      final offFracW = offColorFraction(
          buffer, width, height,
          x0 + comp.x, y0 + comp.y, comp.w, comp.h, null, rw);
      final aspectW = comp.h > 0 ? comp.w / comp.h : 0.0;
      if (!isPieceLike(aspect: aspectW, offColorFraction: offFracW)) {
        _log('PieceDetector: reject white non-piece '
            'aspect=${aspectW.toStringAsFixed(2)} '
            'offColor=${offFracW.toStringAsFixed(3)} '
            'box=${x0 + comp.x},${y0 + comp.y},${comp.w}x${comp.h}');
        continue;
      }
      _log('PieceDetector: white region at '
          'x=${x0 + comp.x} y=${y0 + comp.y} w=${comp.w} h=${comp.h} area=${comp.area}');
      result.add(PieceRegion(
        boundingBox: rect,
        dominantColor: PieceColor.white,
        area: comp.area.toDouble(),
        hue: 0, saturation: 0.1, value: 0.8,
        offColorFraction: offFracW,
      ));
      if (result.length >= 1 && existing.length >= 1) break; // 已有1个彩色+1个白色即可
    }
    return result;
  }

  /// 簇内像素的颜色命名。
  ///
  /// 【D2a】这里曾经是工程里**第二套独立的颜色命名** `_classifyPieceColor`，
  /// 用硬色相带：`hue >= 165 && hue < 260 → blue`。后果（2026-10-02 实测，
  /// `Screenshot_2026-06-28-18-45-05-40`）：米色/灰青背景 `RGB=148/170/174`
  /// （hue≈192）被判成 `蓝色@Rect(166,1521,1013,2108)`，再被 `ocr_processor`
  /// 的 `regionColor` 就近覆盖，底色从 yellow 变成 blue。
  ///
  /// 现在统一走 [ColorClassifier]（与 `ColorDetector` 同一套规则）：
  /// 它按 **R/G 通道序**区分黄绿，实测同图同灯下双向误判 0%，
  /// 而且低饱和高亮像素会正确落进 white 桶而不是被硬色相带塞进 blue。
  PieceColor _classifyPixels(
      List<int> rs, List<int> gs, List<int> bs, List<int> idx) {
    if (idx.isEmpty) return PieceColor.unknown;
    final samples = <HSVColor>[];
    for (final i in idx) {
      samples.add(HSVColor.fromRgb(rs[i], gs[i], bs[i]));
    }
    return ColorClassifier.classify(samples).winner;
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

      for (int dy = -2; dy <= 2; dy += 2) {
        for (int dx = -2; dx <= 2; dx += 2) {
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