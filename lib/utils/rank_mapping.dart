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
    // 注意：只检查 trimmed.contains(entry.key)，不反向检查 entry.key.contains(trimmed)。
    // 反向检查（如"军长".contains("闀?")）会因 UTF-16 编码重叠导致假阳性，
    // 如 garbled "闀?" 被错误匹配为军长。
    for (final entry in _charToRank.entries) {
      if (trimmed.contains(entry.key)) {
        debugPrint('RankMapping: substring match: $trimmed contains ${entry.key}');
        return entry.value;
      }
    }

    // 模糊匹配：OCR可能有编码问题，尝试基于乱码特征匹配
    // 鍐涢暱 → 连长, 甯堥暱 → 营长, 宸ュ叺 → 工兵
    // 閾佸皵 → 司令, 鍐抽暱 → 军长, 甯傞暱 → 师长
    // 鍥介暱 → 旅长, 銆岄暱H → 团长 (OCR乱码)
    //
    // 注意：模糊映射必须在 keyword 提取之前检查，因为某些单字关键词
    // （如 '鍥'）同时出现在多个军衔的乱码中，模糊映射的多字模式更精确。
    final fuzzyMap = <String, Rank>{
      // === 连长 ===
      '鍐涢暱': Rank.companyCommander,
      '鍐涢': Rank.companyCommander,
      '杩為暱': Rank.companyCommander,
      '连': Rank.companyCommander,
      // === 营长 ===
      '甯堥暱': Rank.battalionCommander,
      '甯堥': Rank.battalionCommander,
      '钀ラ暱': Rank.battalionCommander,
      // 闪光灯下红通道提取后的高频 garbled 形式
      '鐣堕暱': Rank.battalionCommander,
      '鐣堕': Rank.battalionCommander,
      '鏇归暱': Rank.battalionCommander,
      '鏇鹃暱': Rank.battalionCommander,
      '鐕熼暱': Rank.battalionCommander,
      '钀遍暱': Rank.battalionCommander,
      '鐩ч暱': Rank.battalionCommander,
      // 闪光灯下红通道提取后的高频 garbled 单字形式
      '闀?': Rank.battalionCommander,
      // === 工兵 ===
      '宸ュ叺': Rank.engineer,
      '宸ュ': Rank.engineer,
      '宸ュ叿': Rank.engineer,
      '宸ュ叵': Rank.engineer,
      '宸ュ?': Rank.engineer,
      '宸ュ叺': Rank.engineer,
      '宸ラ': Rank.engineer,
      // === 司令 ===
      '鍖呭皵': Rank.commander,
      '鍖呭': Rank.commander,
      '鍙告': Rank.commander,
      '鍙': Rank.commander,
      '鍙告湀': Rank.commander,
      // === 军长 ===
      '鍐抽暱': Rank.general,
      '鍐涢暱': Rank.general,
      '鍐涢': Rank.general,
      '鍐涢?': Rank.general,
      // === 师长 ===
      '甯傞暱': Rank.divisionCommander,
      '甯堥暱': Rank.divisionCommander,
      '甯堥': Rank.divisionCommander,
      // === 炸弹 ===
      '鏃犵嚎': Rank.bomb,
      '鐐稿脊': Rank.bomb,
      '鐐稿': Rank.bomb,
      '鐐稿脊': Rank.bomb,
      '鐐稿脊': Rank.bomb,
      '涔辩牍': Rank.bomb,
      '镐庝箞': Rank.bomb,
      // === 地雷 ===
      '鍦伴収': Rank.landmine,
      '鍦板?': Rank.landmine,
      '鍦板': Rank.landmine,
      '鍦伴': Rank.landmine,
      '鍦伴浈': Rank.landmine,
      '鍦伴浘': Rank.landmine,
      '鍦伴浂': Rank.landmine,
      // === 军旗 ===
      '鍐版潈': Rank.flag,
      '鍐涙棗': Rank.flag,
      '鍐版': Rank.flag,
      // === 旅长（最常见误认，常被认成团长/其它）===
      '鍥介暱': Rank.brigadeCommander,
      '鍥介': Rank.brigadeCommander,
      '楼鍥': Rank.brigadeCommander,
      '鍥?': Rank.brigadeCommander,
      '鍥㈠': Rank.brigadeCommander,
      '鍥㈠崱': Rank.brigadeCommander,
      '-鍥': Rank.brigadeCommander,
      '-鍥?': Rank.brigadeCommander,
      '澶?': Rank.brigadeCommander,
      '鏃呴暱': Rank.brigadeCommander,
      '鏃呴': Rank.brigadeCommander,
      '鏃呴暱': Rank.brigadeCommander,
      // === 团长 ===
      '浠佸暱': Rank.regimentCommander,
      '銆岄暱': Rank.regimentCommander,
      '銆': Rank.regimentCommander,
      '闀滃暱': Rank.regimentCommander,
      '闀滃': Rank.regimentCommander,
      '鍥㈤暱': Rank.regimentCommander,
      '鍥㈤': Rank.regimentCommander,
      '鍥㈤?': Rank.regimentCommander,
      // === 排长 ===
      '鎺掗暱': Rank.platoonCommander,
      '鎺掗': Rank.platoonCommander,
    };
    
    for (final entry in fuzzyMap.entries) {
      if (trimmed.contains(entry.key) || entry.key.contains(trimmed)) {
        debugPrint('RankMapping: fuzzy match: $trimmed matches ${entry.key}');
        return entry.value;
      }
    }

    // 关键词列表：用于从乱码中提取有效字符
    // OCR可能返回 "鍥㈠崱" 这样的乱码，需要提取其中的有效字符
    const rankKeywords = {
      // 司令
      '司', '閾', '令',
      // 师长
      '师', '甯傞',
      // 旅长 (旅的乱码: 鍥, 浠)
      '旅', '鍥', '浠',
      // 团长 (团的乱码: 闀, 銆, 楼, 銆?)
      '团', '闀', '銆', '楼',
      // 营长
      '营', '甯堥',
      // 连长
      '连', '鍐涢',
      // 排长
      '排',
      // 工兵
      '工', '兵', '宸ユ',
      // 炸弹
      '炸', '弹', '鏃犵',
      // 地雷 (地的乱码: 鍦)
      '地', '雷', '鍦',
      // 军旗
      '旗', '鍐版',
    };
    
    const keywordToRank = {
      // 司令
      '司': Rank.commander, '閾': Rank.commander, '令': Rank.commander,
      // 军长
      '军': Rank.general,
      // 师长
      '师': Rank.divisionCommander, '甯傞': Rank.divisionCommander,
      // 旅长
      '旅': Rank.brigadeCommander, '鍥': Rank.brigadeCommander, 
      '浠': Rank.brigadeCommander,
      // 团长
      '团': Rank.regimentCommander, '闀': Rank.regimentCommander, 
      '銆': Rank.regimentCommander, '楼': Rank.regimentCommander,
      // 营长
      '营': Rank.battalionCommander, '甯堥': Rank.battalionCommander,
      // 连长
      '连': Rank.companyCommander, '鍐涢': Rank.companyCommander,
      // 排长
      '排': Rank.platoonCommander,
      // 工兵
      '工': Rank.engineer, '兵': Rank.engineer, '宸ユ': Rank.engineer,
      // 炸弹
      '炸': Rank.bomb, '弹': Rank.bomb, '鏃犵': Rank.bomb,
      // 地雷
      '地': Rank.landmine, '雷': Rank.landmine, '鍦': Rank.landmine,
      // 军旗
      '旗': Rank.flag, '鍐版': Rank.flag,
    };

    // 从乱码中提取有效字符 - 遍历OCR文本，查找已知关键词
    for (int i = 0; i < trimmed.length; i++) {
      for (int len = 3; len >= 1; len--) {
        if (i + len <= trimmed.length) {
          final sub = trimmed.substring(i, i + len);
          if (keywordToRank.containsKey(sub)) {
            debugPrint('RankMapping: keyword extracted: $sub from $trimmed');
            return keywordToRank[sub]!;
          }
        }
      }
    }

    // 回退：单字精确匹配
    if (trimmed.length == 1 && keywordToRank.containsKey(trimmed)) {
      debugPrint('RankMapping: single char match: $trimmed');
      return keywordToRank[trimmed]!;
    }

    debugPrint('RankMapping: no match found for: $trimmed');
    return Rank.unknown;
  }
}
