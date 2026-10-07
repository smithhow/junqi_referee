import 'dart:typed_data';

/// 二值图上的一个连通分量及其外接矩形。
///
/// 字段语义：`x,y` 为外接矩形左上角；`w,h` 为范围（`max-min+1`）；
/// `area` 为前景像素计数。
class Component {
  final int x, y, w, h, area;
  const Component({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.area,
  });
}

/// 找出 [mask] 中所有连通分量。`mask[i] == 1` 视为前景。
///
/// **邻接语义**：8 邻域，邻接距离 = [step]。这**不是**可选的性能开关，
/// 而是与掩码采样步长配套的语义：
///
///   * `step: 1`（默认）—— 稠密掩码。对角相邻算连通。
///   * `step: 2` —— 稀疏掩码（每隔 2 像素取一个点，如 `PieceDetector` 的
///     `_collectPixels` 用 `step: 2` 采样）。此时只有相距 2 的点才可能相邻。
///
/// `PieceDetector` 原 `_floodFill` 用的正是 `dx,dy ∈ {-2,0,2}` 的 8 邻域，
/// 与它的稀疏掩码配套；把它统一成步长 1 会让稀疏掩码碎成一堆孤立点，造成回归。
/// 本工具把它参数化后，`PieceDetector` 传 `step: 2` 即可逐位保持原行为。
List<Component> connectedComponents(Uint8List mask, int w, int h,
    {int step = 1}) {
  assert(step > 0, 'step must be > 0');
  final visited = Uint8List(w * h);
  final out = <Component>[];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (mask[i] == 1 && visited[i] == 0) {
        final c = _floodFill(mask, visited, w, h, x, y, step);
        if (c.area > 0) out.add(c);
      }
    }
  }
  return out;
}

Component _floodFill(
    Uint8List mask, Uint8List visited, int w, int h, int sx, int sy, int step) {
  var minX = sx, maxX = sx, minY = sy, maxY = sy, area = 0;
  final qx = <int>[sx];
  final qy = <int>[sy];
  visited[sy * w + sx] = 1;
  while (qx.isNotEmpty) {
    final x = qx.removeLast();
    final y = qy.removeLast();
    area++;
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
    // 8 邻域，距离 = step（与掩码采样步长一致）
    for (var dy = -step; dy <= step; dy += step) {
      for (var dx = -step; dx <= step; dx += step) {
        if (dx == 0 && dy == 0) continue;
        final nx = x + dx, ny = y + dy;
        if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
        final ni = ny * w + nx;
        if (mask[ni] == 1 && visited[ni] == 0) {
          visited[ni] = 1;
          qx.add(nx);
          qy.add(ny);
        }
      }
    }
  }
  return Component(x: minX, y: minY, w: maxX - minX + 1, h: maxY - minY + 1, area: area);
}
