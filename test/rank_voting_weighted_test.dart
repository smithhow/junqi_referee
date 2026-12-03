import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/utils/rank_voting.dart';

void main() {
  group('voteRankFromCandidates', () {
    test('高置信 exact 压过低置信噪声', () {
      final votes = [
        RankVote('营长', confidence: 0.9, shrinkRatio: 0.0),
        RankVote('营长', confidence: 0.9, shrinkRatio: 0.0),
        RankVote('连长', confidence: 0.2, shrinkRatio: 0.25),
      ];
      expect(voteRankFromCandidates(votes), Rank.battalionCommander);
    });

    test('低置信 exact 输给多次中置信 exact', () {
      final votes = [
        RankVote('营长', confidence: 0.3, shrinkRatio: 0.0),
        RankVote('连长', confidence: 0.9, shrinkRatio: 0.0),
        RankVote('连长', confidence: 0.9, shrinkRatio: 0.0),
      ];
      expect(voteRankFromCandidates(votes), Rank.companyCommander);
    });

    test('大收缩比试次降权', () {
      // 同为 exact/同置信，shrink 大的权重更低
      final votes = [
        RankVote('营长', confidence: 0.9, shrinkRatio: 0.25),
        RankVote('连长', confidence: 0.9, shrinkRatio: 0.0),
      ];
      expect(voteRankFromCandidates(votes), Rank.companyCommander);
    });

    test('空/全无效 -> unknown', () {
      expect(voteRankFromCandidates([]), Rank.unknown);
      expect(
          voteRankFromCandidates([
            RankVote('', confidence: 1.0),
            RankVote('xx', confidence: 1.0),
          ]),
          Rank.unknown);
    });
  });

  group('voteRankFromTexts 委托', () {
    test('委托等价旧行为', () {
      expect(voteRankFromTexts(['营长', '营长', '连长']), Rank.battalionCommander);
    });

    test('委托保留旧 3/1 语义与平局取先', () {
      expect(voteRankFromTexts(['营长', '司长', '司长']), Rank.battalionCommander);
      expect(voteRankFromTexts(['营', '排', '排']), Rank.platoonCommander);
      expect(voteRankFromTexts([]), Rank.unknown);
    });
  });
}
