import 'dart:math' as math;
import 'dart:typed_data';

class GradMag {
  final Float32List mag, gx, gy;
  final int w, h;
  final double max;
  GradMag(this.mag, this.gx, this.gy, this.w, this.h, this.max);
}

GradMag colorSobel(Uint8List rgba, int w, int h) {
  final mag = Float32List(w * h);
  final gx = Float32List(w * h);
  final gy = Float32List(w * h);
  var m = 0.0;
  int px(int x, int y, int c) => rgba[(y * w + x) * 4 + c];
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      var best = 0.0, bgx = 0.0, bgy = 0.0;
      for (var c = 0; c < 3; c++) {
        final sx = (px(x + 1, y - 1, c) +
                2 * px(x + 1, y, c) +
                px(x + 1, y + 1, c)) -
            (px(x - 1, y - 1, c) +
                2 * px(x - 1, y, c) +
                px(x - 1, y + 1, c));
        final sy = (px(x - 1, y + 1, c) +
                2 * px(x, y + 1, c) +
                px(x + 1, y + 1, c)) -
            (px(x - 1, y - 1, c) +
                2 * px(x, y - 1, c) +
                px(x + 1, y - 1, c));
        final g = math.sqrt((sx * sx + sy * sy).toDouble());
        if (g > best) {
          best = g;
          bgx = sx.toDouble();
          bgy = sy.toDouble();
        }
      }
      final i = y * w + x;
      mag[i] = best;
      gx[i] = bgx;
      gy[i] = bgy;
      if (best > m) m = best;
    }
  }
  return GradMag(mag, gx, gy, w, h, m);
}

class EdgeChain {
  final List<int> px;
  EdgeChain(this.px);
}

List<EdgeChain> traceChains(Uint8List edge, int w, int h, {int minLen = 24}) {
  final visited = Uint8List(w * h);
  int deg(int i) {
    final x = i % w, y = i ~/ w;
    var d = 0;
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        if (dx == 0 && dy == 0) continue;
        final xx = x + dx, yy = y + dy;
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        if (edge[yy * w + xx] != 0) d++;
      }
    }
    return d;
  }

  final starts = <int>[];
  for (var i = 0; i < w * h; i++) {
    if (edge[i] != 0 && deg(i) <= 1) starts.add(i);
  }
  int pickNext(int cur, int prev, Uint8List vis) {
    final x = cur % w, y = cur ~/ w;
    final hx = prev < 0 ? 0 : x - prev % w;
    final hy = prev < 0 ? 0 : y - prev ~/ w;
    var best = -1;
    var bestCos = -2.0;
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        if (dx == 0 && dy == 0) continue;
        final xx = x + dx, yy = y + dy;
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        final n = yy * w + xx;
        if (edge[n] == 0 || vis[n] != 0) continue;
        if (prev < 0) return n;
        final cos = (hx * dx + hy * dy) /
            math.sqrt((dx * dx + dy * dy).toDouble());
        if (cos > bestCos) {
          bestCos = cos;
          best = n;
        }
      }
    }
    if (best < 0) return -1;
    // 仅剩反向折返时结束，避免链在分叉处原地回折
    if (bestCos < 0) return -1;
    return best;
  }

  final out = <EdgeChain>[];
  void walk(int start) {
    if (visited[start] != 0) return;
    final chain = <int>[start];
    visited[start] = 1;
    var cur = start;
    var prev = -1;
    while (true) {
      final n = pickNext(cur, prev, visited);
      if (n < 0) break;
      chain.add(n);
      visited[n] = 1;
      prev = cur;
      cur = n;
    }
    if (chain.length >= minLen) out.add(EdgeChain(chain));
  }

  for (final s in starts) {
    walk(s);
  }
  // 无端点闭合环：任取未访问边像素起链
  for (var i = 0; i < w * h; i++) {
    if (edge[i] != 0 && visited[i] == 0) walk(i);
  }
  return out;
}

Uint8List nonMaxSuppress(GradMag g, {double minFrac = 0.85}) {
  final w = g.w, h = g.h;
  final out = Uint8List(w * h);
  final thr = g.max * minFrac;
  if (thr <= 0) return out;
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      final m = g.mag[i];
      if (m < thr) continue;
      final ax = g.gx[i].abs(), ay = g.gy[i].abs();
      int nx, ny;
      if (ax >= ay * 2) {
        nx = 1;
        ny = 0;
      } else if (ay >= ax * 2) {
        nx = 0;
        ny = 1;
      } else {
        nx = g.gx[i] >= 0 ? 1 : -1;
        ny = g.gy[i] >= 0 ? 1 : -1;
      }
      final m1 = g.mag[(y - ny) * w + (x - nx)];
      final m2 = g.mag[(y + ny) * w + (x + nx)];
      if (m >= m1 && m > m2) out[i] = 1;
    }
  }
  return out;
}
