import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/region_quad.dart';

void main() {
  test('intact right angle gives long/short sides for a full rectangle', () {
    final shape = RegionShape.fromPolygon(const [
      (0.0, 0.0),
      (100.0, 0.0),
      (100.0, 60.0),
      (0.0, 60.0),
    ]);
    expect(shape, isNotNull);
    expect(shape!.longSide, closeTo(100, 1));
    expect(shape.shortSide, closeTo(60, 1));
  });

  test('clipped pentagon still exposes the opposite intact right angle', () {
    // 100x60 rectangle with bottom-right corner cut by the image frame.
    final shape = RegionShape.fromPolygon(const [
      (0.0, 0.0),
      (100.0, 0.0),
      (100.0, 40.0),
      (80.0, 60.0),
      (0.0, 60.0),
    ]);
    expect(shape, isNotNull);
    expect(shape!.longSide, closeTo(100, 1));
    expect(shape.shortSide, closeTo(60, 1));
  });

  test('pair matching uses long/short ratios, not area', () {
    final a = RegionShape.fromPolygon(const [
      (0.0, 0.0),
      (100.0, 0.0),
      (100.0, 60.0),
      (0.0, 60.0),
    ])!;
    final b = RegionShape.fromPolygon(const [
      (0.0, 0.0),
      (100.0, 0.0),
      (100.0, 40.0),
      (80.0, 60.0),
      (0.0, 60.0),
    ])!;
    expect(regionShapesMatch(a, b), isTrue);
  });
}
