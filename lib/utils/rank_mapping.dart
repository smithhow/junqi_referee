import 'package:flutter/foundation.dart';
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
    debugPrint('RankMapping.fromText called with: "$text"');
    
    // 先尝试精确匹配
    final trimmed = text.trim();
    if (_charToRank.containsKey(trimmed)) {
      debugPrint('RankMapping: exact match found: $trimmed');
      return _charToRank[trimmed]!;
    }

    // 尝试子串匹配（OCR 可能识别出多余字符）
    for (final entry in _charToRank.entries) {
      if (trimmed.contains(entry.key) || entry.key.contains(trimmed)) {
        debugPrint('RankMapping: substring match: $trimmed contains ${entry.key}');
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
      debugPrint('RankMapping: single char match: $trimmed');
      return singleCharMap[trimmed]!;
    }

    // 模糊匹配：OCR可能有编码问题，尝试基于乱码特征匹配
    // 鍐涢暱 → 连长, 甯堥暱 → 营长, 宸ュ叺 → 工兵
    // 閾佸皵 → 司令, 鍐抽暱 → 军长, 甯傞暱 → 师长
    // 鍥介暱 → 旅长, 銆岄暱H → 团长 (OCR乱码)
    final fuzzyMap = <String, Rank>{
      '鍐涢暱': Rank.companyCommander,   // 连长
      '甯堥暱': Rank.battalionCommander, // 营长
      '宸ュ叺': Rank.engineer,           // 工兵
      '鍖呭皵': Rank.commander,          // 司令
      '鍐抽暱': Rank.general,            // 军长
      '甯傞暱': Rank.divisionCommander,  // 师长
      '鏃犵嚎': Rank.bomb,              // 炸弹
      '鍦伴収': Rank.landmine,          // 地雷
      '鍐版潈': Rank.flag,              // 军旗
      // 旅长/团长的OCR乱码
      '鍥介暱': Rank.brigadeCommander,   // 旅长乱码
      '鍥介': Rank.brigadeCommander,     // 旅长乱码
      '浠佸暱': Rank.regimentCommander, // 团长乱码
      '銆岄暱': Rank.regimentCommander,  // 团长乱码
      '銆': Rank.regimentCommander,      // 团长乱码
      '闀滃暱': Rank.regimentCommander,  // 团长
    };
    
    for (final entry in fuzzyMap.entries) {
      if (trimmed.contains(entry.key) || entry.key.contains(trimmed)) {
        debugPrint('RankMapping: fuzzy match: $trimmed matches ${entry.key}');
        return entry.value;
      }
    }

    debugPrint('RankMapping: no match found for: $trimmed');
    return Rank.unknown;
  }
}
