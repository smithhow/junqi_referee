import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/wall_piece_locator.dart';
import 'fixtures/fixture_paths.dart' as fp;

Future<(Uint8List, int, int)> _decode(File f) async {
  final bytes = await f.readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  const target = 480;
  final k = target / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final fr = await (await ui.instantiateImageCodec(bytes,
      targetWidth: w, targetHeight: h)).getNextFrame();
  final bd = await fr.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h);
}

Future<int> _run(List<File> files) async {
  var ok = 0;
  for (final f in files) {
    final (rgba, w, h) = await _decode(f);
    final boxes = WallPieceLocator.locate(rgba, w, h);
    if (boxes.length == 2) ok++;
    // ignore: avoid_print
    print('${f.uri.pathSegments.last}: n=${boxes.length}');
  }
  return ok;
}

void main() {
  test('wall_piece_locator 命中', () async {
    final full = Platform.environment['JUNQI_FULL_IMAGES'];
    final List<File> files;
    if (full != null && Directory(full).existsSync()) {
      files = Directory(full)
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.jpg'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
    } else {
      final dir = fp.fixturesRecognitionDir();
      files = Directory(dir)
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.jpg'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
    }
    expect(files.length, greaterThan(0));
    final ok = await _run(files);
    // ignore: avoid_print
    print('=== n=2: $ok/${files.length}');
    expect(ok, files.length, reason: '每张都应恰好定位出 2 枚');
  }, timeout: const Timeout(Duration(minutes: 40)));
}
