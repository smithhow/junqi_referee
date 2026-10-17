import 'dart:io';
import 'dart:ui' as ui;
import 'dart:ui' show Offset, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';

enum _FakeMode { never, always, rotatedOnly }

/// OCR 是设备侧依赖；这里只替换 OCR，几何/候选/确认/配对全部走生产代码。
class _FakeOcr extends OcrService {
  _FakeOcr({required this.mode});

  final _FakeMode mode;
  final List<Rect> scans = [];
  final List<List<double>> rotationRequests = [];

  @override
  Future<List<RecognizedText>> processQuadRegion(
    String imagePath,
    List<Offset> quad,
  ) async {
    return const [];
  }

  @override
  Future<List<RecognizedText>> processImageRegion(
    String imagePath,
    Rect region, {
    double shrinkRatio = 0,
    List<double> rotations = const [],
  }) async {
    scans.add(region);
    rotationRequests.add(rotations);
    final recognizes = mode == _FakeMode.always ||
        (mode == _FakeMode.rotatedOnly && rotations.isNotEmpty);
    if (!recognizes) return const [];
    return [
      RecognizedText(
        text: '排长',
        boundingBox: region,
        confidence: 1,
      ),
    ];
  }
}

Future<File> _twoPieceImage() async {
  const w = 240, h = 160;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 240, 160),
    ui.Paint()..color = const ui.Color(0xFF808080),
  );

  void piece(double left, double top) {
    const size = 60.0;
    final outer = Rect.fromLTWH(left, top, size, size);
    canvas.drawRect(outer, ui.Paint()..color = const ui.Color(0xFFFFFFFF));
    canvas.drawRect(
      outer.deflate(3),
      ui.Paint()
        ..color = const ui.Color(0xFF000000)
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 6,
    );
  }

  piece(20, 50);
  piece(140, 50);

  final image = await recorder.endRecording().toImage(w, h);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  final dir = await Directory.systemTemp.createTemp('junqi_locator_gate');
  final file = File('${dir.path}/two_pieces.png');
  await file.writeAsBytes(png!.buffer.asUint8List());
  return file;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('常规候选全部确认失败时，OCR 次数仍有界（无补位路径额外膨胀）', () async {
    final file = await _twoPieceImage();
    final ocr = _FakeOcr(mode: _FakeMode.never);
    final locator = PieceLocator(ocr: ocr, log: (_) {});

    final out = await locator.locate(file.path, workingLongSide: 240);

    expect(out, isEmpty);
    // 至多 top12 个候选 ×（3 个基础试次 + 4 个旋转试次）= 84 次。
    // 若"确认不足两颗再补位"的路径存在，会对额外区域继续 OCR，超过此上界。
    expect(ocr.scans.length, lessThanOrEqualTo(84),
        reason: 'OCR=${ocr.scans.length} 次，疑似补位路径仍在额外扫描');
    final rotated = ocr.rotationRequests.where((r) => r.isNotEmpty).toList();
    expect(rotated.length, lessThanOrEqualTo(48));
    for (final angles in rotated) {
      expect(angles, everyElement(isIn([45.0, 90.0, 135.0, 180.0, 225.0, 270.0])));
    }
  });

  test('两颗常规候选确认成功时，不触发任何额外补位或旋转试次', () async {
    final file = await _twoPieceImage();
    final ocr = _FakeOcr(mode: _FakeMode.always);
    final locator = PieceLocator(ocr: ocr, log: (_) {});

    final out = await locator.locate(file.path, workingLongSide: 240);

    expect(out, hasLength(2), reason: '正常两子路径应恰好返回两颗');
    // 至多 top12 × 3 个基础试次；两颗确认后不得再为补位/旋转增加 OCR。
    expect(ocr.scans.length, lessThanOrEqualTo(36),
        reason: 'OCR=${ocr.scans.length} 次，两颗确认后仍发生了额外扫描');
    expect(ocr.rotationRequests.every((r) => r.isEmpty), isTrue,
        reason: '基础试次已读出军衔，不应进入旋转试次');

    final centers = out.map((p) => (p.rect.cx, p.rect.cy)).toList()
      ..sort((a, b) => a.$1.compareTo(b.$1));
    expect(centers[0].$1, closeTo(50, 15));
    expect(centers[1].$1, closeTo(170, 15));
    expect(out.map((p) => p.rank.name).toSet(), {'platoonCommander'});
  });

  test('基础试次失败时保留旋转兜底，且命中首个角度即停', () async {
    final file = await _twoPieceImage();
    final ocr = _FakeOcr(mode: _FakeMode.rotatedOnly);
    final locator = PieceLocator(ocr: ocr, log: (_) {});

    final out = await locator.locate(file.path, workingLongSide: 240);

    expect(out, hasLength(2), reason: '旋转兜底应能确认两颗');
    final rotated = ocr.rotationRequests.where((r) => r.isNotEmpty).toList();
    expect(rotated, isNotEmpty, reason: '基础试次全空时必须进入旋转试次');
    // 每候选最多 4 个角度；命中首个 45° 后即停，不再试后续角度。
    expect(rotated.length, lessThanOrEqualTo(12));
    for (final angles in rotated) {
      expect(angles, [225.0]);
    }
    expect(ocr.scans.length, lessThanOrEqualTo(48));
  });
}
