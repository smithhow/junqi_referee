import 'dart:math' as math;
import 'dart:typed_data';

import 'edge_quad.dart';

class WallSegment {
  final double x0, y0, x1, y1;
  final bool keep;
  WallSegment(this.x0, this.y0, this.x1, this.y1, this.keep);
}

class SideColorSegmenter {
  final Uint8List rgba;
  final int w, h;
  final Uint8List wall;
  SideColorSegmenter(this.rgba, this.w, this.h, this.wall);

  List<WallSegment> segmentAndKeep() {
    final comps = _wallComponents(wall, w, h);
    final segs = <WallSegment>[];
    for (final comp in comps) {
      if (comp.length < 8) continue;
      final pts = comp.map((i) => (i % w).toDouble(), (i ~/ w).toDouble()).toList();
      final line = _fitLine(pts);
      if (line == null) continue;
      final x0 = line.$1, y0 = line.$2, x1 = line.$3, y1 = line.$4;
      final keep = _sideColorsDifferent(x0, y0, x1, y1);
      segs.add(WallSegment(x0, y0, x1, y1, keep));
    }
    return segs;
  }

  bool _sideColorsDifferent(double x0, double y0, double x1, double y1) {
    final mx = (x0 + x1) / 2, my = (y0 + y1) / 2;
    final dx = x1 - x0, dy = y1 - y0;
    final len = math.sqrt(dx*dx + dy*dy);
    if (len < 1) return false;
    final nx = -dy/len, ny = dx/len;
    final labs = <int>[];
    for (final sign in [1.0, -1.0]) {
      var cnt = 0;
      var lab = 0;
      for (var k = -4; k <= 4; k+=2) {
        final px = (mx + dx*k/len*5 + nx*sign*8).round();
        final py = (my + dy*k/len*5 + ny*sign*8).round();
        if (px < 0 || py < 0 || px >= w || py >= h) continue;
        final i = (py*w + px)*4;
        final r = rgba[i], g = rgba[i+1], b = rgba[i+2];
        final labi = _surfLab(r,g,b);
        lab += labi;
        cnt++;
      }
      if (cnt > 0) labs.add(lab ~/ cnt);
    }
    return labs.length == 2 && labs[0] != labs[1];
  }

  int _surfLab(int r,int g,int b) {
    final rf = r/255.0, gf=g/255.0, bf=b/255.0;
    final mx = math.max(rf, math.max(gf, bf));
    final mn = math.min(rf, math.min(gf, bf));
    final v = mx;
    final s = mx <= 1e-6 ? 0 : (mx-mn)/mx;
    return s > 0.28 ? 1 : 0;
  }

  (double,double,double,double)? _fitLine(List<(double,double)> pts) {
    if (pts.length < 2) return null;
    var mx=0.0,my=0.0;
    for (final p in pts){mx+=p.$1; my+=p.$2;}
    mx/=pts.length; my/=pts.length;
    var cxx=0.0,cxy=0.0,cyy=0.0;
    for (final p in pts){final dx=p.$1-mx, dy=p.$2-my; cxx+=dx*dx; cxy+=dx*dy; cyy+=dy*dy;}
    final theta = 0.5*math.atan2(2*cxy, cxx-cyy);
    final dx=math.cos(theta), dy=math.sin(theta);
    var tmin=double.infinity, tmax=-double.infinity;
    for (final p in pts){final t=p.$1*dx+p.$2*dy; if(t<tmin)tmin=t; if(t>tmax)tmax=t;}
    final x0=mx+dx*(tmin-mx*dx-my*dy);
    final y0=my+dy*(tmin-mx*dx-my*dy);
    final x1=mx+dx*(tmax-mx*dx-my*dy);
    final y1=my+dy*(tmax-mx*dx-my*dy);
    return (x0,y0,x1,y1);
  }

  List<List<int>> _wallComponents(Uint8List wall, int w, int h){
    final n=w*h;
    final seen=Uint8List(n);
    final comps=<List<int>>[];
    for(var y=0;y<h;y++){
      for(var x=0;x<w;x++){
        final i=y*w+x;
        if(wall[i]==0||seen[i]!=0) continue;
        final q=[i];
        seen[i]=1;
        final comp=<int>[];
        var qh=0;
        while(qh<q.length){
          final k=q[qh++];
          comp.add(k);
          final cx=k%w, cy=k~/w;
          for(var dy=-1;dy<=1;dy++){
            for(var dx=-1;dx<=1;dx++){
              if(dx==0&&dy==0) continue;
              final nx=cx+dx, ny=cy+dy;
              if(nx<0||ny<0||nx>=w||ny>=h) continue;
              final j=ny*w+nx;
              if(wall[j]!=0 && seen[j]==0){seen[j]=1; q.add(j);}
            }
          }
        }
        comps.add(comp);
      }
    }
    return comps;
  }
}
