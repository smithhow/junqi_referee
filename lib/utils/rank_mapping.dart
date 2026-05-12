import '../models/rank.dart';

/// 汉字 → Rank 映射表
/// 覆盖常见军棋棋子的汉字表示
class RankMapping {
  RankMapping._();

  static const Map<String, Rank> _charToRank = {
    '司令': Rank.commander,
    '军长': Rank.general,
    '师长': Rank.divisionCommander,
    '旅长': Rank.brigadeCommander,
    '团长': Rank.regimentCommander,
    '营长': Rank.battalionCommander,
    '连长': Rank.companyCommander,
    '排长': Rank.platoonCommander,
    '工兵': Rank.engineer,
    '炸弹': Rank.bomb,
    '地雷': Rank.landmine,
    '军旗': Rank.flag,
  };

  /// 将 OCR 识别的汉字转换为 Rank
  /// [text] OCR 识别出的文本，可能包含多余字符或噪声
  static Rank fromText(String text) {
    // 先尝试精确匹配
    final trimmed = text.trim();
    if (_charToRank.containsKey(trimmed)) {
      return _charToRank[trimmed]!;
    }

    // 尝试子串匹配（OCR 可能识别出多余字符）
    for (final entry in _charToRank.entries) {
      if (trimmed.contains(entry.key) || entry.key.contains(trimmed)) {
        return entry.value;
      }
    }

    // 单字匹配（有些棋子可能只识别出一个字）
    // 司→司令, 军→军长, 师→师长, 旅→旅长, 团→团长
    // 营→营长, 连→连长, 排→排长, 工→工兵
    // 炸→炸弹, 地→地雷, 旗→军旗
    const singleCharMap = <String, Rank>{
      '司': Rank.commander,
      '军': Rank.general,
      '师': Rank.divisionCommander,
      '旅': Rank.brigadeCommander,
      '团': Rank.regimentCommander,
      '营': Rank.battalionCommander,
      '连': Rank.companyCommander,
      '排': Rank.platoonCommander,
      '工': Rank.engineer,
      '炸': Rank.bomb,
      '地': Rank.landmine,
      '旗': Rank.flag,
    };

    if (trimmed.length == 1 && singleCharMap.containsKey(trimmed)) {
      return singleCharMap[trimmed]!;
    }

    return Rank.unknown;
  }
}
