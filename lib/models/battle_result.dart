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

  /// 生成播报文本
  String get announcement {
    final aColor = attacker.color.label;
    final dColor = defender.color.label;

    // 军棋被拔，战争结束
    if (isFlagCaptured && loser != null) {
      return '${loser!.color.label}方军棋被拔';
    }

    // 同归于尽
    if (isTie) {
      return '$aColor vs $dColor，同归于尽';
    }

    // 某方获胜
    if (winner != null) {
      return '${winner!.color.label}胜';
    }

    return '裁决失败';
  }

  /// 简洁日志文本
  String get logEntry {
    final a = '${attacker.color.label}${attacker.rank.label}';
    final d = '${defender.color.label}${defender.rank.label}';

    if (isFlagCaptured) {
      return '$a vs $d → ${winner?.color.label ?? '?'}胜，游戏结束';
    }
    if (isTie) {
      return '$a vs $d → 同归于尽';
    }
    if (winner != null) {
      return '$a vs $d → ${winner!.color.label}胜';
    }
    return '$a vs $d → 未知';
  }
}
