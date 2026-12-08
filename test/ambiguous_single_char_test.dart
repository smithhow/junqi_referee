import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/utils/rank_mapping.dart';

/// 单字"军"是 军长/军旗 共用首字，残缺只剩"军"时必须判 unknown，
/// 不能默认成军长（否则"军旗"被糊成"军族"→丢"族"→"军"→误判军长）。
void main() {
  test('单字"军"/"长"不得映射为具体军衔', () {
    expect(RankMapping.fromText('军'), Rank.unknown);
    expect(RankMapping.fromText('长'), Rank.unknown);
    expect(RankMapping.fromText('军族'), Rank.unknown); // 军旗的"旗"糊成"族"
  });

  test('完整两字仍正确', () {
    expect(RankMapping.fromText('军长'), Rank.general);
    expect(RankMapping.fromText('军旗'), Rank.flag);
  });
}
