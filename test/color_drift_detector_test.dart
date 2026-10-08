import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_classifier.dart';
import 'package:junqi_referee/services/piece_drift.dart';

void main() {
  const p = DriftParams(
      ar: 0.6, br: 120.0, ag: 0.6, bg: 120.0, ab: 0.6, bb: 120.0);

  HSVColor forward(int r, int g, int b) {
    int f(int v, double a, double bb) => (a * v + bb).round().clamp(0, 255);
    return HSVColor.fromRgb(f(r, p.ar, p.br), f(g, p.ag, p.bg), f(b, p.ab, p.bb));
  }

  test('反漂移后 classify 回到真实色（接入 color_detector 的预期行为）', () {
    final cases = <(int, int, int, PieceColor)>[
      (245, 245, 245, PieceColor.white),
      (220, 190, 40, PieceColor.yellow),
      (0, 130, 70, PieceColor.green),
      (20, 60, 200, PieceColor.blue),
      (190, 30, 30, PieceColor.red),
      (30, 30, 30, PieceColor.black),
    ];
    for (final (r, g, b, want) in cases) {
      final cap = forward(r, g, b);
      if (ColorDrift.isSaturatedOrClipped(cap)) continue; // 反光类样本不在本测试范围
      final back = ColorDrift.deDrift(cap, params: p);
      final winner = ColorClassifier.classify([back]).winner;
      expect(winner, want,
          reason: '真实($r,$g,$b)→漂移→反漂移后应归 $want，实际 $winner');
    }
  });
}
