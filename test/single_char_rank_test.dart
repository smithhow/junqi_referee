import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/piece_locator.dart';
import 'package:junqi_referee/utils/char_knowledge.dart';
import 'package:junqi_referee/utils/rank_mapping.dart';

void main() {
  test('single-char rank mapping', () {
    for (final c in ['师', '旅', '团', '营', '连', '排', '旗', '工', '兵', '炸', '弹', '地', '雷', '司', '令', '军', '长']) {
      final r = RankMapping.fromText(c);
      final valid = PieceLocator.hasValidRank(c);
      final any = CharDeduction.isValidTextForAnyRank(c);
      // ignore: avoid_print
      print('CH|$c|rank=${r.name}|valid=$valid|anyRank=$any');
    }
  });
}
