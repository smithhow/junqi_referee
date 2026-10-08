import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/color_classifier.dart';
import 'package:junqi_referee/services/piece_drift.dart';

void main() {
  const p = DriftParams(ar: 0.6, br: 120.0, ag: 0.6, bg: 120.0, ab: 0.6, bb: 120.0);

  HSVColor forward(int r, int g, int b) {
    int f(int v, double a, double bb) => (a * v + bb).round().clamp(0, 255);
    return HSVColor.fromRgb(f(r, p.ar, p.br), f(g, p.ag, p.bg), f(b, p.ab, p.bb));
  }

  group('deDrift', () {
    test('反漂移 是 正漂移的逆（闭环还原）', () {
      expect(ColorDrift.deDrift(forward(20, 20, 20), params: p).r, closeTo(20, 6));
      expect(ColorDrift.deDrift(forward(0, 130, 70), params: p).g, closeTo(130, 8));
    });

    test('真绿经正漂移+反漂移回到绿带（绿→蓝偏移被抵消）', () {
      final back = ColorDrift.deDrift(forward(0, 130, 70), params: p);
      expect(back.h, inInclusiveRange(80, 190), reason: '实际 h=${back.h}');
    });

    test('真白经正漂移+反漂移回中性（高亮、低饱和）', () {
      final back = ColorDrift.deDrift(forward(245, 245, 245), params: p);
      expect(back.v, greaterThan(0.7));
      expect(back.s, lessThan(0.1));
    });
  });

  group('isSaturatedOrClipped', () {
    test('带色相且夹断的像素被标出（疑反光/脏污，不可靠反漂移）', () {
      expect(ColorDrift.isSaturatedOrClipped(HSVColor.fromRgb(255, 230, 120)), isTrue);
      expect(ColorDrift.isSaturatedOrClipped(HSVColor.fromRgb(255, 250, 200)), isTrue);
    });
    test('中性亮像素不标出（白字/白底必须保留）', () {
      expect(ColorDrift.isSaturatedOrClipped(HSVColor.fromRgb(250, 250, 250)), isFalse);
    });
    test('正常彩色不标出', () {
      expect(ColorDrift.isSaturatedOrClipped(HSVColor.fromRgb(200, 180, 100)), isFalse);
    });
  });

  group('inDomain', () {
    test('亮像素在所有截距之上 → 在有效域内', () {
      expect(ColorDrift.inDomain(forward(245, 245, 245), params: p), isTrue);
    });
    test('暗于截距的暗墨迹 → 不在有效域内', () {
      expect(ColorDrift.inDomain(HSVColor.fromRgb(30, 30, 30), params: p), isFalse);
      expect(ColorDrift.inDomain(HSVColor.fromRgb(57, 80, 64), params: p), isFalse);
    });
  });
}
