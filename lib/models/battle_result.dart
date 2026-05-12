import 'piece.dart';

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

  /// 生成播报文本
  String get announcement {
    final aColor = attacker.color.label;
    final dColor = defender.color.label;

    if (isFlagCaptured && winner != null) {
      return '$aColor胜！${winner!.color.label}方全军覆没！';
    }

    if (isTie) {
      return '$aColor vs $dColor，同归于尽！';
    }

    if (winner != null) {
      final wColor = winner!.color.label;
      return '$aColor vs $dColor，$wColor胜！';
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
