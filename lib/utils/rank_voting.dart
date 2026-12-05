import '../models/rank.dart';
import 'char_knowledge.dart';
import 'rank_mapping.dart';

/// 一次 OCR 试次里的候选文本，附带置信度与裁切收缩比，供加权投票使用。
class RankVote {
  final String text;
  final double confidence;
  final double shrinkRatio;
  const RankVote(this.text,
      {this.confidence = 1.0, this.shrinkRatio = 0.0});
}

/// 按置信度/收缩比加权的军衔投票。
///
/// 每个有效候选基础分 `cleaned == rk.label ? 3 : 1`，再乘置信度因子
/// `(0.5 + 0.5 * confidence)` 与收缩比惩罚因子 `(1.0 - 0.5 * shrinkRatio)`。
/// 取分高者；平局取先插入（Map 保持插入序）。
Rank voteRankFromCandidates(List<RankVote> votes) {
  final score = <Rank, double>{};
  for (final v in votes) {
    final cleaned = CharDeduction.filterToKnownChars(v.text);
    if (cleaned.isEmpty || !CharDeduction.isValidTextForAnyRank(cleaned)) {
      continue;
    }
    final rk = RankMapping.fromText(cleaned);
    if (rk == Rank.unknown) continue;
    final base = cleaned == rk.label ? 3.0 : 1.0;
    final w = base * (0.5 + 0.5 * v.confidence) * (1.0 - 0.5 * v.shrinkRatio);
    score[rk] = (score[rk] ?? 0) + w;
  }
  Rank? best;
  var bestS = 0.0;
  for (final e in score.entries) {
    if (e.value > bestS) {
      bestS = e.value;
      best = e.key;
    }
  }
  return best ?? Rank.unknown;
}

/// 从多次 OCR 试次的候选文本中投票出一个军衔（与 ocr_processor 区域绑定同口径）。
///
/// 对每个试次里每个 candidate 文本：`cleaned = filterToKnownChars`，
/// `rk = fromText`（非 unknown 才投票）；`cleaned == rk.label` 记 3 分，否则记 1 分。
/// 取分高者；平局取先出现。
///
/// 旧签名保留：委托加权版，conf=1.0/shrink=0.0 时权重 = base(3/1)，
/// 与旧的 int 3/1 计分、平局取先出现完全等价（ocr_processor.dart 行为不变）。
Rank voteRankFromTexts(Iterable<String> rawTexts) =>
    voteRankFromCandidates([for (final t in rawTexts) RankVote(t)]);

/// 返回"投票胜出军衔"对应的最优原始文本（供 LocatedPiece.rawText 使用）。
///
/// 优先取清洗后恰好等于胜出军衔标签的原始文本；若没有，退回整个列表第一项。
String bestRawFromTexts(Iterable<String> rawTexts, Rank winner) {
  final preferExact = rawTexts
      .where((t) => CharDeduction.filterToKnownChars(t) == winner.label)
      .toList();
  return (preferExact.isEmpty ? rawTexts : preferExact).first;
}