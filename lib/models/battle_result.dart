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

  /// 是否军棋（军旗）被拔
  bool get isFlagCapturedKilled {
    return isFlagCaptured;
  }

  /// 军棋被拔方（如果有）
  String? get flagKilledSide {
    if (!isFlagCapturedKilled || loser == null) return null;
    return loser!.color.label;
  }

  /// 生成对外播报/记录文本（阵营级，不泄露军衔）
  /// 格式示例：
  /// - "红色方胜"
  /// - "平"
  /// - "蓝色方全军覆没"
  ///
  /// 军衔仍保留在 [winner]/[loser] 等内部字段中供裁决逻辑使用，
  /// 但绝不进入 TTS/记录/结果浮层。
  String get announcement {
    // 军棋被拔：一方全军覆没（二人游戏=战争结束）
    if (isFlagCaptured && loser != null) {
      return '${loser!.color.label}方全军覆没';
    }

    if (isTie) {
      return '平';
    }

    if (winner != null) {
      return '${winner!.color.label}方胜';
    }

    return '裁决失败';
  }

  /// 日志文本（阵营级，格式同 announcement）
  String get logEntry => announcement;
}
