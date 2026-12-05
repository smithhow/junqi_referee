import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

class _S {
  double theta, rho, tmin, tmax;
  final List<int> pixels;
  _S(this.theta, this.rho, this.pixels, this.tmin, this.tmax);
  double get len => tmax - tmin;
}

void main() {
  test('side colors of long lines', () async {
    final dir = r'D:\junqi_referee\junqi_refereeimages';
    final bytes = await File('$dir\\CAP1252322357370569611.jpg').readAsBytes();
    final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
    final ow = f0.image.width, oh = f0.image.height;
    const target = 480;
    final k = target / (ow > oh ? ow : oh);
    final w = (ow * k).round(), h = (oh * k).round();
    final f = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
    final bd = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final rgba = bd!.buffer.asUint8List();
    final g = colorSobel(rgba, w, h);
    final thr = otsuGradThreshold(g);
    final n = w * h;
    final wall = nonMaxSuppressAbs(g, thr * 0.45);
    final nb8 = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)];
    bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
    const tl = 2.0;
    double maxDev(List<int> seg, int start, int cand) {
      final sx = start % w, sy = start ~/ w;
      final cx = cand % w, cy = cand ~/ w;
      final dx = (cx - sx).toDouble(), dy = (cy - sy).toDouble();
      final len = math.sqrt(dx * dx + dy * dy);
      if (len < 1e-6) return 0;
      final nx = -dy / len, ny = dx / len;
      var m = 0.0;
      for (final i in seg) { final x = i % w, y = i ~/ w; final d = ((x - sx) * nx + (y - sy) * ny).abs(); if (d > m) m = d; }
      return m;
    }
    final visited = Uint8List(n);
    final stk = <int>[];
    for (var i = 0; i < n; i++) { if (wall[i] != 0) stk.add(i); }
    final rawSegs = <List<int>>[];
    while (stk.isNotEmpty) {
      final start = stk.removeLast();
      if (visited[start] != 0) continue;
      final seg = <int>[start];
      visited[start] = 1;
      var cur = start;
      while (true) {
        final cx = cur % w, cy = cur ~/ w;
        final cands = <int>[];
        for (final nb in nb8) { final xx = cx + nb.$1, yy = cy + nb.$2; if (!inB(xx, yy)) continue; final kk = yy * w + xx; if (wall[kk] != 0 && visited[kk] == 0) cands.add(kk); }
        if (cands.isEmpty) break;
        int best = cands.first; double bestDev = 1e9;
        for (final c in cands) { final d = maxDev(seg, start, c); if (d < bestDev) { bestDev = d; best = c; } }
        if (bestDev > tl) { stk.add(best); break; }
        visited[best] = 1; seg.add(best); cur = best;
      }
      if (seg.length >= 8) rawSegs.add(seg);
    }
    final sides = <_S>[];
    for (final seg in rawSegs) {
      final L = seg.length;
      var mx = 0.0, my = 0.0;
      for (final i in seg) { mx += i % w; my += i ~/ w; }
      mx /= L; my /= L;
      var cxx = 0.0, cxy = 0.0, cyy = 0.0;
      for (final i in seg) { final dx = (i % w) - mx, dy = (i ~/ w) - my; cxx += dx * dx; cxy += dx * dy; cyy += dy * dy; }
      var theta = 0.5 * math.atan2(2 * cxy, cxx - cyy);
      while (theta >= math.pi / 2) theta -= math.pi;
      while (theta < -math.pi / 2) theta += math.pi;
      final thDeg = theta * 180 / math.pi;
      final ux = math.cos(theta), uy = math.sin(theta);
      final nx = -math.sin(theta), ny = math.cos(theta);
      final rho = mx * nx + my * ny;
      var tmin = double.infinity, tmax = -double.infinity;
      for (final i in seg) { final t = (i % w) * ux + (i ~/ w) * uy; if (t < tmin) tmin = t; if (t > tmax) tmax = t; }
      // endpoints
      sides.add(_S(thDeg, rho, List.of(seg), tmin, tmax));
    }
    var merged = true;
    while (merged) {
      merged = false;
      for (var i = 0; i < sides.length && !merged; i++) {
        for (var j = i + 1; j < sides.length; j++) {
          final a = sides[i], b = sides[j];
          var da = (a.theta - b.theta).abs(); if (da > 90) da = 180 - da;
          if (da > 7) continue;
          if ((a.rho - b.rho).abs() > 9) continue;
          final gap = math.max(0.0, math.max(a.tmin - b.tmax, b.tmin - a.tmax));
          if (gap > 15) continue;
          a.tmin = math.min(a.tmin, b.tmin); a.tmax = math.max(a.tmax, b.tmax);
          a.pixels.addAll(b.pixels); sides.removeAt(j); merged = true; break;
        }
      }
    }
    sides.sort((a, b) => b.len.compareTo(a.len));
    final top = sides.where((s) => s.len >= 35).take(14).toList();

    List<int> sideMedian(_S s, double off) {
      final th = s.theta * math.pi / 180;
      final ux = math.cos(th), uy = math.sin(th);
      final nx = -math.sin(th), ny = math.cos(th);
      // center of side = mean of pixels
      var mx = 0.0, my = 0.0;
      for (final i in s.pixels) { mx += i % w; my += i ~/ w; }
      mx /= s.pixels.length; my /= s.pixels.length;
      final rs = <int>[], gs = <int>[], bs = <int>[];
      for (final frac in [-0.35, 0.0, 0.35]) {
        final cx = mx + ux * s.len * frac + nx * off;
        final cy = my + uy * s.len * frac + ny * off;
        for (var e = -1; e <= 1; e++) {
          final xx = (cx + ux * e).round(), yy = (cy + uy * e).round();
          if (!inB(xx, yy)) continue;
          final idx = (yy * w + xx) * 4;
          rs.add(rgba[idx]); gs.add(rgba[idx + 1]); bs.add(rgba[idx + 2]);
        }
      }
      if (rs.isEmpty) return [0, 0, 0];
      rs.sort(); gs.sort(); bs.sort();
      return [rs[rs.length ~/ 2], gs[gs.length ~/ 2], bs[bs.length ~/ 2]];
    }

    print('CAP1252 long lines side colors (off +9 / -9):');
    for (var i = 0; i < top.length; i++) {
      final s = top[i];
      final a = sideMedian(s, 9);
      final b = sideMedian(s, -9);
      final diff = math.sqrt(math.pow(a[0] - b[0], 2) + math.pow(a[1] - b[1], 2) + math.pow(a[2] - b[2], 2)).toDouble();
      print('  #$i len=${s.len.toStringAsFixed(0)} ang=${s.theta.toStringAsFixed(1)}  +side=(${a[0]},${a[1]},${a[2]})  -side=(${b[0]},${b[1]},${b[2]})  diff=${diff.toStringAsFixed(0)}');
    }
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
