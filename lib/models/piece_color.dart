/// 棋子颜色/阵营
enum PieceColor {
  red('红色'),
  blue('蓝色'),
  green('绿色'),
  yellow('黄色'),
  black('黑色'),
  white('白色'),
  unknown('未知');

  final String label;

  const PieceColor(this.label);
}
