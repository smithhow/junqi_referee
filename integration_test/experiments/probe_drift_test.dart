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
  final halfW = ((r1 - r0) + 1).toDouble(), halfH = ((c1 - c0) + 1).toDouble();

  // 第一遍：整框亮度中位（≈底色亮度）——文字掩码的参照。
  final allBright = <int>[];
  for (var y = c0; y <= c1; y++) {
    for (var x = r0; x <= r1; x++) {
      final i = (y * w + x) * 4;
      allBright.add((px[i] + px[i + 1] + px[i + 2]) ~/ 3);
    }
  }
  if (allBright.isEmpty) return null;
  allBright.sort();
  final medBright = allBright[(allBright.length - 1) ~/ 2];

  // 第二遍：底色 = 棋子**内区**（|dx|,|dy|<=0.36，避开 rect 外桌面）
  // 里非文字、非"带色相且夹断"的像素；文字 = 亮度强偏离中位的像素。
  // 内区采样取代旧的"外 30% 环带"——后者把 rect 外的深色桌面采进来，冲淡了底色。
  final bgpix = <int>[], txtPix = <int>[];
  var nBg = 0, nTxt = 0;
  for (var y = c0; y <= c1; y++) {
    for (var x = r0; x <= r1; x++) {
      final i = (y * w + x) * 4;
      final r = px[i].toInt(), g = px[i + 1].toInt(), b = px[i + 2].toInt();
      if (_saturatedClipped(r, g, b)) continue; // 带色相且夹断：反光/脏污，剔除
      final bright = (r + g + b) ~/ 3;
      if ((bright - medBright).abs() >= 45) {
        txtPix.addAll([r, g, b]);
        nTxt++;
      } else {
        final dx = (x - cxs).abs() / halfW, dy = (y - cys).abs() / halfH;
        if (dx <= 0.36 && dy <= 0.36) {
          bgpix.addAll([r, g, b]);
          nBg++;
        }
      }
    }
  }
  if (nBg < 20) return null;
  final bgMed = _medianRgb(bgpix);
  final txtMed = nTxt >= 10 ? _medianRgb(txtPix) : (0, 0, 0);
  return _SampleRow(bgMed.$1, bgMed.$2, bgMed.$3, txtMed.$1, txtMed.$2, txtMed.$3,
      nBg, nTxt);
}

// 与 ColorDrift.isSaturatedOrClipped 同口径（该类型 Task 2 才加）：带色相且任一通道夹断。
bool _saturatedClipped(int r, int g, int b) {
  if (r < 255 && g < 255 && b < 255) return false;
  final mx = math.max(r, math.max(g, b));
  final mn = math.min(r, math.min(g, b));
  final s = mx == 0 ? 0.0 : (mx - mn) / mx;
  return s > 0.15;
}

(int, int, int) _medianRgb(List<int> rgbs) {
  final r = <int>[], g = <int>[], b = <int>[];
  for (var i = 0; i < rgbs.length; i += 3) { r.add(rgbs[i]); g.add(rgbs[i + 1]); b.add(rgbs[i + 2]); }
  r.sort(); g.sort(); b.sort();
  int mid(List<int> a) => a[(a.length - 1) ~/ 2];
  return (mid(r), mid(g), mid(b));
}
