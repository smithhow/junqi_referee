import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

class _Seg {
  final List<int> pixels;
  _Seg(this.pixels);
  int get len => pixels.length;
}

class End {
  final int px, py;
  final double tx, ty; // outward unit
  final int segId;
  End(this.px, this.py, this.tx, this.ty, this.segId);
}

void main() {
  test('bridge mark CAP6458 0.6', () async {
    final path = r'D:\junqi_referee\junqi_refereeimages\CAP6458720671445576297.jpg';
    final bytes = await File(path).readAsBytes();
    final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
    final ow = f0.image.width, oh = f0.image.height;
    const target = 480;
    final k = target / (ow > oh ? ow : oh);
    final w = (ow * k).round(), h = (oh * k).round();
    final fr = await (await ui.instantiateImageCodec(bytes,
            targetWidth: w, targetHeight: h))
        .getNextFrame();
    final img = fr.image;
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final rgba = bd!.buffer.asUint8List();
    final n = w * h;

    const coef = 0.6;
    final g = colorSobel(rgba, w, h);
    final thr = otsuGradThreshold(g);
    final wall = nonMaxSuppressAbs(g, thr * coef);

    // growing_seg
    final nb8 = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)];
    bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;
    const tol = 2.0;
    double maxDev(List<int> seg, int start, int cand) {
      final sx = start % w, sy = start ~/ w;
      final cx = cand % w, cy = cand ~/ w;
      final dx = (cx - sx).toDouble(), dy = (cy - sy).toDouble();
      final len = math.sqrt(dx * dx + dy * dy);
      if (len < 1e-6) return 0;
      final nx = -dy / len, ny = dx / len;
      var m = 0.0;
      for (final i in seg) {
        final x = i % w, y = i ~/ w;
        final d = ((x - sx) * nx + (y - sy) * ny).abs();
        if (d > m) m = d;
      }
      return m;
    }
    final visited = Uint8List(n);
    final stk = <int>[];
    for (var i = 0; i < n; i++) {
      if (wall[i] != 0) stk.add(i);
    }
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
        for (final nb in nb8) {
          final xx = cx + nb.$1, yy = cy + nb.$2;
          if (!inB(xx, yy)) continue;
          final kk = yy * w + xx;
          if (wall[kk] != 0 && visited[kk] == 0) cands.add(kk);
        }
        if (cands.isEmpty) break;
        int best = cands.first;
        double bestDev = 1e9;
        for (final c in cands) {
          final d = maxDev(seg, start, c);
          if (d < bestDev) { bestDev = d; best = c; }
        }
        if (bestDev > tol) { stk.add(best); break; }
        visited[best] = 1;
        seg.add(best);
        cur = best;
      }
      if (seg.length >= 10) rawSegs.add(seg);
    }
    print('segments(>=10)=${rawSegs.length}');

    // endpoints + outward tangents
    final ends = <End>[];
    for (var si = 0; si < rawSegs.length; si++) {
      final s = rawSegs[si];
      final L = s.length;
      // first end (index 0): outward = lastPix - inwardPix
      int a0 = s[0], a1 = s[math.min(5, L - 1)];
      double dx0 = ((a0 % w) - (a1 % w)).toDouble(), dy0 = ((a0 ~/ w) - (a1 ~/ w)).toDouble();
      final l0 = math.sqrt(dx0 * dx0 + dy0 * dy0);
      if (l0 > 1e-6) ends.add(End(a0 % w, a0 ~/ w, dx0 / l0, dy0 / l0, si));
      int b0 = s[L - 1], b1 = s[math.max(L - 6, 0)];
      double dx1 = ((b0 % w) - (b1 % w)).toDouble(), dy1 = ((b0 ~/ w) - (b1 ~/ w)).toDouble();
      final l1 = math.sqrt(dx1 * dx1 + dy1 * dy1);
      if (l1 > 1e-6) ends.add(End(b0 % w, b0 ~/ w, dx1 / l1, dy1 / l1, si));
    }

    bool gapEmpty(int ax, int ay, int bx, int by) {
      // sample chord interior (skip 3px near each end); reject if a wall pixel sits there
      final dx = bx - ax, dy = by - ay;
      final L = math.sqrt((dx * dx + dy * dy).toDouble());
      if (L < 1e-6) return false;
      final steps = math.max(2, L.round());
      for (var i = 1; i < steps; i++) {
        final t = i / steps;
        final px = (ax + dx * t).round(), py = (ay + dy * t).round();
        if (!inB(px, py)) continue;
        if (wall[py * w + px] != 0) return false;
      }
      return true;
    }

    double dot(double ax, double ay, double bx, double by) => ax * bx + ay * by;

    final marks = <List<Object>>[]; // [mx,my,type,chordLen]
    for (var i = 0; i < ends.length; i++) {
      for (var j = i + 1; j < ends.length; j++) {
        final a = ends[i], b = ends[j];
        if (a.segId == b.segId) continue;
        final dx = (b.px - a.px).toDouble(), dy = (b.py - a.py).toDouble();
        final L = math.sqrt(dx * dx + dy * dy);
        if (L < 0.5 || L > 10) continue; // short gaps only
        final cx = dx / L, cy = dy / L; // chord dir a->b
        // A: collinear continuation: a.t points toward b, b.t points toward a, t opposite
        final aToward = dot(a.tx, a.ty, cx, cy); // ~ +1
        final bToward = dot(b.tx, b.ty, cx, cy); // ~ -1 (b.t points back to a)
        final tOpp = dot(a.tx, a.ty, b.tx, b.ty); // ~ -1 (antiparallel)
        final isA = aToward > 0.8 && bToward < -0.8 && tOpp < -0.8 && L <= 7;
        // B: corner: tangents ~perpendicular, short
        final tPerp = dot(a.tx, a.ty, b.tx, b.ty); // ~ 0
        final isB = tPerp.abs() < 0.35 && L <= 8;
        if (!(isA || isB)) continue;
        if (!gapEmpty(a.px, a.py, b.px, b.py)) continue;
        final mx = (a.px + b.px) / 2.0, my = (a.py + b.py) / 2.0;
        marks.add([mx, my, isA ? 'A' : 'B', L]);
      }
    }
    // dedupe marks by location
    final uniq = <List<Object>>[];
    for (final m in marks) {
      final mx = m[0] as double, my = m[1] as double;
      var dup = false;
      for (final u in uniq) {
        final ux = u[0] as double, uy = u[1] as double;
        if ((mx - ux).abs() < 4 && (my - uy).abs() < 4) { dup = true; break; }
      }
      if (!dup) uniq.add(m);
    }
    print('bridge marks=${uniq.length}');
    for (final m in uniq) {
      print('  ${m[2]} at (${(m[0] as double).toStringAsFixed(0)},${(m[1] as double).toStringAsFixed(0)}) chord=${(m[3] as double).toStringAsFixed(1)}');
    }

    // draw
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
    c.drawImage(img, ui.Offset.zero, ui.Paint());
    final pWall = ui.Paint()..color = ui.Color(0x5500E5FF)..style = ui.PaintingStyle.fill;
    for (var i = 0; i < n; i++) {
      if (wall[i] != 0) {
        c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1, 1), pWall);
      }
    }
    final pSeg = ui.Paint()..color = ui.Color(0x66FF00FF)..style = ui.PaintingStyle.fill;
    for (final s in rawSegs) {
      for (final i in s) {
        c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1.4, 1.4), pSeg);
      }
    }
    final pRed = ui.Paint()
      ..color = ui.Color(0xFFFF0000)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final m in uniq) {
      c.drawCircle(ui.Offset(m[0] as double, m[1] as double), 6, pRed);
    }
    final pic = rec.endRecording();
    final out = await pic.toImage(w, h);
    final obd = await out.toByteData(format: ui.ImageByteFormat.png);
    final outPath = r'D:\junqi_referee\.superpowers\sdd\cap6458_bridge_marks.png';
    File(outPath).writeAsBytesSync(obd!.buffer.asUint8List());
    print('Saved $outPath');
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
