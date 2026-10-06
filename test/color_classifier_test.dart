import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_classifier.dart';

import 'fixtures/flash_pixels.dart';

/// 把夹具里打包的 RGB int 还原成生产代码使用的 HSVColor。
List<HSVColor> toHsv(List<int> packed) {
  final out = <HSVColor>[];
  for (int i = 0; i + 2 < packed.length; i += 3) {
    out.add(HSVColor.fromRgb(packed[i], packed[i + 1], packed[i + 2]));
  }
  return out;
}

void main() {
  group('黄绿重叠区按 R/G 通道序判色（Bug-1a）', () {
    // Bug-1 证据：闪光灯下黄底被冲淡，H 漂到 45-70（Hsv 换算 40-58）、
    // S 掉到 0.5-0.7，R/G 仍在 1.10-1.25；同一张图同���盏灯下绿底 R/G 只有 0.2-0.5。
    // 旧规则用 G/B>2.5 && R/G<1.30 判绿，把冲淡黄底整片判成 green。
    test('冲淡后的黄底像素判为 yellow', () {
      final result = ColorClassifier.classify(toHsv(FlashPixels.CmdYellowBody));
      expect(result.winner, PieceColor.yellow,
          reason: '冲淡黄底必须判黄，不能落到 green/white');
    });

    test('同一张图同灯下的绿底像素仍判为 green', () {
      final result = ColorClassifier.classify(toHsv(FlashPixels.BatGreenBody));
      expect(result.winner, PieceColor.green,
          reason: 'R/G 判据不能把绿底误判成黄');
    });
  });

  group('闪光高光不冒充白底（Bug-1b）', () {
    // Bug-1 证据：司令左上角被闪光打成镜面高光（V>0.85 且 S<0.25），
    // 该群像素占全块 85% 票，把底色从 yellow 翻成 white。
    test('黄底的闪光高光被识别为闪光，底色取本体 yellow', () {
      final chromatic = toHsv(FlashPixels.CmdYellowBody);
      final highlight = toHsv(FlashPixels.CmdFlashGlare);
      expect(ColorClassifier.bodyColorUnderFlashWash(
          chromatic: chromatic, highlight: highlight), PieceColor.yellow,
          reason: '闪光冲淡像素不得把黄底翻成 white');
    });

    test('白底棋子：低饱和群是真白底，不得当成黄底的闪光', () {
      // 白底棋子里，低饱和群是"白底本体"，高饱和群是另一种颜料（此处取绿字）。
      final chromatic = toHsv(FlashPixels.BatGreenBody);
      final highlight = toHsv(FlashPixels.CmdFlashGlare);
      expect(ColorClassifier.bodyColorUnderFlashWash(
          chromatic: chromatic, highlight: highlight), isNull,
          reason: '色相不同的低饱和群是真白底，不能被当成闪光丢掉');
    });

    test('真白底像素仍判 white（白底判定本身不回归）', () {
      expect(ColorClassifier.classify(toHsv(FlashPixels.CmdFlashGlare)).winner,
          PieceColor.white);
    });
  });

  group('闪光判据的边界', () {
    // 已知歧义（**故意不断言**）：白底 + 暖色字（黄字）时，低饱和群是白底本体，
    // 本体群是黄字——"同色相"和"本体强暖"两个条件都成立，会被判成黄底。
    // 只靠像素统计无法与"被闪光冲淡的黄底"区分（两者的 S/R/G 分布几乎重合）。
    // 用户实际使用的配色是白底红字/蓝字，由下面的测试守住；
    // 若将来要支持白底黄字，需要引入"棋子合法配色表"来消歧（见 HANDOFF）。
    test('暖色低饱和群 + 暖色本体 => 判为黄底被闪光冲淡', () {
      final warm = <HSVColor>[
        for (final rgb in FlashPixels.WarmWashedPlate)
          HSVColor.fromRgb(rgb[0], rgb[1], rgb[2]),
      ];
      final chromatic = toHsv(FlashPixels.CmdYellowBody);
      expect(ColorClassifier.bodyColorUnderFlashWash(
          chromatic: chromatic, highlight: warm), PieceColor.yellow);
    });

    test('冷色低饱和群 + 冷色本体 => 判为绿底被闪光冲淡', () {
      final cool = <HSVColor>[
        for (final rgb in FlashPixels.CoolWashedPlate)
          HSVColor.fromRgb(rgb[0], rgb[1], rgb[2]),
      ];
      final chromatic = toHsv(FlashPixels.BatGreenBody);
      expect(ColorClassifier.bodyColorUnderFlashWash(
          chromatic: chromatic, highlight: cool), PieceColor.green);
    });
  });

  group('白底棋子保护：白底红字 / 白底蓝字不得被当成被冲淡的彩底', () {
    // 军棋没有统一配色，用户实际用的是【白底 + 红字】。
    // 红字和黄底在通道序上同为暖向（R>G），只看"R>G 占比"会把白底红字
    // 误判成"黄底被闪光冲淡"。区分靠**色相带**：实测黄底暖子群色相 37.9~48.7
    // （黄带 15~80），红字色相 2.4（红带），两者不重叠。
    test('白底红字：红字本体 + 中性白底 => 不判为闪光，返回 null', () {
      final red = <HSVColor>[
        for (final rgb in FlashPixels.RedText)
          HSVColor.fromRgb(rgb[0], rgb[1], rgb[2]),
      ];
      final neutral = <HSVColor>[
        for (final rgb in FlashPixels.NeutralWhitePlate)
          HSVColor.fromRgb(rgb[0], rgb[1], rgb[2]),
      ];
      expect(ColorClassifier.bodyColorUnderFlashWash(
          chromatic: red, highlight: neutral), isNull,
          reason: '红字不是黄底，白底必须保留为 white');
    });

    test('红带是跨 0 的环绕区间 [340,360)∪[0,15)，必须能统计到', () {
      // 回归测试：曾把 redHueBand 写成 (340, 15) 而 _bandShare 用
      // `h < lo || h >= hi` 判"不在带内"，导致环绕区间永远匹配不上、
      // redEv 恒为 0，红/蓝守卫变成死代码（白底红字被误判成黄底）。
      final red = <HSVColor>[
        for (final rgb in FlashPixels.RedText)
          HSVColor.fromRgb(rgb[0], rgb[1], rgb[2]),
      ];
      final d = ColorClassifier.flashWashDiagnostics(
          chromatic: red, highlight: red);
      expect(d.redEv, greaterThan(0.5),
          reason: '红字像素的红色带占比必须能统计到（实际 ${d.redEv}）');
    });

    test('白底蓝字：蓝字本体 + 中性白底 => 不判为闪光，返回 null', () {
      final blue = <HSVColor>[
        for (final rgb in FlashPixels.BlueText)
          HSVColor.fromRgb(rgb[0], rgb[1], rgb[2]),
      ];
      final neutral = <HSVColor>[
        for (final rgb in FlashPixels.NeutralWhitePlate)
          HSVColor.fromRgb(rgb[0], rgb[1], rgb[2]),
      ];
      expect(ColorClassifier.bodyColorUnderFlashWash(
          chromatic: blue, highlight: neutral), isNull,
          reason: '蓝字不是绿底，白底必须保留为 white');
    });
  });
}
