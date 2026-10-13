import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_detector.dart';

class _FakePathProvider extends PathProviderPlatform {
  String? _dir;
  @override
  Future<String?> getApplicationDocumentsPath() async {
    return _dir ??= Directory.systemTemp.createTempSync('junqi_gate').path;
  }
}

/// 恢复语义闸门：`_recoverByHue` 只能在**主分类失效**时接管。
///
/// 复现缺陷：两颗相邻棋子（A=黄底绿字，B=蓝底白字）。把 A 的定向四边形
/// 交给 `analyzeColor`（主分类=方案A quad 路径只在 A 的四边形内采样 → 正确），
/// 但把覆盖两颗棋子的框当作 `textRegion` → `_recoverByHue` 的 hueRegion
/// 会混入 B（邻居污染）。旧实现无条件接管，于是正确的 A 被恢复步骤推翻。
///
/// 真机证据（progress.md 定点诊断）：CAP1715/CAP4736 分类器本已正确
/// （green/yellow、red/white），随后 `_recoverByHue` 在混入邻居的 hueRegion 上
/// 覆盖成 text=blue。本测试把该失效模式做成合成图，主机可回归。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = _FakePathProvider();

  const int w = 400, h = 400;
  const yellowBg = [230, 205, 40];
  const greenText = [30, 160, 60];
  const blueBg = [40, 80, 200];
  const whiteText = [245, 245, 245];
  const tableGray = [150, 150, 150];

  late String path;

  setUpAll(() async {
    final rgba = Uint8List(w * h * 4);
    void fill(int x0, int y0, int x1, int y1, List<int> c) {
      for (var y = y0; y < y1; y++) {
        for (var x = x0; x < x1; x++) {
          final i = (y * w + x) * 4;
          rgba[i] = c[0];
          rgba[i + 1] = c[1];
          rgba[i + 2] = c[2];
          rgba[i + 3] = 255;
        }
      }
    }

    fill(0, 0, w, h, tableGray);
    // 棋子 A：黄底绿字（笔画占少数，模拟真实 OCR 文字框内"底色多于字"）
    fill(130, 170, 180, 230, yellowBg);
    fill(151, 186, 159, 214, greenText);
    fill(162, 186, 170, 214, greenText);
    // 棋子 B：蓝底白字（与 A 短边相接）
    fill(180, 170, 230, 230, blueBg);
    fill(195, 185, 215, 215, whiteText);

    final completer = Completer<Image>();
    decodeImageFromPixels(rgba, w, h, PixelFormat.rgba8888,
        (Image im) => completer.complete(im));
    final im = await completer.future;
    final png = await im.toByteData(format: ImageByteFormat.png);
    final dir = Directory.systemTemp.createTempSync('junqi_gate_img');
    path = '${dir.path}\\gate.png';
    File(path).writeAsBytesSync(png!.buffer.asUint8List());
  });

  test('主分类自信正确时，色相恢复不得推翻它（邻居污染场景）', () async {
    final det = ColorDetector()..saveDebugImages = false;
    // textRegion 覆盖两颗棋子（模拟跨子 OCR 框）→ hueRegion 会被邻居污染。
    final spanningRegion = Rect.fromLTRB(128, 168, 232, 232);
    // A 的定向文字四边形（主分类 quad 路径只会在这里采样 → 应得黄底绿字）。
    const pieceAQuad = <Offset>[
      Offset(145, 182),
      Offset(172, 182),
      Offset(172, 218),
      Offset(145, 218),
    ];

    final r = await det.analyzeColor(path, spanningRegion,
        cornerPoints: pieceAQuad);

    // ignore: avoid_print
    print('GATE|text=${r.textColor.name} bg=${r.bgColor.name}');
    expect(r.bgColor, PieceColor.yellow,
        reason: 'A 是黄底；恢复步骤不得用混入邻居 B 的结果覆盖正确的主分类');
    expect(r.textColor, PieceColor.green, reason: 'A 是绿字');
  });
}
