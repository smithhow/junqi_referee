import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/region_quad.dart';
import 'package:junqi_referee/services/pair_regions.dart';

void main() {
  test('restore geometry check', () async {
    final dir = Directory(r'D:\junqi_referee\junqi_refereeimages');
    final files = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.jpg') && f.path.contains('CAP'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final samples = files.take(51).toList();
    var n2 = 0, paired = 0;
    final noPair = <String>[];
    for (final f in samples) {
      final bytes = await f.readAsBytes();
      final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
      final ow = f0.image.width, oh = f0.image.height;
      const target = 480;
      final k = target / (ow > oh ? ow : oh);
      final w = (ow * k).round(), h = (oh * k).round();
      final fr = await (await ui.instantiateImageCodec(bytes,
              targetWidth: w, targetHeight: h))
          .getNextFrame();
      final bd = await fr.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rgba = bd!.buffer.asUint8List();
      final regions = edgeRegions(rgba, w, h);
      if (regions.length >= 2) n2++;
      final pair = await selectRegionPair(regions, (r) async => 'X');
      if (pair != null) {
        paired++;
      } else {
        noPair.add('${f.uri.pathSegments.last}(regions=${regions.length})');
      }
    }
    print('CAP51 geometry: >=2regions=$n2  paired=$paired');
    print('no-pair: ${noPair.join(", ")}');
    expect(paired, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 15)));
}
