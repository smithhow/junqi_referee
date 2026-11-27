import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';

/// 合成图几何（640x480，长边 640，locate 用 workingLongSide=640 即原图尺度）：
/// - 灰底 (120,120,120)；
/// - 左块 x[80,320] y[150,330] 白 (240)；
/// - 右块 x[321,560] y[150,330] 蓝 (80,160,240)。
/// 两块面积/长宽比接近且共享接缝，边缘区域检测应给出可配对的两块。
Uint8List _twoAdjacentPieces(int w, int h) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120;
      if (y >= 150 && y <= 330 && x >= 80 && x <= 320) {
        r = g = b = 240;
      }
      if (y >= 150 && y <= 330 && x > 320 && x <= 560) {
        r = 80;
        g = 160;
        b = 240;
      }
      final o = (y * w + x) * 4;
      rgba[o] = r;
      rgba[o + 1] = g;
      rgba[o + 2] = b;
      rgba[o + 3] = 255;
    }
  }
  return rgba;
}

Future<String> _writePng(Uint8List rgba, int w, int h) async {
  final completer = Completer<Image>();
  decodeImageFromPixels(
      rgba, w, h, PixelFormat.rgba8888, (Image im) => completer.complete(im));
  final image = await completer.future;
  final png = await image.toByteData(format: ImageByteFormat.png);
  final dir = Directory.systemTemp.createTempSync('locator_region_');
  final file = File('${dir.path}${Platform.pathSeparator}two_pieces.png');
  await file.writeAsBytes(png!.buffer.asUint8List(), flush: true);
  return file.path;
}

class FakeOcr extends OcrService {
  FakeOcr({required this.valid});

  /// 全部调用是否都返回可读的“排长”；false 时模拟完全读不出。
  final bool valid;
  final List<List<Offset>> quadScans = <List<Offset>>[];
  final List<List<Offset>> polygonScans = <List<Offset>>[];
  final List<Rect> imageScans = <Rect>[];

  @override
  Future<List<RecognizedText>> processPolygonRegion(
    String imagePath,
    List<Offset> polygon, {
    double minShortSide = 360.0,
  }) async {
    polygonScans.add(polygon);
    if (!valid) return const [];
    return const [
      RecognizedText(
        text: '排长',
        boundingBox: Rect.fromLTWH(0, 0, 50, 50),
        confidence: 1.0,
      ),
    ];
  }

  @override
  Future<List<RecognizedText>> processQuadRegion(
    String imagePath,
    List<Offset> quad, {
    double padRatio = 0.0,
    double minShortSide = 360.0,
  }) async {
    quadScans.add(quad);
    if (!valid) return const [];
    return const [
      RecognizedText(
        text: '排长',
        boundingBox: Rect.fromLTWH(0, 0, 50, 50),
        confidence: 1.0,
      ),
    ];
  }

  @override
  Future<List<RecognizedText>> processImageRegion(
    String imagePath,
    Rect region, {
    double shrinkRatio = 0,
    List<double> rotations = const [],
  }) async {
    imageScans.add(region);
    return const [];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('region-quad：胜出的一对只 OCR 一次（缓存命中）', () async {
    const w = 640, h = 480;
    final path = await _writePng(_twoAdjacentPieces(w, h), w, h);
    addTearDown(() => File(path).deleteSync());

    final ocr = FakeOcr(valid: true);
    final locator = PieceLocator(ocr: ocr, log: (_) {});
    final out = await locator.locate(path, workingLongSide: 640);

    expect(out.length, 2);
    expect(out.every((p) => p.rank == Rank.platoonCommander), isTrue);
    // 缓存后每颗棋子只走首试次：2 次；断言留出余量但必须远小于“配对+复核”4 次。
    expect(ocr.polygonScans.length, lessThanOrEqualTo(4));
    expect(ocr.imageScans, isEmpty);
  });

  test('region-quad：全部读不出时返回空且 OCR 调用有界', () async {
    const w = 640, h = 480;
    final path = await _writePng(_twoAdjacentPieces(w, h), w, h);
    addTearDown(() => File(path).deleteSync());

    final ocr = FakeOcr(valid: false);
    final locator = PieceLocator(ocr: ocr, log: (_) {});
    final out = await locator.locate(path, workingLongSide: 640);

    expect(out, isEmpty);
    // 只有一对候选；每次 _confirmRect 的 8 个 trusted 试次全部为空 => 上限 8。
    expect(ocr.polygonScans.length, lessThanOrEqualTo(8));
    expect(ocr.imageScans.length, lessThanOrEqualTo(6));
  });
}
