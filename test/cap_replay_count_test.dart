import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_hough_fit.dart';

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
  test('CAP replay count', () async {
    final dir = Directory(r'D:\junqi_referee\junqi_refereeimages');
    final files = dir.listSync(recursive:true).whereType<File>().where((f)=>f.path.endsWith('.jpg') && f.path.contains('CAP') && !f.path.contains('_truth')).toList();
    files.sort((a,b)=>a.path.compareTo(b.path));
    final samples = files.take(51).toList();
    var ok=0, fail=0;
    final failed = <String>[];
    for(final f in samples){
      try{
        final (rgba,w,h) = await _decode(f.path);
        final quads = fitEdgeRansacQuads(rgba,w,h);
        if(quads.length==2) ok++; else {fail++; failed.add(f.path);}
      }catch(e){
        fail++;
        failed.add('${f.path} $e');
        print('ERR ${f.path} $e');
      }
    }
    print('CAP 51 replay: ok=$ok fail=$fail');
    print('Failed: ${failed.join('\n')}');
    expect(ok, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
