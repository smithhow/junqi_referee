import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/color_blob_region.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/pair_regions.dart';
import 'package:junqi_referee/services/region_quad.dart';

class _Truth {
  final String file;
  final List<(String rank, String bg, String text)> pieces;
  _Truth(this.file, this.pieces);
}

List<_Truth> _loadCaps() {
  final f = File(r'D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv');
  if (!f.existsSync()) return const [];
  final out = <_Truth>[];
  for (final line in f.readAsLinesSync().skip(1)) {
    if (line.trim().isEmpty) continue;
    final i = line.indexOf(',');
    if (i < 0) continue;
    final file = line.substring(0, i);
    final exp = line.substring(i + 1).split(';');
    if (exp.length < 2) continue;
    final ps = <(String, String, String)>[];
    for (final e in exp) {
      final p = e.split('/');
      if (p.length == 3) ps.add((p[0], p[1], p[2]));
    }
    if (ps.length == 2) out.add(_Truth(file, ps));
  }
  return out;
}

List<_Truth> _loadReal() {
  final f = File(
      r'D:\junqi_referee\junqi_refereeimages\real_20261102\truth.csv');
  if (!f.existsSync()) return const [];
  final out = <_Truth>[];
  for (final line in f.readAsLinesSync().skip(1)) {
    if (line.trim().isEmpty) continue;
    final c = line.split(',');
    if (c.length < 7) continue;
    out.add(_Truth(c[0], [
      (c[1], c[2], c[3]),
      (c[4], c[5], c[6]),
    ]));
  }
  return out;
}

Future<(Uint8List, int, int, double)> _decode(String path) async {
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
  return (bd!.buffer.asUint8List(), w, h, ow / w);
}

List<ui.Offset> _corners(List<(double, double)> q, double back) => [
      for (final p in q) ui.Offset(p.$1 * back, p.$2 * back),
    ];

Future<void> _run(
  List<_Truth> truths,
  String tag,
  String baseDir, {
  required bool recursive,
}) async {
  if (truths.isEmpty) return;
  final cd = ColorDetector();
  var regionOk = 0, colorOk = 0;
  final fails = <String>[];
  for (final t in truths) {
    final path = '$baseDir\\${t.file}';
    if (!File(path).existsSync()) continue;
    final (rgba, w, h, back) = await _decode(path);

    Future<(String, String)?> read(List<(double, double)> q) async {
      var x0 = q.first.$1, x1 = q.first.$1;
      var y0 = q.first.$2, y1 = q.first.$2;
      for (final p in q) {
        if (p.$1 < x0) x0 = p.$1;
        if (p.$1 > x1) x1 = p.$1;
        if (p.$2 < y0) y0 = p.$2;
        if (p.$2 > y1) y1 = p.$2;
      }
      final box = ui.Rect.fromLTRB(x0 * back, y0 * back, x1 * back, y1 * back);
      final a = await cd.analyzeColor(path, box,
          cornerPoints: _corners(q, back), trustedTightQuad: false);
      if (a.textColor.name == 'unknown' || a.bgColor.name == 'unknown') {
        return null;
      }
      return (a.bgColor.name, a.textColor.name);
    }

    Future<bool> checkPair(RegionPair? pair) async {
      if (pair == null) return false;
      final a = await read(pair.a.quad);
      final b = await read(pair.b.quad);
      if (a == null || b == null) return false;
      final got = [a, b]..sort((x, y) => '${x.$1}/${x.$2}'.compareTo('${y.$1}/${y.$2}'));
      final want = [
        for (final p in t.pieces) (p.$2, p.$3),
      ]..sort((x, y) => '${x.$1}/${x.$2}'.compareTo('${y.$1}/${y.$2}'));
      return got[0] == want[0] && got[1] == want[1];
    }

    // 主线 edgeRegions
    final edge = edgeRegions(rgba, w, h);
    final edgePair = await selectRegionPair(edge, (_) async => 'X');
    final edgeRegion = edgePair != null;
    final edgeColor = await checkPair(edgePair);

    // 色块分支
    final blob = colorBlobRegions(rgba, w, h);
    final blobQuads = <RegionQuad>[
      for (final r in blob)
        RegionQuad(r.minAreaRect, r.matchArea.round(), r.aspect, r.minX,
            r.minY, r.maxX, r.maxY),
    ];
    final blobPair = await selectRegionPair(blobQuads, (_) async => 'X',
        minAreaRatio: 1 / 2.5);
    final blobColor = await checkPair(blobPair);

    if (edgeRegion) regionOk++;
    if (edgeColor) colorOk++;
    if (!edgeColor) {
      fails.add('$tag/edge ${t.file}');
    }
    // ignore: avoid_print
    print('TRUTH $tag ${t.file} edgeRegion=$edgeRegion edgeColor=$edgeColor '
        'blobRegion=${blobPair != null} blobColor=$blobColor');
  }
  // ignore: avoid_print
  print('TRUTH $tag summary edgeRegion=$regionOk/${truths.length} '
      'edgeColor=$colorOk/${truths.length}');
  if (fails.isNotEmpty) {
    // ignore: avoid_print
    print('TRUTH $tag edgeColorFails=${fails.join('|')}');
  }
}

void main() {
  test('offline truth 51 CAP', () async {
    await _run(_loadCaps(), 'CAP51',
        r'D:\junqi_referee\junqi_refereeimages',
        recursive: false);
  }, timeout: const Timeout(Duration(minutes: 60)));

  test('offline truth 18 real', () async {
    await _run(_loadReal(), 'REAL18',
        r'D:\junqi_referee\junqi_refereeimages\real_20261102',
        recursive: true);
  }, timeout: const Timeout(Duration(minutes: 60)));
}



