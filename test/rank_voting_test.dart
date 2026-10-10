import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/utils/rank_voting.dart';

void main() {
  group('voteRankFromTexts', () {
    test('精确匹配权重更高', () {
      // 3 次试次：1 次精确"营长"，2 次含噪"司长"(=军长)
      final votes = voteRankFromTexts(['营长', '司长', '司长']);
      expect(votes, Rank.battalionCommander,
          reason: '营长精确(weight3) 应胜过 司长×2(weight2×?见语义里');
    });

    test('多次尝试一致 -> 采纳', () {
      expect(voteRankFromTexts(['司令', '司令', '司令']), Rank.commander);
    });

    test('全是含噪且各不相同 -> 取票数最多者', () {
      // 排长 keyword（2 票）胜过营长 keyword（1 票）
      expect(voteRankFromTexts(['营', '排', '排']), Rank.platoonCommander);
    });

    test('空/全无效 -> unknown', () {
      expect(voteRankFromTexts([]), Rank.unknown);
      expect(voteRankFromTexts(['', 'xx']), Rank.unknown);
    });
  });
}