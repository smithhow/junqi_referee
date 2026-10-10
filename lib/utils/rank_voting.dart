import '../models/rank.dart';
import 'char_knowledge.dart';
import 'rank_mapping.dart';

/// 从多次 OCR 试次的候选文本中投票出一个军衔（与 ocr_processor 区域绑定同口径）。
///
/// 对每个试次里每个 candidate 文本：`cleaned = filterToKnownChars`，
/// `rk = fromText`（非 unknown 才投票）；`cleaned == rk.label` 记 3 分，否则记 1 分。
/// 取分高者；平局取先出现。
Rank voteRankFromTexts(Iterable<String> rawTexts) {
  final score = <Rank, int>{};
  for (final raw in rawTexts) {
    final cleaned = CharDeduction.filterToKnownChars(raw);
    if (cleaned.isEmpty) continue;
    if (!CharDeduction.isValidTextForAnyRank(cleaned)) continue;
    final rk = RankMapping.fromText(cleaned);
    if (rk == Rank.unknown) continue;
    score[rk] = (score[rk] ?? 0) + (cleaned == rk.label ? 3 : 1);
  }
  Rank? best;
  var bestScore = 0;
  for (final e in score.entries) {
    if (e.value > bestScore) {
      bestScore = e.value;
      best = e.key;
    }
  }
  return best ?? Rank.unknown;
}

/// 返回"投票胜出军衔"对应的最优原始文本（供 LocatedPiece.rawText 使用）。
///
/// 优先取清洗后恰好等于胜出军衔标签的原始文本；若没有，退回整个列表第一项。
String bestRawFromTexts(Iterable<String> rawTexts, Rank winner) {
  final preferExact = rawTexts
      .where((t) => CharDeduction.filterToKnownChars(t) == winner.label)
      .toList();
  return (preferExact.isEmpty ? rawTexts : preferExact).first;
}