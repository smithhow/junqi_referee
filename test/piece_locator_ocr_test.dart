import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/piece_locator.dart';

/// 军衔判定必须与生产同口径、且**不对任何军衔特殊化**。
void main() {
  group('PieceLocator.hasValidRank', () {
    test('完整军衔 -> 有效', () {
      expect(PieceLocator.hasValidRank('排长'), isTrue);
      expect(PieceLocator.hasValidRank('司令'), isTrue);
      expect(PieceLocator.hasValidRank('营长'), isTrue);
      expect(PieceLocator.hasValidRank('工兵'), isTrue);
      expect(PieceLocator.hasValidRank('地雷'), isTrue);
      expect(PieceLocator.hasValidRank('军旗'), isTrue);
    });

    test('带噪但可清洗 -> 有效', () {
      expect(PieceLocator.hasValidRank('1营长'), isTrue);
      expect(PieceLocator.hasValidRank('军长!'), isTrue);
      expect(PieceLocator.hasValidRank('|师长'), isTrue);
    });

    test('空/纯噪 -> 无效', () {
      expect(PieceLocator.hasValidRank(''), isFalse);
      expect(PieceLocator.hasValidRank('X'), isFalse);
      expect(PieceLocator.hasValidRank('三'), isFalse);
      expect(PieceLocator.hasValidRank('口'), isFalse);
    });

    test('解析不出的单字 -> 无效', () {
      expect(PieceLocator.hasValidRank('长'), isFalse);
    });

    test('与生产同口径：单字关键词按既有映射解析（军 -> 军长）', () {
      // 依据 Global Constraint「与生产同口径」：本函数直接用 RankMapping.fromText，
      // 而它把单字关键词 '军' 映射为 Rank.general（军长）、'司'/'令' 映射为司令、'排' 映射为排长等。
      // 这是生产既有的「从含噪文本里救回军衔」机制（见 rank_mapping.dart 的 keywordToRank），
      // 本函数**不额外加严**——定位器的职责是"找到棋子"，过严的军衔解析会降低召回。
      expect(PieceLocator.hasValidRank('军'), isTrue);
      expect(PieceLocator.hasValidRank('司'), isTrue);
      expect(PieceLocator.hasValidRank('排'), isTrue);
    });

    test('超长含噪文本 -> 无效（与生产的 isValidTextForAnyRank 门一致）', () {
      // 少了 isValidTextForAnyRank 这道门，fromText 的子串匹配会把
      // '司令长' 救成 commander，与生产 ocr_processor.dart:324 的口径不符。
      expect(PieceLocator.hasValidRank('司令长'), isFalse);
      expect(PieceLocator.hasValidRank('排长长'), isFalse);
    });
  });
}
