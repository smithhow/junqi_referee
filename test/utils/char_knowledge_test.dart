import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/utils/char_knowledge.dart';
import 'package:junqi_referee/models/rank.dart';

void main() {
  group('CharDeduction', () {
    test('deduceFromSingleChar: 营 → battalionCommander', () {
      expect(CharDeduction.deduceFromSingleChar('营'), equals(Rank.battalionCommander));
    });

    test('deduceFromSingleChar: 司 → commander', () {
      expect(CharDeduction.deduceFromSingleChar('司'), equals(Rank.commander));
    });

    test('deduceFromSingleChar: 令 → commander', () {
      expect(CharDeduction.deduceFromSingleChar('令'), equals(Rank.commander));
    });

    test('deduceFromSingleChar: 炸 → bomb', () {
      expect(CharDeduction.deduceFromSingleChar('炸'), equals(Rank.bomb));
    });

    test('deduceFromSingleChar: 军 → null (二义)', () {
      expect(CharDeduction.deduceFromSingleChar('军'), isNull);
    });

    test('isValidTextForAnyRank: 司营 → false', () {
      expect(CharDeduction.isValidTextForAnyRank('司营'), isFalse);
    });

    test('isValidTextForAnyRank: 师长 → true', () {
      expect(CharDeduction.isValidTextForAnyRank('师长'), isTrue);
    });

    test('isValidTextForAnyRank: 工兵 → true', () {
      expect(CharDeduction.isValidTextForAnyRank('工兵'), isTrue);
    });

    test('isValidTextForAnyRank: 长连长（跨子合并噪声）→ false', () {
      expect(CharDeduction.isValidTextForAnyRank('长连长'), isFalse);
    });

    test('isValidTextForAnyRank: 营长长（缺字/重复噪声）→ false', () {
      expect(CharDeduction.isValidTextForAnyRank('营长长'), isFalse);
    });

    test('isValidTextForAnyRank: 长营长 → false', () {
      expect(CharDeduction.isValidTextForAnyRank('长营长'), isFalse);
    });

    test('isValidTextForAnyRank: 排长长 → false', () {
      expect(CharDeduction.isValidTextForAnyRank('排长长'), isFalse);
    });

    test('splitMergedText: 司营 → [司令, 营长]', () {
      expect(CharDeduction.splitMergedText('司营'), equals(['司令', '营长']));
    });

    test('splitMergedText: 师长 → [师长]', () {
      expect(CharDeduction.splitMergedText('师长'), equals(['师长']));
    });
  });
}
