import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/utils/binary_image.dart';

/// 连通域工具从 PieceDetector 的私有实现抽出。
///
/// **行为基线**：PieceDetector 原 `_floodFill` 用 `dx,dy ∈ {-2,0,2}` 的 8 邻域，
/// 因为它自己的掩码是 `step: 2` 稀疏采样的。故本工具的邻接距离必须可参数化：
///   - `step: 1`（默认，稠密掩码）：8 邻域，对角相邻**算**连通
///   - `step: 2`：与 PieceDetector 原行为一致，用于它的稀疏掩码
void main() {
  Uint8List mask(int w, int h, List<List<int>> rows) {
    final m = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        m[y * w + x] = rows[y][x];
      }
    }
    return m;
  }

  group('connectedComponents step=1（稠密掩码，8 邻域）', () {
    test('空掩码返回空', () {
      expect(connectedComponents(Uint8List(12), 4, 3), isEmpty);
    });

    test('单个方块 -> 一个分量，包围盒与面积正确', () {
      final m = mask(4, 4, [
        [0, 0, 0, 0],
        [0, 1, 1, 0],
        [0, 1, 1, 0],
        [0, 0, 0, 0],
      ]);
      final c = connectedComponents(m, 4, 4);
      expect(c.length, 1);
      expect(c.first.x, 1);
      expect(c.first.y, 1);
      expect(c.first.w, 2);
      expect(c.first.h, 2);
      expect(c.first.area, 4);
    });

    test('对角相邻算连通（8 邻域）', () {
      final m = mask(3, 3, [
        [1, 0, 0],
        [0, 1, 0],
        [0, 0, 1],
      ]);
      final c = connectedComponents(m, 3, 3);
      expect(c.length, 1, reason: '8 邻域下三格对角应连成一条');
      expect(c.first.area, 3);
      expect(c.first.w, 3);
      expect(c.first.h, 3);
    });

    test('被一个空格隔开的两块 -> 两个分量', () {
      final m = mask(6, 1, [
        [1, 1, 0, 0, 1, 1],
      ]);
      final c = connectedComponents(m, 6, 1);
      expect(c.length, 2);
      expect(c.map((e) => e.area).toList()..sort(), [2, 2]);
    });

    test('L 形是一个分量且包围盒是外接矩形', () {
      final m = mask(3, 3, [
        [1, 0, 0],
        [1, 0, 0],
        [1, 1, 1],
      ]);
      final c = connectedComponents(m, 3, 3);
      expect(c.length, 1);
      expect(c.first.area, 5);
      expect(c.first.w, 3);
      expect(c.first.h, 3);
    });
  });

  group('connectedComponents step=2（稀疏掩码，复刻 PieceDetector 原行为）', () {
    test('相距 2 的对角点算连通', () {
      final m = mask(4, 4, [
        [1, 0, 0, 0],
        [0, 0, 0, 0],
        [0, 0, 1, 0],
        [0, 0, 0, 0],
      ]);
      expect(connectedComponents(m, 4, 4, step: 2).length, 1);
    });

    test('相距 1 的相邻点**不**连通（步长 2 的语义）', () {
      final m = mask(2, 1, [
        [1, 1],
      ]);
      final c = connectedComponents(m, 2, 1, step: 2);
      expect(c.length, 2, reason: '步长 2 下相邻(差1)的点互不相邻');
      expect(c.map((e) => e.area).toList(), [1, 1]);
    });

    test('2x2 稠密方块在步长 2 下裂成 4 个孤立点', () {
      final m = mask(4, 4, [
        [0, 0, 0, 0],
        [0, 1, 1, 0],
        [0, 1, 1, 0],
        [0, 0, 0, 0],
      ]);
      final c = connectedComponents(m, 4, 4, step: 2);
      expect(c.length, 4, reason: '这正是 PieceDetector 原实现对稠密块的行为');
      expect(c.map((e) => e.area).toList(), [1, 1, 1, 1]);
    });

    test('沿步长 2 连成的 L 形仍是一个分量', () {
      final m = mask(5, 5, [
        [1, 0, 1, 0, 0],
        [0, 0, 0, 0, 0],
        [1, 0, 1, 0, 0],
        [0, 0, 0, 0, 0],
        [0, 0, 0, 0, 0],
      ]);
      final c = connectedComponents(m, 5, 5, step: 2);
      expect(c.length, 1, reason: '四个点在步长 2 下两两相邻（含对角）');
      expect(c.first.area, 4);
      expect(c.first.w, 3);
      expect(c.first.h, 3);
    });
  });
}
