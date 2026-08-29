import 'dart:ui' show Rect, Offset, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/utils/text_region_utils.dart';

void main() {
  group('computeTextRegionFromGeometry', () {
    test('two sibling boxes merged into one scan area', () {
      final result = computeTextRegionFromGeometry(
        Rect.fromLTRB(100, 100, 200, 160),
        null,
        siblingTextRegions: [Rect.fromLTRB(210, 100, 310, 160)],
      );
      expect(result.scanArea, equals(Rect.fromLTRB(100, 100, 310, 160)));
      expect(result.charCenter1, equals(Offset(150, 130)));
      expect(result.charCenter2, equals(Offset(260, 130)));
    });

    test('8 corner points build bounding rect and two centers', () {
      final corners = [
        Offset(50, 30), Offset(30, 50), Offset(60, 80), Offset(80, 60),
        Offset(120, 40), Offset(140, 50), Offset(150, 90), Offset(130, 100),
      ];
      final result = computeTextRegionFromGeometry(
        Rect.fromLTRB(20, 20, 90, 90),
        corners,
      );
      expect(result.scanArea, equals(Rect.fromLTRB(30, 30, 150, 100)));
      expect(result.charCenter1, equals(Offset(55, 55)));
      expect(result.charCenter2, equals(Offset(135, 70)));
    });

    test('4 corner points build bounding rect without centers', () {
      final corners = [
        Offset(40, 20), Offset(80, 40), Offset(70, 70), Offset(30, 50),
      ];
      final result = computeTextRegionFromGeometry(
        Rect.fromLTRB(10, 10, 100, 100),
        corners,
      );
      expect(result.scanArea, equals(Rect.fromLTRB(30, 20, 80, 70)));
      expect(result.charCenter1, isNull);
      expect(result.charCenter2, isNull);
    });

    test('null geometry falls back to primary box', () {
      final result = computeTextRegionFromGeometry(
        Rect.fromLTRB(20, 20, 90, 90),
        null,
      );
      expect(result.scanArea, equals(Rect.fromLTRB(20, 20, 90, 90)));
    });

    test('scan area is clamped to image bounds', () {
      final result = computeTextRegionFromGeometry(
        Rect.fromLTRB(-10, -10, 500, 500),
        null,
        imageSize: Size(400, 300),
      );
      expect(result.scanArea, equals(Rect.fromLTRB(0, 0, 400, 300)));
    });
  });

  group('expandRect', () {
    test('expands each side by ratio', () {
      final result = expandRect(Rect.fromLTRB(100, 100, 200, 200), 0.2);
      expect(result, equals(Rect.fromLTRB(80, 80, 220, 220)));
    });

    test('clamps to image bounds when imageSize provided', () {
      final result = expandRect(
        Rect.fromLTRB(90, 90, 200, 200),
        0.5,
        imageSize: Size(150, 150),
      );
      expect(result, equals(Rect.fromLTRB(35, 35, 150, 150)));
    });
  });

  group('shrinkRect', () {
    test('shrinks each side by ratio', () {
      final result = shrinkRect(Rect.fromLTRB(100, 100, 200, 200), 0.1);
      expect(result, equals(Rect.fromLTRB(110, 110, 190, 190)));
    });

    test('returns original rect when shrunk size too small', () {
      final result = shrinkRect(Rect.fromLTRB(100, 100, 110, 110), 0.1);
      expect(result, equals(Rect.fromLTRB(100, 100, 110, 110)));
    });
  });

  group('gapBetweenRects', () {
    test('returns x-gap between left and right rects', () {
      final result = gapBetweenRects(
        Rect.fromLTRB(100, 100, 200, 160),
        Rect.fromLTRB(220, 100, 320, 160),
      );
      expect(result, equals(Rect.fromLTRB(200, 100, 220, 160)));
    });

    test('returns null when no y overlap', () {
      final result = gapBetweenRects(
        Rect.fromLTRB(100, 100, 200, 150),
        Rect.fromLTRB(220, 160, 320, 220),
      );
      expect(result, isNull);
    });

    test('returns null when rects overlap', () {
      final result = gapBetweenRects(
        Rect.fromLTRB(100, 100, 200, 160),
        Rect.fromLTRB(150, 100, 320, 160),
      );
      expect(result, isNull);
    });
  });

  group('midpointBetween', () {
    test('returns midpoint of two centers', () {
      final result = midpointBetween(
        Rect.fromLTRB(100, 100, 200, 160),
        Rect.fromLTRB(220, 140, 320, 200),
      );
      expect(result, equals(Offset(210, 150)));
    });
  });

  group('likelySamePiece', () {
    test('overlapping y with small x gap is same piece', () {
      final a = Rect.fromLTRB(100, 100, 200, 160);
      final b = Rect.fromLTRB(210, 100, 310, 160);
      expect(likelySamePiece(a, b), isTrue);
    });

    test('large x gap is not same piece', () {
      final a = Rect.fromLTRB(100, 100, 200, 160);
      final b = Rect.fromLTRB(500, 100, 600, 160);
      expect(likelySamePiece(a, b), isFalse);
    });

    test('no y overlap is not same piece', () {
      final a = Rect.fromLTRB(100, 100, 200, 160);
      final b = Rect.fromLTRB(150, 300, 250, 360);
      expect(likelySamePiece(a, b), isFalse);
    });
  });

  group('clipToOwnSide', () {
    test('vertical seam clips region to left side', () {
      final result = clipToOwnSide(
        Rect.fromLTRB(50, 0, 350, 300),
        Offset(150, 150),
        Offset(200, 150),
      );
      expect(result, equals(Rect.fromLTRB(50, 0, 200, 300)));
    });

    test('horizontal seam clips region to top side', () {
      final result = clipToOwnSide(
        Rect.fromLTRB(0, 50, 300, 350),
        Offset(150, 150),
        Offset(150, 200),
      );
      expect(result, equals(Rect.fromLTRB(0, 50, 300, 200)));
    });

    test('returns original region when seam equals center', () {
      final result = clipToOwnSide(
        Rect.fromLTRB(50, 0, 350, 300),
        Offset(200, 150),
        Offset(200, 150),
      );
      expect(result, equals(Rect.fromLTRB(50, 0, 350, 300)));
    });
  });
}
