import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/utils/image_processor.dart';

/// 探针：CAP3699 蓝子（浅字蓝底、~45°斜排、强眩光）——**先缩紧裁剪**再旋转 + 提对比，
/// 扫 shrink × angle × 预处理，找能让 ML Kit 召回 "排长" 的组合。
/// 扫描框用定位器实测 region[1] scan：L85,T754,R709,B1385。
const int kX0 = 85, kY0 = 754, kX1 = 709, kY1 = 1385;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('探针：紧裁+旋转+对比', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final path = '${dir.path}/replay_in/CAP3699463380476713360.jpg';
    // ignore: avoid_print
    print('PROBE|exists=${File(path).existsSync()}');
    if (!File(path).existsSync()) return;

    final bytes = await File(path).readAsBytes();
    final img = (await (await instantiateImageCodec(bytes)).getNextFrame()).image;
    final full = (await img.toByteData(format: ImageByteFormat.rawRgba))!
        .buffer.asUint8List();
    final fw = img.width;

    Uint8List cropXY(int x0, int y0, int x1, int y1) {
      final rw = x1 - x0, rh = y1 - y0;
      final out = Uint8List(rw * rh * 4);
      for (var y = 0; y < rh; y++) {
        for (var x = 0; x < rw; x++) {
          final s = ((y0 + y) * fw + (x0 + x)) * 4;
          final d = (y * rw + x) * 4;
          out[d] = full[s]; out[d + 1] = full[s + 1];
          out[d + 2] = full[s + 2]; out[d + 3] = full[s + 3];
        }
      }
      return out;
    }

    Future<Uint8List> rot(Uint8List src, int w, int h, double ang) async {
      final completer = Completer<Image>();
      decodeImageFromPixels(
          src, w, h, PixelFormat.rgba8888, (im) => completer.complete(im));
      final imgSrc = await completer.future;
      final rec0 = PictureRecorder();
      final c = Canvas(rec0);
      c.translate(w / 2, h / 2);
      c.rotate(ang * math.pi / 180);
      c.translate(-w / 2, -h / 2);
      c.drawImage(imgSrc, Offset.zero, Paint());
      final out = await rec0.endRecording().toImage(w, h);
      final d = await out.toByteData(format: ImageByteFormat.rawRgba);
      return d!.buffer.asUint8List();
    }

    // 线性对比拉伸（灰阶）
    Uint8List contrastGray(Uint8List rgba) {
      var mn = 255, mx = 0;
      for (var i = 0; i < rgba.length; i += 4) {
        final g = ((rgba[i] + rgba[i + 1] + rgba[i + 2]) ~/ 3);
        if (g < mn) mn = g;
        if (g > mx) mx = g;
      }
      final span = (mx - mn) == 0 ? 1 : (mx - mn);
      final out = Uint8List(rgba.length);
      for (var i = 0; i < rgba.length; i += 4) {
        final g = ((rgba[i] + rgba[i + 1] + rgba[i + 2]) ~/ 3);
        final v = (((g - mn) * 255) ~/ span).clamp(0, 255);
        out[i] = v; out[i + 1] = v; out[i + 2] = v; out[i + 3] = 255;
      }
      return out;
    }

    final rec = TextRecognizer(script: TextRecognitionScript.chinese);
    Future<void> tryVariant(String name, Uint8List rgba, int w, int h) async {
      try {
        final res = await rec
            .processImage(InputImage.fromBitmap(bitmap: rgba, width: w, height: h))
            .timeout(const Duration(seconds: 60));
        final texts = <String>[];
        for (final b in res.blocks) {
          for (final l in b.lines) {
            texts.add(l.text.trim());
          }
        }
        // ignore: avoid_print
        print('PROBE|$name|n=${texts.length}|[${texts.join(" / ")}]');
      } catch (e) {
        // ignore: avoid_print
        print('PROBE|$name|ERR $e');
      }
    }

    for (final shrink in const [0.22, 0.28, 0.34]) {
      final dx = ((kX1 - kX0) * shrink).round();
      final dy = ((kY1 - kY0) * shrink).round();
      final cx0 = kX0 + dx, cy0 = kY0 + dy, cx1 = kX1 - dx, cy1 = kY1 - dy;
      final cr = cropXY(cx0, cy0, cx1, cy1);
      final rw = cx1 - cx0, rh = cy1 - cy0;
      for (final ang in const [45.0, 315.0, 135.0]) {
        final rr = await rot(cr, rw, rh, ang);
        await tryVariant('s$shrink-red_rot$ang',
            ImageProcessor.extractRedChannel(rr), rw, rh);
        await tryVariant('s$shrink-cgray_rot$ang', contrastGray(rr), rw, rh);
        await tryVariant('s$shrink-gamma_rot$ang',
            ImageProcessor.gammaCorrect(rr, gamma: 0.35), rw, rh);
      }
    }

    rec.close();
    // ignore: avoid_print
    print('PROBE|ALLDONE');
  }, timeout: const Timeout(Duration(minutes: 30)));
}
