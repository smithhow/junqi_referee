import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/models/recognized_piece.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/piece_assembler.dart';

RecognizedPiece _p(Rank rank, PieceColor bg, PieceColor text, Rect box) =>
    RecognizedPiece(
      text: rank.label,
      rank: rank,
      colorAnalysis: PieceColorAnalysis(textColor: text, bgColor: bg),
      imagePath: 'x.jpg',
      boundingBox: box,
    );

void main() {
  test('同一颗棋子跨两张照片（框高度重叠）不应被当成两颗同军衔棋子', () async {
    // 工兵(黄底绿字)：两张照片，box 中心差 >200px 但高度重叠
    final e1 = _p(Rank.engineer, PieceColor.yellow, PieceColor.green,
        const Rect.fromLTWH(341, 401, 541, 504));
    final e2 = _p(Rank.engineer, PieceColor.yellow, PieceColor.green,
        const Rect.fromLTWH(585, 403, 459, 426));
    // 师长(绿底黄字)：两张照片，重叠
    final d1 = _p(Rank.divisionCommander, PieceColor.green, PieceColor.yellow,
        const Rect.fromLTWH(758, 688, 436, 396));
    final d2 = _p(Rank.divisionCommander, PieceColor.green, PieceColor.yellow,
        const Rect.fromLTWH(926, 617, 440, 400));

    final res = await PieceAssembler.assemble(
      allPieces: [e1, e2, d1, d2],
      colorDetector: ColorDetector(),
      debugMode: false,
      log: (_) {},
    );

    expect(res, isNotNull);
    final ranks = {res!.piece1.rank, res.piece2.rank};
    expect(ranks, {Rank.engineer, Rank.divisionCommander},
        reason: '应为 工兵 vs 师长，而不是两颗工兵（判平）；实际 ${ranks}');
  });
}
