import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/wall_piece_locator.dart';

(Uint8List, int, int) _syntheticSplitPiece() {
  const w = 480, h = 480;
  final rgba = Uint8List(w * h * 4);
  void setPx(int x, int y, int v) {
    final i = (y * w + x) * 4;
    rgba[i] = v; rgba[i + 1] = v; rgba[i + 2] = v; rgba[i + 3] = 255;
  }
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) { setPx(x, y, 128); }
  } // 背景
  // 一枚面：x[180..300] y[150..330] 亮 220
  for (var y = 150; y <= 330; y++) {
    for (var x = 180; x <= 300; x++) { setPx(x, y, 220); }
  }
  // 外轮廓墙：一圈黑 0（闭合高梯度）
  for (var x = 180; x <= 300; x++) { setPx(x, 150, 0); setPx(x, 330, 0); }
  for (var y = 150; y <= 330; y++) { setPx(180, y, 0); setPx(300, y, 0); }
  // 内部竖直缝（笔画）：x=240 一列黑，把面切成左右两半
  for (var y = 151; y < 330; y++) { setPx(240, y, 0); }
  return (rgba, w, h);
}

void main() {
  test('一枚被竖缝切成两半不应被当作两枚', () {
    final (rgba, w, h) = _syntheticSplitPiece();
    final boxes = WallPieceLocator.locate(rgba, w, h);
    // ignore: avoid_print
    print('overseg synthetic: n=${boxes.length}');
    // 允许 0 或 1，绝不能恰好 2（两半被当两枚 -> 假平局）
    expect(boxes.length, isNot(2),
        reason: '两半被误配成两枚 (n=${boxes.length})');
  });
}
