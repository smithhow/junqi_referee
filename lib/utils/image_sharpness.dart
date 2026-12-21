import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;

/// 图像清晰度（拉普拉斯方差）：值越大越清晰、越小越糊。
/// 用于拍照后就地判断"这帧是否糊"，糊帧直接丢弃重拍，避免在糊帧上白跑 OCR。
Future<double> imageSharpness(String path, {int target = 256}) async {
  final bytes = await File(path).readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  final k = target / (ow > oh ? ow : oh);
  final w = math.max(3, (ow * k).round());
  final h = math.max(3, (oh * k).round());
  final fr = await (await ui.instantiateImageCodec(bytes,
      targetWidth: w, targetHeight: h)).getNextFrame();
  final bd = await fr.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final rgba = bd!.buffer.asUint8List();
  final gray = Float64List(w * h);
  for (var i = 0; i < w * h; i++) {
    final o = i * 4;
    gray[i] = 0.299 * rgba[o] + 0.587 * rgba[o + 1] + 0.114 * rgba[o + 2];
  }
  // 拉普拉斯（4 邻域）
  final laps = <double>[];
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      laps.add(4 * gray[i] - gray[i - 1] - gray[i + 1] - gray[i - w] - gray[i + w]);
    }
  }
  if (laps.isEmpty) return 0;
  final mean = laps.reduce((a, b) => a + b) / laps.length;
  var v = 0.0;
  for (final l in laps) {
    v += (l - mean) * (l - mean);
  }
  return v / laps.length;
}
