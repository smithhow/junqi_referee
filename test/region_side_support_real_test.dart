import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/region_quad.dart';
import 'package:junqi_referee/services/region_side_support.dart';

Future<(int, int)> _run(Directory dir, String tag,
    {required bool recursive}) async {
  if (!dir.existsSync()) return (0, 0);
  final files = dir
      .listSync(recursive: recursive)
      .whereType<File>()
      .where((f) {
        final n = f.uri.pathSegments.last;
        return recursive
            ? n.toLowerCase().contains('_photo') &&
                n.toLowerCase().endsWith('.jpg')
            : n.startsWith('CAP') && n.toLowerCase().endsWith('.jpg');
      })
      .toList();
  var beforeTwo = 0, afterTwo = 0;
  for (final f in files) {
    final bytes = await f.readAsBytes();
    final c0 = await ui.instantiateImageCodec(bytes);
    final f0 = await c0.getNextFrame();
    final ow = f0.image.width, oh = f0.image.height;
    const target = 480;
    final k = target / (ow > oh ? ow : oh);
    final w = (ow * k).round(), h = (oh * k).round();
    final frame = await (await ui.instantiateImageCodec(bytes,
            targetWidth: w, targetHeight: h))
        .getNextFrame();
    final bd = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final rgba = bd!.buffer.asUint8List();
    final wall = strongEdgeWall(rgba, w, h);
    final before = edgeRegions(rgba, w, h);
    final after = filterBySideSupport(before, wall, w, h, minSides: 2);
    if (before.length >= 2) beforeTwo++;
    if (after.length >= 2) {
      afterTwo++;
    } else {
      // ignore: avoid_print
      print('$tag drop ${f.uri.pathSegments.last} '
          'before=${before.length} after=${after.length}');
    }
  }
  // ignore: avoid_print
  print('$tag total=${files.length} beforeTwoPlus=$beforeTwo '
      'afterTwoPlus=$afterTwo');
  return (beforeTwo, afterTwo);
}

void main() {
  test('side support over 51 CAP images', () async {
    final (b, a) = await _run(
        Directory(r'D:\junqi_referee\junqi_refereeimages'), 'SIDE51',
        recursive: false);
    expect(a, lessThanOrEqualTo(b));
  }, timeout: const Timeout(Duration(minutes: 30)));

  test('side support over real_20261102', () async {
    final (b, a) = await _run(
        Directory(r'D:\junqi_referee\junqi_refereeimages\real_20261102'),
        'SIDE18',
        recursive: true);
    expect(a, lessThanOrEqualTo(b));
  }, timeout: const Timeout(Duration(minutes: 30)));
}

