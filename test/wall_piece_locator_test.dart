import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/wall_piece_locator.dart';

Future<(Uint8List, int, int)> _decode(File f) async {
  final bytes = await f.readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  const target = 480;
  final k = target / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final fr = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
  final bd = await fr.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h);
}

Future<int> _run(List<File> files) async {
  var ok = 0;
  for (final f in files) {
    final (rgba, w, h) = await _decode(f);
    final boxes = WallPieceLocator.locate(rgba, w, h);
    if (boxes.length == 2) ok++;
    print('${f.uri.pathSegments.last}: n=${boxes.length}');
  }
  return ok;
}

void main() {
  test('wall_piece_locator dataset', () async {
    final root = Directory(r'D:\junqi_referee\junqi_refereeimages');
    final cap = root.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jpg') && f.path.contains('CAP')).toList()..sort((a, b) => a.path.compareTo(b.path));
    final caps = cap.take(51).toList();
    final real = root.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jpg') && f.path.contains('real_20261102') && f.uri.pathSegments.last.contains('photo')).toList()..sort((a, b) => a.path.compareTo(b.path));
    final capOk = await _run(caps);
    final realOk = await _run(real);
    print('=== CAP51 n=2: $capOk/${caps.length}');
    print('=== REAL18 n=2: $realOk/${real.length}');
    expect(capOk, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 40)));
}
