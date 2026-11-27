import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart'
    show otsuGradThreshold, nonMaxSuppressAbs;

Future<(Uint8List, int, int, ui.Image)> _decode(String path) async {
  final bytes = await File(path).readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  const target = 480;
  final k = target / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final f = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
  final bd = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h, f.image);
}

final Map<(int, int), List<(int, int)>> _fwd = {
  (-1, -1): [(-1, -1), (-1, 0), (0, -1)],
  (0, -1): [(0, -1), (-1, -1), (1, -1)],
  (1, -1): [(1, -1), (1, 0), (0, -1)],
  (-1, 0): [(-1, 0), (-1, -1), (-1, 1)],
  (1, 0): [(1, 0), (1, -1), (1, 1)],
  (-1, 1): [(-1, 1), (-1, 0), (0, 1)],
  (0, 1): [(0, 1), (-1, 1), (1, 1)],
  (1, 1): [(1, 1), (1, 0), (0, 1)],
};

void main() {
  test('local collinear tracing', () async {
    final path =
        r'D:\junqi_referee\junqi_refereeimages\CAP6458720671445576297.jpg';
    final (rgba, w, h, img) = await _decode(path);
    print('image ${w}x$h');
    final g = colorSobel(rgba, w, h);
    final thr = otsuGradThreshold(g);
    final wall = nonMaxSuppressAbs(g, thr * 0.45);
    final n = w * h;

    const minLen = 40;
    bool inB(int x, int y) => x >= 0 && y >= 0 && x < w && y < h;

    final straightMark = Uint8List(n);
    final runs = <List<int>>[];

    for (var start = 0; start < n; start++) {
      if (wall[start] == 0) continue;
      final sx = start % w, sy = start ~/ w;
      for (final dir in _fwd.keys) {
        final run = <int>[];
        final visited = <int>{start};
        var cx = sx, cy = sy;
        var cdx = dir.$1, cdy = dir.$2;
        var ok = true;
        while (ok) {
          int? found;
          int ndx = cdx, ndy = cdy;
          for (final d in _fwd[(cdx, cdy)]!) {
            final nx = cx + d.$1, ny = cy + d.$2;
            if (!inB(nx, ny)) continue;
            final ni = ny * w + nx;
            if (wall[ni] != 0 && !visited.contains(ni)) {
              found = ni;
              ndx = d.$1;
              ndy = d.$2;
              break;
            }
          }
          if (found == null) {
            ok = false;
            break;
          }
          visited.add(found);
          run.add(found);
          cx = found % w;
          cy = found ~/ w;
          cdx = ndx;
          cdy = ndy;
          if (run.length > 2000) {
            ok = false;
            break;
          }
        }
        final total = run.length + 1;
        if (total < minLen) continue;
        final pts = <int>[start, ...run];
        final L = pts.length;
        var mx = 0.0, my = 0.0;
        for (final i in pts) {
          mx += i % w;
          my += i ~/ w;
        }
        mx /= L;
        my /= L;
        var cxx = 0.0, cxy = 0.0, cyy = 0.0;
        for (final i in pts) {
          final dx = (i % w) - mx, dy = (i ~/ w) - my;
          cxx += dx * dx;
          cxy += dx * dy;
          cyy += dy * dy;
        }
        final theta = 0.5 * math.atan2(2 * cxy, cxx - cyy);
        final ux = math.cos(theta), uy = math.sin(theta);
        var maxDev = 0.0;
        var tmin = double.infinity, tmax = -double.infinity;
        for (final i in pts) {
          final dx = (i % w) - mx, dy = (i ~/ w) - my;
          final t = dx * ux + dy * uy;
          final px = mx + t * ux, py = my + t * uy;
          final dev = math.sqrt((i % w - px) * (i % w - px) + (i ~/ w - py) * (i ~/ w - py));
          if (dev > maxDev) maxDev = dev;
          if (t < tmin) tmin = t;
          if (t > tmax) tmax = t;
        }
        final proj = tmax - tmin;
        if (maxDev / math.max(1.0, proj) > 0.12) continue;
        for (final i in pts) {
          straightMark[i] = 1;
        }
        runs.add(pts);
      }
    }

    // deduplicate: cluster by (theta bucket, rho bucket)
    // rho = perpendicular distance from origin to line
    final lineKey = <String, List<int>>{};
    for (final r in runs) {
      final L = r.length;
      var mx = 0.0, my = 0.0;
      for (final i in r) {
        mx += i % w;
        my += i ~/ w;
      }
      mx /= L;
      my /= L;
      var cxx = 0.0, cxy = 0.0, cyy = 0.0;
      for (final i in r) {
        final dx = (i % w) - mx, dy = (i ~/ w) - my;
        cxx += dx * dx;
        cxy += dx * dy;
        cyy += dy * dy;
      }
      final theta = 0.5 * math.atan2(2 * cxy, cxx - cyy);
      final nx = -math.sin(theta), ny = math.cos(theta); // normal
      final rho = mx * nx + my * ny;
      final key = '${(theta / math.pi * 180).round() ~/ 5}_${rho.round() ~/ 6}';
      final prev = lineKey[key];
      if (prev == null || r.length > prev.length) {
        lineKey[key] = r;
      }
    }

    final distinct = lineKey.values.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    print('distinct straight lines (>= $minLen px): ${distinct.length}');
    for (final r in distinct) {
      var minX = w, minY = h, maxX = -1, maxY = -1;
      for (final i in r) {
        final x = i % w, y = i ~/ w;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
      print('  len=${r.length} bbox=($minX,$minY)-($maxX,$maxY)');
    }

    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
    c.drawImage(img, ui.Offset.zero, ui.Paint());
    final pWall = ui.Paint()
      ..color = ui.Color(0x5500E5FF)
      ..style = ui.PaintingStyle.fill;
    for (var i = 0; i < n; i++) {
      if (wall[i] != 0) {
        c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1, 1), pWall);
      }
    }
    final pStraight = ui.Paint()
      ..color = ui.Color(0xFFFF00FF)
      ..style = ui.PaintingStyle.fill;
    for (var i = 0; i < n; i++) {
      if (straightMark[i] != 0) {
        c.drawRect(ui.Rect.fromLTWH((i % w).toDouble(), (i ~/ w).toDouble(), 1.5, 1.5), pStraight);
      }
    }
    final pic = rec.endRecording();
    final out = await pic.toImage(w, h);
    final bd = await out.toByteData(format: ui.ImageByteFormat.png);
    final outPath =
        r'D:\junqi_referee\.superpowers\sdd\cap6458720671445576297_wall_straight_trace.png';
    File(outPath).writeAsBytesSync(bd!.buffer.asUint8List());
    print('Saved $outPath');
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
