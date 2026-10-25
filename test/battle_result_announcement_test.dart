import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/battle_result.dart';
import 'package:junqi_referee/models/piece.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/models/rank.dart';

/// 对外播报/记录只允许"阵营级"文本，绝不能泄露军衔。
/// 内部 [BattleResult.winner]/[loser] 仍保留军衔供裁决逻辑使用。
void main() {
  const attacker = Piece(
    chineseChar: '旅',
    rank: Rank.brigadeCommander,
    color: PieceColor.red,
    textColor: PieceColor.red,
    bgColor: PieceColor.white,
  );
  const defender = Piece(
    chineseChar: '连',
    rank: Rank.companyCommander,
    color: PieceColor.blue,
    textColor: PieceColor.blue,
    bgColor: PieceColor.white,
  );

  test('win -> camp only, no rank leaked', () {
    const result = BattleResult(
      attacker: attacker,
      defender: defender,
      winner: attacker,
      loser: defender,
      isTie: false,
    );
    expect(result.announcement, '红色方胜');
    expect(result.logEntry, '红色方胜');
    for (final rank in [Rank.brigadeCommander, Rank.companyCommander]) {
      expect(result.announcement.contains(rank.label), isFalse);
      expect(result.logEntry.contains(rank.label), isFalse);
    }
    // 内部军衔字段仍在
    expect(result.winner!.rank, Rank.brigadeCommander);
    expect(result.loser!.rank, Rank.companyCommander);
  });

  test('tie -> 同归于尽', () {
    const result = BattleResult(
      attacker: attacker,
      defender: defender,
      isTie: true,
    );
    expect(result.announcement, '同归于尽');
    expect(result.logEntry, '同归于尽');
  });

  test('camp from text colour -> X字方', () {
    const result = BattleResult(
      attacker: attacker,
      defender: defender,
      winner: attacker,
      loser: defender,
      isTie: false,
    );
    expect(result.announcementWith(textSource: true), '红色字方胜');
    expect(result.announcementWith(textSource: false), '红色方胜');
  });

  test('flag captured -> loser camp wiped out, no rank leaked', () {
    const result = BattleResult(
      attacker: attacker,
      defender: defender,
      winner: attacker,
      loser: defender,
      isTie: false,
      isFlagCaptured: true,
    );
    expect(result.announcement, '蓝色方全军覆没');
    expect(result.logEntry, '蓝色方全军覆没');
    expect(result.announcement.contains(Rank.companyCommander.label), isFalse);
  });

  test('unrecognized ranks -> 裁决失败 without rank text', () {
    const unknown = Piece(
      chineseChar: '?',
      rank: Rank.unknown,
      color: PieceColor.unknown,
    );
    const result = BattleResult(
      attacker: attacker,
      defender: unknown,
      isTie: false,
    );
    expect(result.announcement, '裁决失败');
  });
}
