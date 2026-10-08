// 注明：探针不内嵌真值——只输出"每颗棋子的 rank + ring/core 簇"，配对交给 host 脚本
// （tools/build_drift_table.py 读取 replay_truth_real.csv）。见 Step 4。
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('漂移测量', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final ocr = OcrService();
    final locator = PieceLocator(ocr: ocr, log: (_) {});

    for (final f in files) {
      final name = f.uri.pathSegments.last;
      try {
        final located = await locator.locate(f.path);
        if (located.length != 2) continue; // 只测"找对两颗"的照片，避免配对歧义
        for (final p in located) {
          final raw = await _samplePiece(f.path, _bboxOf(p.rect));
          if (raw == null) continue;
          // ignore: avoid_print
          print('PCD|$name|rank=${p.rank.label}'
              '|ring=${raw.bgMedR},${raw.bgMedG},${raw.bgMedB}'
              '|core=${raw.txtMedR},${raw.txtMedG},${raw.txtMedB}'
              '|nRing=${raw.nBg}|nCore=${raw.nTxt}');
        }
      } catch (_) {}
    }
  }, timeout: const Timeout(Duration(minutes: 90)));
}

// ——— 采样助理（独立于 color_detector 内部实现，仅用定位 rect 四角）———

class _SampleRow {
  final int bgMedR, bgMedG, bgMedB, txtMedR, txtMedG, txtMedB, nBg, nTxt;
  const _SampleRow(this.bgMedR, this.bgMedG, this.bgMedB,
      this.txtMedR, this.txtMedG, this.txtMedB, this.nBg, this.nTxt);
}

// LocatedPiece.rect 是 RectCandidate（原图坐标），取四角包围盒得到轴对齐矩形。
ui.Rect _bboxOf(RectCandidate r) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final c in cs) {
    if (c.$1 < x0) x0 = c.$1;
    if (c.$1 > x1) x1 = c.$1;
    if (c.$2 < y0) y0 = c.$2;
    if (c.$2 > y1) y1 = c.$2;
  }
  return ui.Rect.fromLTRB(x0, y0, x1, y1);
}

Future<_SampleRow?> _samplePiece(String imagePath, ui.Rect rect) async {
  final bytes = await File(imagePath).readAsBytes();
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) return null;
  final px = data.buffer.asUint8List();
  final w = frame.image.width, h = frame.image.height;

  final r0 = math.min(rect.left, rect.right).round().clamp(0, w - 1);
  final r1 = math.max(rect.left, rect.right).round().clamp(0, w - 1);
  final c0 = math.min(rect.top, rect.bottom).round().clamp(0, h - 1);
  final c1 = math.max(rect.top, rect.bottom).round().clamp(0, h - 1);
  final cxs = (rect.left + rect.right) / 2, cys = (rect.top + rect.bottom) / 2;

  final bx = <int>[], bgpix = <int>[], core = <int>[], coreB = <int>[];
  for (var y = c0; y <= c1; y++) {
    for (var x = r0; x <= r1; x++) {
      final i = (y * w + x) * 4;
      final r = px[i].toInt(), g = px[i + 1].toInt(), b = px[i + 2].toInt();
      final bright = (r + g + b) ~/ 3;
      final dx = (x - cxs).abs() / ((r1 - r0) + 1), dy = (y - cys).abs() / ((c1 - c0) + 1);
      final inRing = dx > 0.3 || dy > 0.3; // 边缘 30% 环带≈底色（无文字）
      if (inRing && bright < 250) { bgpix.addAll([r, g, b]); bx.add(bright); }
      else { core.add(bright); coreB.addAll([r, g, b]); }
    }
  }
  if (bx.length < 20) return null;
  // 底色样本：边缘环带所有像素的 RGB 中位
  final bgMed = _medianRgb(bgpix);
  // 字色样本：core 里亮度离群（与 bg 亮度差 ≥40 或饱和度更高的簇）中位
  final bgLum = bx.reduce((a, b) => a + b) ~/ bx.length;
  final txtPix = <int>[];
  for (var i = 0; i < core.length; i++) {
    if ((core[i] - bgLum).abs() >= 40) {
      txtPix.addAll([coreB[i * 3], coreB[i * 3 + 1], coreB[i * 3 + 2]]);
    }
  }
  final txtMed = txtPix.length >= 10 ? _medianRgb(txtPix) : (0, 0, 0);
  return _SampleRow(bgMed.$1, bgMed.$2, bgMed.$3, txtMed.$1, txtMed.$2, txtMed.$3,
      bx.length, txtPix.length);
}

(int, int, int) _medianRgb(List<int> rgbs) {
  final r = <int>[], g = <int>[], b = <int>[];
  for (var i = 0; i < rgbs.length; i += 3) { r.add(rgbs[i]); g.add(rgbs[i + 1]); b.add(rgbs[i + 2]); }
  r.sort(); g.sort(); b.sort();
  int mid(List<int> a) => a[(a.length - 1) ~/ 2];
  return (mid(r), mid(g), mid(b));
}
