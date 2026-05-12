/// 军衔/棋子类型枚举
/// 按大小降序排列
enum Rank {
  unknown('未知', -1),
  commander('司令', 9),
  general('军长', 8),
  divisionCommander('师长', 7),
  brigadeCommander('旅长', 6),
  regimentCommander('团长', 5),
  battalionCommander('营长', 4),
  companyCommander('连长', 3),
  platoonCommander('排长', 2),
  engineer('工兵', 1),
  bomb('炸弹', 0),
  landmine('地雷', -2),
  flag('军旗', -3);

  final String label;
  final int power;

  const Rank(this.label, this.power);

  bool get isSpecial => this == bomb || this == landmine || this == flag;
}
