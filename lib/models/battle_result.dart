import 'piece.dart';
import 'rank.dart';

/// 一次碰撞的裁决结果
class BattleResult {
  final Piece attacker;
  final Piece defender;

  /// null = 同归于尽
  final Piece? winner;
  final Piece? loser;

  /// 是否是同归于尽
  final bool isTie;

  /// 是否有军旗被拔（游戏结束）
  final bool isFlagCaptured;

  const BattleResult({
    required this.attacker,
    required this.defender,
    this.winner,
    this.loser,
    required this.isTie,
    this.isFlagCaptured = false,
  });

  /// 是否军棋（军旗）被拔
  bool get isFlagCapturedKilled {
    return isFlagCaptured;
  }

  /// 军棋被拔方（如果有）
  String? get flagKilledSide {
    if (!isFlagCapturedKilled || loser == null) return null;
    return loser!.color.label;
  }

  /// 获取棋子可读名称：已识别则用军衔名，未识别则用原始文字（供调试）
  String _displayName(Piece p) {
    if (p.isRecognized) return p.rank.label;
    return p.chineseChar; // 未识别时保留原始文字供调试
  }

  /// 生成显示/记录文本（干净格式）
  /// 格式示例：
  /// - "红色旅长胜蓝色连长"
  /// - "红色师长平黑色炸弹"
  /// - "蓝方军旗被拔"
  /// 未识别的棋子保留原始文字供调试
  String get announcement {
    // 军棋被拔
    if (isFlagCaptured && loser != null) {
      return '${loser!.color.label}方军旗被拔';
    }

    if (isTie) {
      return '${attacker.color.label}${_displayName(attacker)}平${defender.color.label}${_displayName(defender)}';
    }

    if (winner != null) {
      final wName = _displayName(winner!);
      final lName = loser != null ? _displayName(loser!) : '?';
      return '${winner!.color.label}$wName胜${loser?.color.label ?? '?'}$lName';
    }

    return '裁决失败';
  }

  /// 日志文本（格式同 announcement）
  String get logEntry {
    if (isFlagCaptured && loser != null) {
      final l = loser!;
      return '${_displayName(winner ?? attacker)}胜${_displayName(l)}，${l.color.label}方军旗被拔';
    }
    if (isTie) {
      return '${_displayName(attacker)}平${_displayName(defender)}';
    }
    if (winner != null && loser != null) {
      return '${_displayName(winner!)}胜${_displayName(loser!)}';
    }
    return '${_displayName(attacker)} vs ${_displayName(defender)} → 未知';
  }
}
