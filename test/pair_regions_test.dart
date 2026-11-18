import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/pair_regions.dart';
import 'package:junqi_referee/services/region_quad.dart';

/// 构造一个轴对齐的测试区域；默认面积取 bbox 面积、长宽比为 1。
RegionQuad region(
  int minX,
  int minY,
  int maxX,
  int maxY, {
  int? area,
  double aspect = 1.0,
}) =>
    RegionQuad(
      [
        (minX.toDouble(), minY.toDouble()),
        (maxX.toDouble(), minY.toDouble()),
        (maxX.toDouble(), maxY.toDouble()),
        (minX.toDouble(), maxY.toDouble()),
      ],
      area ?? (maxX - minX) * (maxY - minY),
      aspect,
      minX,
      minY,
      maxX,
      maxY,
    );

Future<String?> allValid(RegionQuad _) async => '字';

void main() {
  test('两个相邻且相似的区域被选中', () async {
    final a = region(0, 0, 100, 100);
    final b = region(105, 0, 205, 100);
    final pair = await selectRegionPair([a, b], allValid);
    expect(pair, isNotNull);
    expect({pair!.a.minX, pair.b.minX}, {0, 105});
  });

  test('远处区域不参与配对', () async {
    final a = region(0, 0, 100, 100);
    final b = region(300, 300, 400, 400);
    expect(await selectRegionPair([a, b], allValid), isNull);
  });

  test('minRect 面积比超过 1.3 不配对', () async {
    final a = region(0, 0, 100, 100, area: 10000);
    final b = region(105, 0, 223, 118, area: 14000);
    expect(await selectRegionPair([a, b], allValid), isNull);
  });

  test('面积比用 minRect，不用连通域像素数', () async {
    final a = region(0, 0, 100, 100, area: 10000);
    final b = region(105, 0, 205, 100, area: 14000);
    expect(await selectRegionPair([a, b], allValid), isNotNull);
  });

  test('外形相同但内部像素数差异大仍配对（CAP3699 回归）', () async {
    final a = region(0, 0, 114, 78, area: 6032);
    final b = region(4, 80, 116, 157, area: 4528);
    final pair = await selectRegionPair([a, b], allValid);
    expect(pair, isNotNull);
  });

  test('长宽比差值超过 0.4 不配对', () async {
    final a = region(0, 0, 100, 100, aspect: 1.0);
    final b = region(105, 0, 205, 100, aspect: 1.5);
    expect(await selectRegionPair([a, b], allValid), isNull);
  });

  test('先校验 a，a 为空时不调用 b', () async {
    final a = region(0, 0, 100, 100);
    final b = region(105, 0, 205, 100);
    final calls = <int>[];
    final pair = await selectRegionPair([a, b], (r) async {
      calls.add(r.minX);
      return r.minX == a.minX ? null : '字';
    });
    expect(pair, isNull);
    expect(calls, [a.minX]);
  });

  test('多个候选取 score 最高（间距更小）的一对', () async {
    final a = region(0, 0, 100, 100);
    final near = region(101, 0, 201, 100);
    // 放在 a 左侧且与 near 相距很远，保证只有 a-near、a-far 两个候选
    final far = region(-109, 0, -9, 100);
    final pair = await selectRegionPair([a, near, far], allValid);
    expect(pair, isNotNull);
    expect({pair!.a.minX, pair.b.minX}, {0, 101});
  });

  test('pair by length width ratio only', () async {
    final a = region(0, 0, 120, 100, aspect: 1.2);
    final b = region(125, 0, 245, 100, aspect: 1.18);
    final pair = await selectRegionPair([a, b], allValid);
    expect(pair, isNotNull);
    expect(pair!.score, isA<double>());
  });
}
