import 'rank.dart';
import 'piece_color.dart';

/// 识别出的棋子
class Piece {
  final String chineseChar;
  final Rank rank;
  final PieceColor color;

  const Piece({
    required this.chineseChar,
    required this.rank,
    required this.color,
  });

  bool get isRecognized => rank != Rank.unknown && color != PieceColor.unknown;

  @override
  String toString() => '$color ${rank.label}($chineseChar)';
}
