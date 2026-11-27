import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/region_quad.dart';

List<(double, double)> rect(double cx, double cy, double w, double h,
    double deg) {
  final a = deg * math.pi / 180;
  final ux = math.cos(a), uy = math.sin(a);
  final vx = -uy, vy = ux;
  final hw = w / 2, hh = h / 2;
  return [
    (cx - ux * hw - vx * hh, cy - uy * hw - vy * hh),
    (cx + ux * hw - vx * hh, cy + uy * hw - vy * hh),
    (cx + ux * hw + vx * hh, cy + uy * hw + vy * hh),
    (cx - ux * hw + vx * hh, cy - uy * hw + vy * hh),
  ];
}

void main() {
  test('tilt is the long-side angle', () {
    for (final deg in [-80, -30, 0, 15, 45, 80]) {
      final q = rect(100, 100, 120, 70, deg.toDouble());
      final got = quadTiltDegrees(q);
      var d = (got - deg).abs();
      d = math.min(d, 180 - d);
      expect(d, lessThan(0.01), reason: 'deg=$deg got=$got');
    }
  });

  test('long side wins even when listed short side first', () {
    final q = rect(100, 100, 60, 120, 30);
    var got = quadTiltDegrees(q);
    var d = (got - 30).abs();
    d = math.min(d, math.min((got + 60).abs(), 180 - d));
    expect(d, lessThan(0.01));
  });
}
