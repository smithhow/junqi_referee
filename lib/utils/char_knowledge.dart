import 'package:flutter/foundation.dart';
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

    final result = <String>[];
    for (int i = 0; i < text.length; i++) {
      final c = text[i];
      final deduced = deduceFromSingleChar(c);
      if (deduced != null) {
        result.add(deduced.label);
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
