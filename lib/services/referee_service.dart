import '../models/battle_result.dart';
import '../models/piece.dart';
import '../models/rank.dart';

/// Landmine rule mode
enum LandmineRule {
  /// Default: landmine wins against non-engineer (地雷胜)
  landmineWins,
  /// Alternative: landmine ties with non-engineer (同归于尽，像炸弹一样)
  landmineAsBomb,
}

/// Military chess rule engine.
/// Determines the outcome when two pieces collide.
class RefereeService {
  /// The landmine rule to use
  LandmineRule landmineRule;
  
  RefereeService({this.landmineRule = LandmineRule.landmineWins});
  
  /// Judge the result of a collision between two pieces.
  /// [initiator] is the piece that initiated the attack (进攻方).
  /// [defender] is the piece being attacked (防守方).
  BattleResult judge(Piece initiator, Piece defender) {
    // Both pieces must be recognized
    if (initiator.rank == Rank.unknown || defender.rank == Rank.unknown) {
      return BattleResult(
        attacker: initiator,
        defender: defender,
        isTie: false,
      );
    }

    // Get power levels
    final aPower = initiator.rank.power;
    final dPower = defender.rank.power;
    final aIsBomb = initiator.rank == Rank.bomb;
    final dIsBomb = defender.rank == Rank.bomb;
    final aIsLandmine = initiator.rank == Rank.landmine;
    final dIsLandmine = defender.rank == Rank.landmine;
    final aIsEngineer = initiator.rank == Rank.engineer;
    final dIsEngineer = defender.rank == Rank.engineer;
    final aIsFlag = initiator.rank == Rank.flag;
    final dIsFlag = defender.rank == Rank.flag;

    // === Special rules ===

    // Flag capture: if someone attacks a flag, the attacker wins and game over
    if (dIsFlag) {
      return BattleResult(
        attacker: initiator,
        defender: defender,
        winner: initiator,
        loser: defender,
        isTie: false,
        isFlagCaptured: true,
      );
    }
    if (aIsFlag) {
      return BattleResult(
        attacker: initiator,
        defender: defender,
        winner: defender,
        loser: initiator,
        isTie: false,
        isFlagCaptured: true,
      );
    }

    // Bomb vs anything → 同归于尽
    if (aIsBomb || dIsBomb) {
      return BattleResult(
        attacker: initiator,
        defender: defender,
        isTie: true,
      );
    }

    // Landmine rules
    // Engineer beats landmine
    if (dIsLandmine && aIsEngineer) {
      return BattleResult(
        attacker: initiator,
        defender: defender,
        winner: initiator,
        loser: defender,
        isTie: false,
      );
    }
    if (aIsLandmine && dIsEngineer) {
      return BattleResult(
        attacker: initiator,
        defender: defender,
        winner: defender,
        loser: initiator,
        isTie: false,
      );
    }

    // Landmine vs non-engineer rules
    // Default: landmine wins; Alternative: tie (like bomb)
    if (dIsLandmine) {
      if (landmineRule == LandmineRule.landmineWins) {
        return BattleResult(
          attacker: initiator,
          defender: defender,
          winner: defender,
          loser: initiator,
          isTie: false,
        );
      } else {
        // landmineAsBomb: non-engineer vs landmine = tie
        return BattleResult(
          attacker: initiator,
          defender: defender,
          isTie: true,
        );
      }
    }
    if (aIsLandmine) {
      if (landmineRule == LandmineRule.landmineWins) {
        return BattleResult(
          attacker: initiator,
          defender: defender,
          winner: initiator,
          loser: defender,
          isTie: false,
        );
      } else {
        // landmineAsBomb: non-engineer vs landmine = tie
        return BattleResult(
          attacker: initiator,
          defender: defender,
          isTie: true,
        );
      }
    }

    // === Standard rank comparison ===
    if (aPower > dPower) {
      return BattleResult(
        attacker: initiator,
        defender: defender,
        winner: initiator,
        loser: defender,
        isTie: false,
      );
    } else if (dPower > aPower) {
      return BattleResult(
        attacker: initiator,
        defender: defender,
        winner: defender,
        loser: initiator,
        isTie: false,
      );
    } else {
      // Same rank
      return BattleResult(
        attacker: initiator,
        defender: defender,
        isTie: true,
      );
    }
  }
}
