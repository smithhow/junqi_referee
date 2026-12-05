import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/color_blob_region.dart';
import 'package:junqi_referee/services/color_classifier.dart';

class _Truth {
  final String file;
  final List<String> bg;
  _Truth(this.file, this.bg);
}

List<_Truth> _loadCaps() {
  final f = File(r'D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv');
  if (!f.existsSync()) return const [];
  final out = <_Truth>[];
  for (final line in f.readAsLinesSync().skip(1)) {
    final i = line.indexOf(',');
    if (i < 0) continue;
    final parts = line.substring(i + 1).split(';');
    if (parts.length < 2) continue;
    final bg = <String>[];
    for (final p in parts) {
      final c = p.split('/');
      if (c.length == 3) bg.add(c[1]);
    }
    if (bg.length == 2) out.add(_Truth(line.substring(0, i), bg));
  }
  return out;
}

List<_Truth> _loadReal() {
  final f = File(
      r'D:\junqi_referee\junqi_refereeimages\real_20261102\truth.csv');
  if (!f.existsSync()) return const [];
  final out = <_Truth>[];
  for (final line in f.readAsLinesSync().skip(1)) {
    final c = line.split(',');
    if (c.length < 7) continue;
    out.add(_Truth(c[0], [c[2], c[5]]));
  }
  return out;
}

Future<(Uint8List, int, int)> _decode(String path) async {
  final bytes = await File(path).readAsBytes();
  final c0 = await ui.instantiateImageCodec(bytes);
  final f0 = await c0.getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  const target = 480;
  final k = target / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final frame = await (await ui.instantiateImageCodec(bytes,
          targetWidth: w, targetHeight: h))
      .getNextFrame();
  final bd =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h);
}

String _ringColor(
    Uint8List rgba, int w, int h, List<(double, double)> poly) {
  var cx = 0.0, cy = 0.0;
  for (final p in poly) {
    cx += p.$1;
    cy += p.$2;
  }
  cx /= poly.length;
  cy /= poly.length;
  final samples = <HSVColor>[];
  for (var i = 0; i < poly.length; i++) {
    final a = poly[i], b = poly[(i + 1) % poly.length];
    final len = math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) +
        (a.$2 - b.$2) * (a.$2 - b.$2));
    final steps = (len / 2).ceil().clamp(1, 1000);
    for (var s = 0; s <= steps; s++) {
      final t = s / steps;
      final x = a.$1 + (b.$1 - a.$1) * t;
      final y = a.$2 + (b.$2 - a.$2) * t;
      for (final f in const [0.06, 0.12]) {
        final px = (x + (cx - x) * f).round();
        final py = (y + (cy - y) * f).round();
        if (px < 0 || py < 0 || px >= w || py >= h) continue;
        final o = (py * w + px) * 4;
        samples.add(HSVColor.fromRgb(rgba[o], rgba[o + 1], rgba[o + 2]));
      }
    }
  }
  return ColorClassifier.classify(samples).winner.name;
}

void main() {
  test('ring color vs truth bg', () async {
    final sets = [
      ('CAP51', _loadCaps(), r'D:\junqi_referee\junqi_refereeimages'),
      ('REAL18', _loadReal(),
          r'D:\junqi_referee\junqi_refereeimages\real_20261102'),
    ];
    for (final (tag, truths, dir) in sets) {
      if (truths.isEmpty) continue;
      var twoPlus = 0, both = 0, colorMismatch = 0, regionFail = 0;
      final bad = <String>[];
      final expectedByColor = <String, int>{};
      final matchedByColor = <String, int>{};
      for (final t in truths) {
        final path = '$dir\\${t.file}';
        if (!File(path).existsSync()) continue;
        final (rgba, w, h) = await _decode(path);
        for (final wb in t.bg) {
          expectedByColor[wb] = (expectedByColor[wb] ?? 0) + 1;
        }
        final regions = colorBlobRegions(rgba, w, h);
        if (regions.length < 2) {
          regionFail++;
          continue;
        }
        twoPlus++;
        final got = <String>[
          for (final r in regions) _ringColor(rgba, w, h, r.minAreaRect),
        ];
        for (final wb in t.bg) {
          if (got.contains(wb)) {
            matchedByColor[wb] = (matchedByColor[wb] ?? 0) + 1;
          }
        }
        final want = [...t.bg]..sort();
        var matched = 0;
        final used = <int>{};
        for (final wb in want) {
          for (var i = 0; i < got.length; i++) {
            if (used.contains(i)) continue;
            if (got[i] == wb) {
              used.add(i);
              matched++;
              break;
            }
          }
        }
        if (matched == 2) {
          both++;
        } else {
          colorMismatch++;
          bad.add(t.file);
        }
      }
      // ignore: avoid_print
      print('RINGCOLOR $tag total=${truths.length} twoPlus=$twoPlus '
          'bothBg=$both colorMismatch=$colorMismatch regionFail=$regionFail');
      final perColor = expectedByColor.keys.toList()..sort();
      // ignore: avoid_print
      print('RINGCOLOR $tag perColor ${perColor.map((c) => '$c=${matchedByColor[c] ?? 0}/${expectedByColor[c]}').join(' ')}');
      if (bad.isNotEmpty) {
        // ignore: avoid_print
        print('RINGCOLOR $tag colorMismatchFiles=${bad.join(',')}');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 30)));
}




