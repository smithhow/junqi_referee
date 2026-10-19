import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/services/piece_locator.dart';

/// 检测成功门：必须定位到 2 个可信紧四边形。
void main() {
  const rect = RectCandidate(
    cx: 50,
    cy: 50,
    sideA: 40,
    sideB: 40,
    angleDeg: 0,
    score: 0.9,
    edgeSupport: 0.9,
  );

  LocatedPiece piece({required bool trusted}) => LocatedPiece(
        rect: rect,
        rawText: '团',
        rank: Rank.regimentCommander,
        tightTrusted: trusted,
      );

  test('two trusted pieces -> gate passes', () {
    expect(
      PieceLocator.hasTwoTrustedPieces(
          [piece(trusted: true), piece(trusted: true)]),
      isTrue,
    );
  });

  test('one trusted + one untrusted -> gate fails', () {
    expect(
      PieceLocator.hasTwoTrustedPieces(
          [piece(trusted: true), piece(trusted: false)]),
      isFalse,
    );
  });

  test('empty / single -> gate fails', () {
    expect(PieceLocator.hasTwoTrustedPieces(const []), isFalse);
    expect(PieceLocator.hasTwoTrustedPieces([piece(trusted: true)]), isFalse);
  });
}
