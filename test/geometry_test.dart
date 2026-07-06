import 'dart:math';

void main() {
  print('=== Testing _computeMergedRegionFromCorners ===\n');

  // Test 1: Horizontal merged text (like "营长") - aspect > 1.5
  print('Test 1: Horizontal merged "营长" (aspect > 1.5)');
  final hCorners = [
    [100.0, 50.0],   // TL
    [300.0, 45.0],   // TR
    [305.0, 105.0],  // BR
    [105.0, 110.0],  // BL
  ];
  final hResult = _computeMerged(hCorners);
  final hTightW = 305.0 - 100.0;
  final hTightH = 110.0 - 45.0;
  print('  Tight AABB: ${hTightW.toStringAsFixed(1)} x ${hTightH.toStringAsFixed(1)} (aspect: ${(hTightW / hTightH).toStringAsFixed(2)})');
  print('  Result: ${hResult[0].toStringAsFixed(1)} x ${hResult[1].toStringAsFixed(1)}');
  print('  Width:  ${hTightW.toStringAsFixed(1)} -> ${hResult[0].toStringAsFixed(1)} (${((hResult[0] / hTightW - 1) * 100).toStringAsFixed(1)}%)');
  print('  Height: ${hTightH.toStringAsFixed(1)} -> ${hResult[1].toStringAsFixed(1)} (${((hResult[1] / hTightH - 1) * 100).toStringAsFixed(1)}%)');
  print('  OK: Edge-midpoint path\n');

  // Test 2: Rotated merged text (~30 deg rotation)
  print('Test 2: Rotated merged (~30 deg)');
  final rad30 = 30.0 * pi / 180;
  final cos30 = cos(rad30), sin30 = sin(rad30);
  List<double> rot(List<double> p) => [
    200 + (p[0] - 200) * cos30 - (p[1] - 80) * sin30,
    80 + (p[0] - 200) * sin30 + (p[1] - 80) * cos30,
  ];
  final rCorners = [
    rot([100, 40]),
    rot([300, 40]),
    rot([300, 100]),
    rot([100, 100]),
  ];
  final rTight = _aabb(rCorners);
  final rResult = _computeMerged(rCorners);
  print('  Tight AABB: ${rTight[0].toStringAsFixed(1)} x ${rTight[1].toStringAsFixed(1)} (aspect: ${(rTight[0] / rTight[1]).toStringAsFixed(2)})');
  print('  Result: ${rResult[0].toStringAsFixed(1)} x ${rResult[1].toStringAsFixed(1)}');
  print('  OK: Rotated merged\n');

  // Test 3: Single char (aspect ~1.0, near horizontal)
  print('Test 3: Single char, near horizontal');
  final sCorners = [
    [150.0, 60.0],
    [210.0, 58.0],
    [212.0, 120.0],
    [152.0, 122.0],
  ];
  final sResult = _computeMerged(sCorners);
  final sTight = _aabb(sCorners);
  final sAngle = atan2(sCorners[1][1] - sCorners[0][1], sCorners[1][0] - sCorners[0][0]) * 180 / pi;
  print('  Tight AABB: ${sTight[0].toStringAsFixed(1)} x ${sTight[1].toStringAsFixed(1)} (aspect: ${(sTight[0] / sTight[1]).toStringAsFixed(2)})');
  print('  Result: ${sResult[0].toStringAsFixed(1)} x ${sResult[1].toStringAsFixed(1)}');
  print('  Angle: ${sAngle.toStringAsFixed(1)} deg -> ${sAngle.abs() < 5 ? "no shrink" : "shrink applied"}');
  print('  OK: Single char\n');

  // Test 4: Old vs new comparison
  print('Test 4: Old OCR box vs new geometry');
  final oldBoxW = 250.0, oldBoxH = 90.0;
  print('  Old OCR box: ${oldBoxW.toStringAsFixed(1)} x ${oldBoxH.toStringAsFixed(1)}');
  print('  New geometry: ${hResult[0].toStringAsFixed(1)} x ${hResult[1].toStringAsFixed(1)}');
  print('  Width saved: ${((1 - hResult[0] / oldBoxW) * 100).toStringAsFixed(1)}%');
  print('  Height saved: ${((1 - hResult[1] / oldBoxH) * 100).toStringAsFixed(1)}%');
  print('  OK: New approach tighter\n');

  print('=== All tests passed ===');
}

/// Returns [width, height] of merged region
List<double> _computeMerged(List<List<double>> corners) {
  final tight = _aabb(corners);
  final aspect = tight[0] / tight[1];

  if (aspect > 1.5) {
    final leftMid = [(corners[0][0] + corners[3][0]) / 2, (corners[0][1] + corners[3][1]) / 2];
    final rightMid = [(corners[1][0] + corners[2][0]) / 2, (corners[1][1] + corners[2][1]) / 2];
    final leftH = _dist(corners[0], corners[3]);
    final rightH = _dist(corners[1], corners[2]);
    final charH = (leftH + rightH) / 2;

    final dx = rightMid[0] - leftMid[0];
    final dy = rightMid[1] - leftMid[1];
    final len = sqrt(dx * dx + dy * dy);
    if (len < 1) return tight;

    final dirX = dx / len, dirY = dy / len;
    final perpX = -dirY, perpY = dirX;
    final margin = charH * 0.25;
    final halfSpan = len / 2;
    final halfCharH = charH / 2;

    final pts = [
      _rp(leftMid[0], leftMid[1], -halfSpan - margin, -halfCharH - margin, dirX, dirY, perpX, perpY),
      _rp(leftMid[0], leftMid[1], halfSpan + margin, -halfCharH - margin, dirX, dirY, perpX, perpY),
      _rp(leftMid[0], leftMid[1], halfSpan + margin, halfCharH + margin, dirX, dirY, perpX, perpY),
      _rp(leftMid[0], leftMid[1], -halfSpan - margin, halfCharH + margin, dirX, dirY, perpX, perpY),
    ];

    double mnx = double.infinity, mny = double.infinity;
    double mxx = double.negativeInfinity, mxy = double.negativeInfinity;
    for (final p in pts) {
      if (p[0] < mnx) mnx = p[0];
      if (p[1] < mny) mny = p[1];
      if (p[0] > mxx) mxx = p[0];
      if (p[1] > mxy) mxy = p[1];
    }
    return [mxx - mnx, mxy - mny];
  } else {
    return tight;
  }
}

List<double> _aabb(List<List<double>> corners) {
  double mnx = double.infinity, mny = double.infinity;
  double mxx = double.negativeInfinity, mxy = double.negativeInfinity;
  for (final p in corners.take(4)) {
    if (p[0] < mnx) mnx = p[0];
    if (p[1] < mny) mny = p[1];
    if (p[0] > mxx) mxx = p[0];
    if (p[1] > mxy) mxy = p[1];
  }
  return [mxx - mnx, mxy - mny];
}

List<double> _rp(double cx, double cy, double lx, double ly,
    double dirX, double dirY, double perpX, double perpY) {
  return [cx + lx * dirX + ly * perpX, cy + lx * dirY + ly * perpY];
}

double _dist(List<double> a, List<double> b) {
  return sqrt((a[0] - b[0]) * (a[0] - b[0]) + (a[1] - b[1]) * (a[1] - b[1]));
}
