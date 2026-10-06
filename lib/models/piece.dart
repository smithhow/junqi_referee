import 'rank.dart';
import 'piece_color.dart';

/// 识别出的棋子
class Piece {
  final String chineseChar;
  final Rank rank;
  final PieceColor color;
  
  /// 原始识别的文字色（用于复盘记录）
  final PieceColor textColor;
  
  /// 原始识别的底色（用于复盘记录）
  final PieceColor bgColor;

  const Piece({
    required this.chineseChar,
    required this.rank,
    required this.color,
    this.textColor = PieceColor.unknown,
    this.bgColor = PieceColor.unknown,
  });

  bool get isRecognized => rank != Rank.unknown && color != PieceColor.unknown;

  @override
  String toString() => '$color ${rank.label}($chineseChar)';
}
