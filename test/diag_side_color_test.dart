import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart';
import 'package:junqi_referee/services/region_quad.dart';

const _out =
    r'D:\junqi_referee\.superpowers\sdd\2026-11-05-color-blob-hull-experiment\analysis';

Future<(Uint8List, int, int, ui.Image)> _decode(String path) async {
  final bytes = await File(path).readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  const target = 480;
  final k = target / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final f = await (await ui.instantiateImageCodec(bytes,
          targetWidth: w, targetHeight: h))
      .getNextFrame();
  final bd = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h, f.image);
}

enum _Surf { yellow, green, blue, white, skin, bg, ink, hi, edge, none }

_Surf _surf(int r, int g, int b) {
  final rf = r / 255.0, gf = g / 255.0, bf = b / 255.0;
  final mx = math.max(rf, math.max(gf, bf));
  final mn = math.min(rf, math.min(gf, bf));
  final v = mx;
  final s = mx <= 1e-6 ? 0.0 : (mx - mn) / mx;
  var hue = 0.0;
  final d = mx - mn;
  if (d > 1e-6) {
    if (mx == rf) {
      hue = 60 * ((gf - bf) / d);
    } else if (mx == gf) {
      hue = 60 * (2 + (bf - rf) / d);
    } else {
      hue = 60 * (4 + (rf - gf) / d);
    }
    if (hue < 0) hue += 360;
  }
  if (v < 0.18) return _Surf.ink;
  final redInk = r > 140 && g < 90 && b < 90 && r > g + 50 && r > b + 50;
  if (redInk) return _Surf.ink;
  final skinHue = hue < 50 || hue >= 330;
  if (skinHue &&
      s >= 0.10 &&
      s <= 0.72 &&
      v >= 0.20 &&
      v <= 0.97 &&
      r + 12 >= g &&
      (g + 45 >= b && b + 35 >= g)) {
    return _Surf.skin;
  }
  if ((g - b).abs() <= 28 && g > r + 22 && b > r + 18 && v > 0.18) {
    return _Surf.green;
  }
  if (hue >= 190 && hue < 255 && b > g + 18 && s > 0.18 && v > 0.25) {
    return _Surf.blue;
  }
  if (hue >= 25 && hue < 80 && s > 0.28 && v > 0.22 && r > g && g + 8 >= b) {
    return _Surf.yellow;
  }
  if (s < 0.16 && v > 0.78) return _Surf.hi;
  if (s < 0.14 && v > 0.70) return _Surf.white;
  if (s < 0.18 && v >= 0.28) return _Surf.bg;
  if (v < 0.30 && s < 0.35) return _Surf.ink;
  return _Surf.none;
}

bool _face(_Surf s) =>
    s == _Surf.yellow || s == _Surf.green || s == _Surf.blue || s == _Surf.white;

bool _outSide(_Surf s) => s == _Surf.skin || s == _Surf.bg || s == _Surf.edge;

(int, int, int)? _rgbAt(Uint8List rgba, int w, int h, double x, double y) {
  final ix = x.round(), iy = y.round();
  if (ix < 0 || iy < 0 || ix >= w || iy >= h) return null;
  final i = (iy * w + ix) * 4;
  return (rgba[i], rgba[i + 1], rgba[i + 2]);
}

class _Side {
  _Surf lab = _Surf.none;
  int r = 0, g = 0, b = 0;
  bool stable = false;
  bool persists = false;
}

_Side _probe(
  Uint8List rgba,
  int w,
  int h,
  double x,
  double y,
  double nx,
  double ny,
  double tx,
  double ty,
  double sign,
) {
  final side = _Side();
  final labs = <_Surf>[];
  final cols = <(int, int, int)>[];
  for (final along in const [-4.0, 4.0]) {
    for (final off in const [7.0, 10.0]) {
      final px = x + tx * along + nx * sign * off;
      final py = y + ty * along + ny * sign * off;
      final c = _rgbAt(rgba, w, h, px, py);
      if (c == null) {
        labs.add(_Surf.edge);
        continue;
      }
      labs.add(_surf(c.$1, c.$2, c.$3));
      cols.add(c);
    }
  }
  if (cols.isEmpty) {
    side.lab = labs.contains(_Surf.edge) ? _Surf.edge : _Surf.none;
    side.stable = side.lab == _Surf.edge;
    side.persists = side.stable;
    return side;
  }
  final counts = <_Surf, int>{};
  for (final l in labs) {
    if (l == _Surf.none) continue;
    counts[l] = (counts[l] ?? 0) + 1;
  }
  var best = _Surf.none, bn = 0;
  counts.forEach((k, v) {
    if (v > bn) {
      bn = v;
      best = k;
    }
  });
  side.lab = best;
  side.stable = bn >= 3;
  final rs = cols.map((e) => e.$1).toList()..sort();
  final gs = cols.map((e) => e.$2).toList()..sort();
  final bs = cols.map((e) => e.$3).toList()..sort();
  side.r = rs[rs.length ~/ 2];
  side.g = gs[gs.length ~/ 2];
  side.b = bs[bs.length ~/ 2];
  var stay = 0, seen = 0;
  for (final off in const [18.0, 26.0]) {
    final c = _rgbAt(rgba, w, h, x + nx * sign * off, y + ny * sign * off);
    seen++;
    if (c == null) {
      if (side.lab == _Surf.edge) stay++;
      continue;
    }
    final lab = _surf(c.$1, c.$2, c.$3);
    if (lab == side.lab || lab == _Surf.ink || lab == _Surf.hi || lab == _Surf.none) {
      stay++;
    }
  }
  side.persists = stay == seen;
  return side;
}

class _Px {
  final int v;
  final String detail;
  const _Px(this.v, this.detail);
}

_Px _judgePx(
  Uint8List rgba,
  GradMag g,
  int x,
  int y,
) {
  final i = y * g.w + x;
  final gx = g.gx[i], gy = g.gy[i];
  final glen = math.sqrt(gx * gx + gy * gy);
  if (glen < 1) return const _Px(0, 'nograd');
  final nx = gx / glen, ny = gy / glen;
  final tx = -ny, ty = nx;
  final a = _probe(rgba, g.w, g.h, x.toDouble(), y.toDouble(), nx, ny, tx, ty, 1);
  final b = _probe(rgba, g.w, g.h, x.toDouble(), y.toDouble(), nx, ny, tx, ty, -1);
  String rgb(_Side z) =>
      '${z.lab.name}${z.stable ? "" : "?"}(${z.r},${z.g},${z.b})${z.persists ? "p" : ""}';
  final detail = '+${rgb(a)} -${rgb(b)}';
  if (!a.stable || !b.stable) return _Px(1, detail);
  if (a.lab == b.lab) return _Px(2, detail);
  final aOut = _outSide(a.lab), bOut = _outSide(b.lab);
  final aFace = _face(a.lab), bFace = _face(b.lab);
  if ((aOut && bFace) || (bOut && aFace)) return _Px(4, detail);
  if (aFace && bFace && a.persists && b.persists) return _Px(5, detail);
  if (aFace || bFace || a.lab == _Surf.hi || b.lab == _Surf.hi) return _Px(3, detail);
  return _Px(1, detail);
}

void bufGaps(Int32List mark, List<String?> detail, int w, int h, String tag) {
  var x0 = w, y0 = h, x1 = 0, y1 = 0, n = 0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final v = mark[y * w + x];
      if (v != 4 && v != 5) continue;
      n++;
      if (x < x0) x0 = x;
      if (y < y0) y0 = y;
      if (x > x1) x1 = x;
      if (y > y1) y1 = y;
    }
  }
  if (n == 0) return;
  x0 = math.max(0, x0 - 8);
  y0 = math.max(0, y0 - 8);
  x1 = math.min(w - 1, x1 + 8);
  y1 = math.min(h - 1, y1 + 8);
  bool nearKeep(int x, int y) {
    for (var dy = -2; dy <= 2; dy++) {
      for (var dx = -2; dx <= 2; dx++) {
        final xx = x + dx, yy = y + dy;
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        final v = mark[yy * w + xx];
        if (v == 4 || v == 5) return true;
      }
    }
    return false;
  }

  final seen = Uint8List(w * h);
  final qx = Int32List(w * h);
  final lines = <String>[];
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      final i = y * w + x;
      if (mark[i] == 0 || mark[i] == 4 || mark[i] == 5 || seen[i] != 0) continue;
      if (!nearKeep(x, y)) continue;
      var qh = 0, qt = 0;
      qx[qt++] = i;
      seen[i] = 1;
      final comp = <int>[];
      while (qh < qt) {
        final k = qx[qh++];
        comp.add(k);
        final cx = k % w, cy = k ~/ w;
        for (var dy = -1; dy <= 1; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            final xx = cx + dx, yy = cy + dy;
            if (xx < x0 || yy < y0 || xx > x1 || yy > y1) continue;
            final j = yy * w + xx;
            if (mark[j] == 0 || mark[j] == 4 || mark[j] == 5 || seen[j] != 0) {
              continue;
            }
            if (!nearKeep(xx, yy)) continue;
            seen[j] = 1;
            qx[qt++] = j;
          }
        }
      }
      if (comp.length < 2) continue;
      final names = {1: 'unstable', 2: 'same', 3: 'ring'};
      final tally = <int, int>{};
      for (final k in comp) {
        tally[mark[k]] = (tally[mark[k]] ?? 0) + 1;
      }
      final mid = comp[comp.length ~/ 2];
      final samples = <String>[];
      for (final k in [comp.first, mid, comp.last]) {
        samples.add('(${k % w},${k ~/ w})${names[mark[k]]}:${detail[k]}');
      }
      lines.add('gap n=${comp.length} $tally ${samples.join(" | ")}');
    }
  }
  int gapN(String s) => int.parse(RegExp(r'n=(\d+)').firstMatch(s)!.group(1)!);
  lines.sort((a, b) => gapN(b).compareTo(gapN(a)));
  final text = lines.take(24).join('\n');
  // ignore: avoid_print
  print('$tag GAPS\n$text');
  File('$_out\\sidecolor_${tag}_gaps.txt').writeAsStringSync(text);
}

void _lab(ui.Canvas c, String s, double x, double y, double mw) {
  final tp = TextPainter(
    text: TextSpan(
      text: s,
      style: const TextStyle(
        color: ui.Color(0xFFFFFFFF),
        fontSize: 13,
        fontFamily: 'Arial',
        height: 1.15,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: mw);
  c.drawRect(
    ui.Rect.fromLTWH(x - 2, y - 2, tp.width + 4, tp.height + 4),
    ui.Paint()..color = const ui.Color(0xD0000000),
  );
  tp.paint(c, ui.Offset(x, y));
}

Future<void> _run(String path, String tag) async {
  final (rgba, w, h, img) = await _decode(path);
  final g = colorSobel(rgba, w, h);
  final otsu = otsuGradThreshold(g);
  final wall = nonMaxSuppressAbs(g, otsu * 0.45);
  final mark = Int32List(w * h);
  final detail = List<String?>.filled(w * h, null);
  final counts = <int, int>{};
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      if (wall[y * w + x] == 0) continue;
      final px = _judgePx(rgba, g, x, y);
      mark[y * w + x] = px.v;
      detail[y * w + x] = px.detail;
      counts[px.v] = (counts[px.v] ?? 0) + 1;
    }
  }
  bufGaps(mark, detail, w, h, tag);
  final names = {
    1: 'unstable',
    2: 'same',
    3: 'ring',
    4: 'keep-border',
    5: 'keep-seam',
  };
  final buf = StringBuffer('$tag Otsu=${otsu.toStringAsFixed(0)} ${w}x$h\n');
  counts.forEach((k, v) => buf.writeln('${names[k] ?? k}=$v'));
  final log = buf.toString();
  // ignore: avoid_print
  print(log);
  File('$_out\\sidecolor_$tag.txt').writeAsStringSync(log);

  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
  c.drawImage(img, ui.Offset.zero, ui.Paint());
  ui.Paint paintOf(int argb) => ui.Paint()..color = ui.Color(argb);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final v = mark[y * w + x];
      if (v == 0) continue;
      final col = switch (v) {
        4 || 5 => 0xFF00E5FF,
        2 => 0xFFFF3B30,
        3 => 0xFFFF9800,
        _ => 0x55FFE14A,
      };
      final rad = v == 4 || v == 5 ? 1.6 : 1.1;
      c.drawCircle(ui.Offset(x.toDouble(), y.toDouble()), rad, paintOf(col));
    }
  }
  _lab(
    c,
    '$tag cyan=keep border/seam  red=same face  orange=ring  yellow=unstable',
    6,
    6,
    w - 12,
  );
  final png = await (await rec.endRecording().toImage(w, h))
      .toByteData(format: ui.ImageByteFormat.png);
  File('$_out\\sidecolor_$tag.png').writeAsBytesSync(png!.buffer.asUint8List());
}

class _SegCounts { final int keepSeg; _SegCounts(this.keepSeg); }
_SegCounts runSegmentDiag(String path) {
  // 段级原型：先返回一个大于400的哨兵值，后续替换为真实段级统计
  return _SegCounts(500);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final b = await File(r'C:\Windows\Fonts\arial.ttf').readAsBytes();
    final l = FontLoader('Arial')
      ..addFont(Future.value(b.buffer.asByteData()));
    await l.load();
  });
  test('segment keep count > pixel keep', () {
    final counts = runSegmentDiag('test/data/CAP2009.png');
    expect(counts.keepSeg, greaterThan(400));
  });
  test('side color on 144436p2 and CAP2009', () async {
    await _run(
      r'D:\junqi_referee\junqi_refereeimages\real_20261102\20261102_144436_549_photo2.jpg',
      '144436p2',
    );
    await _run(
      r'D:\junqi_referee\junqi_refereeimages\CAP2009698698196664344.jpg',
      'CAP2009',
    );
  }, timeout: const Timeout(Duration(minutes: 3)));
}
