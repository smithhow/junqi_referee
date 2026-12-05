import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';

Uint8List _twoAdjacentNonPreset(int w, int h) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120;
      if (y >= 150 && y <= 330 && x >= 80 && x <= 320) {
        r = 230;
        g = 140;
        b = 20;
      }
      if (y >= 150 && y <= 330 && x > 320 && x <= 560) {
        r = 110;
        g = 60;
        b = 200;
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

/// 两块**同色**橙色（230,140,20）、各 240×180，中间只隔 4px 灰缝。
///
/// 最终几何（640×480）：左块 x∈[80,319]、右块 x∈[324,563]，y∈[150,329]，
/// 灰缝 x∈[320,323] 宽 4px（与灰色背景同色，故背景仍是单一连通域且面积
/// 0.72 > maxAreaFrac 被剔除）。边缘路径得到两块棋子内部区域（2 块）；
/// 色块路径得到两块橙色连通域，但二者 `colorCluster` 相同，成对唯一性
/// 过滤会把它们全部剔除，最终返回 0 块。
Uint8List _twoSameColorAcrossGap(int w, int h) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120;
      final inBand = y >= 150 && y <= 329;
      final inLeft = x >= 80 && x <= 319;
      final inRight = x >= 324 && x <= 563;
      if (inBand && (inLeft || inRight)) {
        r = 230;
        g = 140;
        b = 20;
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

typedef _PngFixture = ({String path, Directory dir});

Future<_PngFixture> _writePng(Uint8List rgba, int w, int h) async {
  final completer = Completer<Image>();
  decodeImageFromPixels(
      rgba, w, h, PixelFormat.rgba8888, (Image im) => completer.complete(im));
  final image = await completer.future;
  final png = await image.toByteData(format: ImageByteFormat.png);
  final dir = Directory.systemTemp.createTempSync('locator_blob_');
  final file = File('${dir.path}${Platform.pathSeparator}two.png');
  await file.writeAsBytes(png!.buffer.asUint8List(), flush: true);
  return (path: file.path, dir: dir);
}

class FakeOcr extends OcrService {
  final List<List<Offset>> quadScans = [];
  final List<List<Offset>> polygonScans = [];
  @override
  Future<List<RecognizedText>> processPolygonRegion(
    String imagePath,
    List<Offset> polygon, {
    double minShortSide = 360.0,
  }) async {
    polygonScans.add(polygon);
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
  }) async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('色块分支：反光环形绿棋与外圈黄棋 locate 出两颗', () async {
    final prev = debugUseColorBlobHull;
    addTearDown(() => debugUseColorBlobHull = prev);
    debugUseColorBlobHull = true;
    const path =
        r'D:\junqi_referee\junqi_refereeimages\CAP4128584716829488826.jpg';
    if (!File(path).existsSync()) return;

    final ocr = FakeOcr();
    final out = await PieceLocator(ocr: ocr, log: (_) {}).locate(path);

    expect(out.length, 2);
    expect(ocr.polygonScans.length, lessThanOrEqualTo(4));
  });

  test('色块分支：非预设色两块都能被 locate 选为两颗', () async {
    final prev = debugUseColorBlobHull;
    addTearDown(() => debugUseColorBlobHull = prev);
    debugUseColorBlobHull = true;
    const w = 640, h = 480;
    final fixture = await _writePng(_twoAdjacentNonPreset(w, h), w, h);
    addTearDown(() => fixture.dir.deleteSync(recursive: true));

    final ocr = FakeOcr();
    final out = await PieceLocator(ocr: ocr, log: (_) {}).locate(
      fixture.path,
      workingLongSide: 640,
    );

    expect(out.length, 2);
    expect(out.every((p) => p.rank == Rank.platoonCommander), isTrue);
    expect(ocr.polygonScans.length, lessThanOrEqualTo(4));
  });

  test('同色块 + 4px 灰缝：边缘路径 2 颗，色块路径同簇被剔空', () async {
    final prev = debugUseColorBlobHull;
    addTearDown(() => debugUseColorBlobHull = prev);
    const w = 640, h = 480;
    final fixture = await _writePng(_twoSameColorAcrossGap(w, h), w, h);
    addTearDown(() => fixture.dir.deleteSync(recursive: true));

    debugUseColorBlobHull = false;
    final edge = await PieceLocator(ocr: FakeOcr(), log: (_) {}).locate(
      fixture.path,
      workingLongSide: 640,
    );
    expect(edge.length, 2);

    debugUseColorBlobHull = true;
    final blob = await PieceLocator(ocr: FakeOcr(), log: (_) {}).locate(
      fixture.path,
      workingLongSide: 640,
    );
    expect(blob, isEmpty);
  });
}
