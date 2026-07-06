import 'dart:ui' show Rect, Offset;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/utils/text_region_utils.dart';

void main() {
  group('computeTightTextRegion', () {
    test('45° rotated text gets tighter rect', () {
      final cornerPoints = [
        Offset(50, 30),
        Offset(30, 50),
        Offset(60, 80),
        Offset(80, 60),
      ];
      final result = computeTightTextRegion(
        Rect.fromLTRB(20, 20, 90, 90),
        cornerPoints,
      );
      expect(result.left, closeTo(30, 1));
      expect(result.top, closeTo(30, 1));
      expect(result.right, closeTo(80, 1));
      expect(result.bottom, closeTo(80, 1));
      expect(result.width * result.height, lessThan(70.0 * 70.0));
    });

    test('null cornerPoints returns original rect', () {
      final result = computeTightTextRegion(
        Rect.fromLTRB(30, 20, 150, 60),
        null,
      );
      expect(result, equals(Rect.fromLTRB(30, 20, 150, 60)));
    });
  });

  group('getTextRotationAngle', () {
    test('45° rotated corner points returns angle', () {
      final cornerPoints = [
        Offset(40, 20),
        Offset(80, 40),
        Offset(70, 70),
        Offset(30, 50),
      ];
      final angle = getTextRotationAngle(cornerPoints);
      expect(angle, closeTo(26.565, 1));
    });

    test('null cornerPoints returns 0', () {
      expect(getTextRotationAngle(null), equals(0.0));
    });
  });
}
