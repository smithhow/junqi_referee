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

/// 探针：CAP3699 第二颗（蓝底浅字、~45°斜排、强眩光）裁剪在不同预处理下
/// ML Kit 能否召回 "排长"。一次跑完所有变体，挑出可行的预处理。
/// scan 用定位器实测 region[1]：L85,T754,R709,B1385。
const int kX0 = 85, kY0 = 754, kX1 = 709, kY1 = 1385;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('探针：斜排浅字 OCR 预处理变体', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final path = '${dir.path}/replay_in/CAP3699463380476713360.jpg';
    // ignore: avoid_print
    print('PROBE|exists=${File(path).existsSync()}');
    if (!File(path).existsSync()) return;

    final bytes = await File(path).readAsBytes();
    final img = (await (await instantiateImageCodec(bytes)).getNextFrame()).image;
    final full = (await img.toByteData(format: ImageByteFormat.rawRgba))!
        .buffer
        .asUint8List();
    final fw = img.width;
    final rw = kX1 - kX0, rh = kY1 - kY0;
    final crop = Uint8List(rw * rh * 4);
    for (var y = 0; y < rh; y++) {
      for (var x = 0; x < rw; x++) {
        final s = ((kY0 + y) * fw + (kX0 + x)) * 4;
        final d = (y * rw + x) * 4;
        crop[d] = full[s]; crop[d + 1] = full[s + 1];
        crop[d + 2] = full[s + 2]; crop[d + 3] = full[s + 3];
      }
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

    // 旋转 crop 的工具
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

    final red = ImageProcessor.extractRedChannel(crop);
    final enh = ImageProcessor.enhanceContrast(crop, contrast: 2.2);
    final gamma = ImageProcessor.gammaCorrect(crop, gamma: 0.35);

    await tryVariant('raw', crop, rw, rh);
    await tryVariant('red', red, rw, rh);
    await tryVariant('enh2.2', enh, rw, rh);
    await tryVariant('gamma.35', gamma, rw, rh);
    for (final ang in const [45.0, 135.0, 315.0, 90.0, 180.0]) {
      final rr = await rot(red, rw, rh, ang);
      await tryVariant('red_rot$ang', rr, rw, rh);
    }
    // 倍率放大（ML Kit 偏好大字）
    final crop2 = Uint8List(rw * 2 * rh * 2 * 4);
    for (var y = 0; y < rh * 2; y++) {
      for (var x = 0; x < rw * 2; x++) {
        final sx = x ~/ 2, sy = y ~/ 2;
        final s = (sy * rw + sx) * 4;
        final d = (y * rw * 2 + x) * 4;
        crop2[d] = crop[s]; crop2[d + 1] = crop[s + 1];
        crop2[d + 2] = crop[s + 2]; crop2[d + 3] = crop[s + 3];
      }
    }
    await tryVariant('raw2x', crop2, rw * 2, rh * 2);
    await tryVariant('red2x', ImageProcessor.extractRedChannel(crop2), rw * 2, rh * 2);

    rec.close();
    // ignore: avoid_print
    print('PROBE|ALLDONE');
  }, timeout: const Timeout(Duration(minutes: 25)));
}
