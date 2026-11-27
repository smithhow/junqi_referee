import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/ocr_processor.dart';
void main(){IntegrationTestWidgetsFlutterBinding.ensureInitialized(); testWidgets('CAP old base',(t) async {final d=await getApplicationDocumentsDirectory(); final dir=Directory('${d.path}/replay_in'); final fs=dir.listSync().whereType<File>().where((f)=>f.uri.pathSegments.last.startsWith('CAP')).toList()..sort((a,b)=>a.path.compareTo(b.path)); final ocr=OcrService(); final color=ColorDetector()..saveDebugImages=false; final proc=OcrProcessor(colorDetector:color,ocrService:ocr,log:(_){}); OcrProcessor.debugUsePieceLocator=false; for(final f in fs){final n=f.uri.pathSegments.last; try{final c=await ui.instantiateImageCodec(await f.readAsBytes()); final fr=await c.getNextFrame(); final w=fr.image.width,h=fr.image.height; final blocks=await ocr.processImage(f.path); final merged=proc.mergeSpatial(blocks); final res=await proc.processPhoto(imagePath:f.path,photoIdx:0,ocrResults:merged,imageWidth:w,imageHeight:h); print('REPLAY|$n|n=${res.pieces.length}|${res.pieces.map((p)=>'${p.rank.name}/${p.colorAnalysis.bgColor.name}/${p.colorAnalysis.textColor.name}').join(',')}');}catch(e){print('REPLAY|$n|ERROR|$e');}}},timeout:const Timeout(Duration(minutes:60)));}
