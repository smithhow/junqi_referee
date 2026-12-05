import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_hough_fit.dart';
import 'package:junqi_referee/services/region_quad.dart';

Future<(Uint8List,int,int)> _decode(String path) async {
  final bytes = await File(path).readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  const target = 480;
  final k = target / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final f = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
  final bd = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h);
}

void main(){
  test('CAP2009 fitEdgeRansacQuads', () async {
    final path = r'D:\junqi_referee\junqi_refereeimages\CAP2009698698196664344.jpg';
    final (rgba,w,h) = await _decode(path);
    final quads = fitEdgeRansacQuads(rgba,w,h,debug:true);
    print('quads=${quads.length}');
    expect(quads.length, equals(2));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
