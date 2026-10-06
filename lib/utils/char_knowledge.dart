import '../models/rank.dart';

class CharDeduction {
  CharDeduction._();

  static const Set<String> allCharacters = {
    '司', '令', '军', '长', '师', '旅', '团', '营', '连', '排',
    '工', '兵', '炸', '弹', '地', '雷', '旗',
  };

  static final Map<String, Rank> _singleCharToRank = {
    '司': Rank.commander,
    '令': Rank.commander,
    '师': Rank.divisionCommander,
    '旅': Rank.brigadeCommander,
    '团': Rank.regimentCommander,
    '营': Rank.battalionCommander,
    '连': Rank.companyCommander,
    '排': Rank.platoonCommander,
    '工': Rank.engineer,
    '兵': Rank.engineer,
    '炸': Rank.bomb,
    '弹': Rank.bomb,
    '地': Rank.landmine,
    '雷': Rank.landmine,
    '旗': Rank.flag,
  };

  static Rank? deduceFromSingleChar(String c) {
    if (c.length != 1) return null;
    return _singleCharToRank[c];
  }

  static bool isValidTextForAnyRank(String text) {
    if (text.isEmpty) return false;
    // 所有军衔标签均为 2 字。长度 >2 只可能是跨子/缺字合并产生的噪声
    // （如 "长连长"、"营长长"、"长营长"），不得视为合法军衔——
    // 否则会被 RankMapping 的 contains 子串命中，错误归类（2026-09-27 连长/营长互换）。
    if (text.length > 2) return false;
    for (final rank in allRanks) {
      final label = rank.label;
      bool allCharsMatch = true;
      for (int i = 0; i < text.length; i++) {
        if (!label.contains(text[i])) {
          allCharsMatch = false;
          break;
        }
      }
      if (allCharsMatch) return true;
    }
    return false;
  }

  /// Filter text to only keep known 17 Junqi characters.
  /// Removes OCR noise: digits, punctuation, non-17-set chars.
  static String filterToKnownChars(String text) {
    final buf = StringBuffer();
    for (final c in text.split('')) {
      if (allCharacters.contains(c)) {
        buf.write(c);
      }
    }
    return buf.toString();
  }

  static List<String> splitMergedText(String text) {
    if (isValidTextForAnyRank(text)) {
      return [text];
    }

    // 贪心最长匹配：把合并文本拆成若干"有效军衔"，每个子块对应一颗棋子。
    // 例如 "营长司令" -> ["营长","司令"]，而不是按单字返回
    // ["营长","营长","司令","司令"]（后者会导致重复子块、elementCorners 错位）。
    final result = <String>[];
    int i = 0;
    while (i < text.length) {
      String? best;
      for (final rank in allRanks) {
        final label = rank.label;
        if (i + label.length <= text.length &&
            text.substring(i, i + label.length) == label) {
          if (best == null || label.length > best.length) best = label;
        }
      }
      if (best != null) {
        result.add(best);
        i += best.length;
      } else {
        // 整标签匹配失败：尝试单字推断，补全为完整军衔。
        // 例如 "司营" -> 司→司令，营→营长。
        final char = text[i];
        final rank = _singleCharToRank[char];
        if (rank != null) {
          result.add(rank.label);
          i++;
        } else {
          // 遇到无法识别的字符，跳过避免死循环
          i++;
        }
      }
    }

    return result.isNotEmpty ? result : [text];
  }

  static Set<String> getCharacterSetForRank(Rank r) {
    return r.label.split('').toSet();
  }

  static List<Rank> get allRanks {
    return Rank.values.where((r) => r != Rank.unknown).toList();
  }
}
