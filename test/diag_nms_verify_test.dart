import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_grid_fit.dart';
import 'package:junqi_referee/services/edge_quad.dart';
import 'package:junqi_referee/services/region_quad.dart';

const out=r'D:\junqi_referee\.superpowers\sdd\2026-11-05-color-blob-hull-experiment\analysis';
Future<(Uint8List,int,int)> decW(Uint8List b) async {final c0=await ui.instantiateImageCodec(b);final f0=await c0.getNextFrame();final ow=f0.image.width,oh=f0.image.height;const t=480;final k=t/(ow>oh?ow:oh);final w=(ow*k).round(),h=(oh*k).round();final f=await (await ui.instantiateImageCodec(b,targetWidth:w,targetHeight:h)).getNextFrame();final bd=await f.image.toByteData(format:ui.ImageByteFormat.rawRgba);return (bd!.buffer.asUint8List(),w,h);}
Future<ui.Image> decO(Uint8List b) async => (await (await ui.instantiateImageCodec(b)).getNextFrame()).image;
void lab(ui.Canvas c,String s,double x,double y,double mw,{double size=20,ui.Color col=const ui.Color(0xFFFFFFFF)}){final tp=TextPainter(text:TextSpan(text:s,style:TextStyle(color:col,fontSize:size,fontFamily:'Arial',height:1.15)),textDirection:TextDirection.ltr)..layout(maxWidth:mw);c.drawRect(ui.Rect.fromLTWH(x-2,y-2,tp.width+4,tp.height+4),ui.Paint()..color=const ui.Color(0xD0000000));tp.paint(c,ui.Offset(x,y));}
ui.Path path(List<(double,double)> q,double bx,double by){final p=ui.Path();p.moveTo(q.first.$1*bx,q.first.$2*by);for(var i=1;i<q.length;i++)p.lineTo(q[i].$1*bx,q[i].$2*by);p.close();return p;}
void main(){
 setUpAll(()async{final b=await File(r'C:\Windows\Fonts\arial.ttf').readAsBytes();final l=FontLoader('Arial')..addFont(Future.value(b.buffer.asByteData()));await l.load();});
 test('nms verify',() async {
  const real=r'D:\junqi_referee\junqi_refereeimages\real_20261102';
  for(final name in ['20261102_144436_549_photo0.jpg','20261102_144458_970_photo0.jpg','20261102_144537_107_photo0.jpg','20261102_144559_225_photo0.jpg','20261102_144625_891_photo0.jpg']){
   final bytes=await File('$real\\$name').readAsBytes();final (rgba,w,h)=await decW(bytes);final img=await decO(bytes);final bx=img.width/w,by=img.height/h;
   final g=colorSobel(rgba,w,h);final wall=nonMaxSuppressAbs(g,otsuGradThreshold(g));
   final grid=fitEdgeGridQuads(rgba,w,h);final line=fitEdgeLineQuads(rgba,w,h);
   final rec=ui.PictureRecorder();final c=ui.Canvas(rec,ui.Rect.fromLTWH(0,0,img.width.toDouble(),img.height.toDouble()));c.drawImage(img,ui.Offset.zero,ui.Paint());
   final mag=ui.Paint()..style=ui.PaintingStyle.fill..color=const ui.Color(0xFFFF00FF);
   for(var y=0;y<h;y++){for(var x=0;x<w;x++){if(wall[y*w+x]!=0)c.drawRect(ui.Rect.fromLTWH(x*bx,y*by,bx,by),mag);}}
   final gp=ui.Paint()..style=ui.PaintingStyle.stroke..strokeWidth=4..color=const ui.Color(0xFF00E676);
   final lp=ui.Paint()..style=ui.PaintingStyle.stroke..strokeWidth=4..color=const ui.Color(0xFF00B0FF);
   for(final r in grid)c.drawPath(path(r.quad,bx,by),gp);
   for(final r in line)c.drawPath(path(r.quad,bx,by),lp);
   lab(c,'$name  magenta=NMS  green=grid  blue=line-fit',16,14,img.width-32,size:26);
   final oi=await rec.endRecording().toImage(img.width,img.height);final png=await oi.toByteData(format:ui.ImageByteFormat.png);File('$out\\nms_${name.replaceAll('.jpg','')}.png').writeAsBytesSync(png!.buffer.asUint8List());
  }
 },timeout:const Timeout(Duration(minutes:20)));
}
