import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_hough_fit.dart';
import 'package:junqi_referee/services/edge_quad.dart' show colorSobel;
import 'package:junqi_referee/services/region_quad.dart' show otsuGradThreshold, nonMaxSuppressAbs;
import 'package:junqi_referee/services/side_color_segmenter.dart';

Future<(Uint8List,int,int,ui.Image)> _decode(String path) async {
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

Future<Uint8List> _drawDiag(ui.Image img, int w, int h, Uint8List rgba) async {
  final g = colorSobel(rgba,w,h);
  final thr = otsuGradThreshold(g);
  final wall = nonMaxSuppressAbs(g, thr * 0.45);
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec, ui.Rect.fromLTWH(0,0,w.toDouble(),h.toDouble()));
  c.drawImage(img, ui.Offset.zero, ui.Paint());
  final pWall = ui.Paint()..color = ui.Color(0x3300E5FF)..style = ui.PaintingStyle.fill;
  for(var y=0;y<h;y++){
    for(var x=0;x<w;x++){
      if(wall[y*w+x]!=0){
        c.drawRect(ui.Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1), pWall);
      }
    }
  }
  final n = w*h;
  final seen = List<bool>.filled(n,false);
  final pBox = ui.Paint()..color = ui.Color(0xFF00FF00)..style = ui.PaintingStyle.stroke..strokeWidth = 4;
  for(var y=0;y<h;y++){
    for(var x=0;x<w;x++){
      final i=y*w+x;
      if(wall[i]==0 || seen[i]) continue;
      int minX=x,maxX=x,minY=y,maxY=y;
      int area=0;
      final stack=[i];
      seen[i]=true;
      while(stack.isNotEmpty){
        final k=stack.removeLast();
        area++;
        final cx=k%w, cy=k~/w;
        if(cx<minX) minX=cx;
        if(cx>maxX) maxX=cx;
        if(cy<minY) minY=cy;
        if(cy>maxY) maxY=cy;
        for(var dy=-1;dy<=1;dy++){
          for(var dx=-1;dx<=1;dx++){
            if(dx==0 && dy==0) continue;
            final nx=cx+dx, ny=cy+dy;
            if(nx<0||ny<0||nx>=w||ny>=h) continue;
            final j=ny*w+nx;
            if(wall[j]!=0 && !seen[j]){
              seen[j]=true;
              stack.add(j);
            }
          }
        }
      }
      if(area>2000){
        c.drawRect(ui.Rect.fromLTWH(minX.toDouble(), minY.toDouble(), (maxX-minX+1).toDouble(), (maxY-minY+1).toDouble()), pBox);
      }
    }
  }
  final pic = rec.endRecording();
  final out = await pic.toImage(w,h);
  final bd = await out.toByteData(format: ui.ImageByteFormat.png);
  return bd!.buffer.asUint8List();
}

void main(){
  test('CAP fail diag', () async {
    final path = r'D:\junqi_referee\junqi_refereeimages\CAP4589112566665996278.jpg';
    final (rgba,w,h,img) = await _decode(path);
    final quads = fitEdgeRansacQuads(rgba,w,h);
    print('quads=${quads.length}');
    final png = await _drawDiag(img,w,h,rgba);
    final outPath = r'D:\junqi_referee\.superpowers\sdd\cap4589112566665996278_wall_lines_green.png';
    File(outPath).writeAsBytesSync(png);
    print('Saved $outPath, quads=${quads.length}');
    expect(true, true);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
