import 'dart:io';
import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/models/recognized_piece.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/piece_assembler.dart';

/// path_provider 在纯测试环境不可用，用假实现指向临时目录
class _FakePathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async {
    return Directory.systemTemp.createTempSync('junqi_assembler_test').path;
  }
}

RecognizedPiece _piece(
  String text,
  Rank rank,
  PieceColor t,
  PieceColor bg,
  double cx,
  double cy,
  double w,
  double h,
) {
  return RecognizedPiece(
    text: text,
    rank: rank,
    colorAnalysis: PieceColorAnalysis(textColor: t, bgColor: bg),
    imagePath: 'unused.jpg',
    boundingBox: Rect.fromCenter(center: Offset(cx, cy), width: w, height: h),
  );
}

/// 颜色块 map 产出的权威棋子：无 boundingBox（装配应优先采信）
RecognizedPiece _authoritative(
  String text,
  Rank rank,
  PieceColor t,
  PieceColor bg,
) {
  return RecognizedPiece(
    text: text,
    rank: rank,
    colorAnalysis: PieceColorAnalysis(textColor: t, bgColor: bg),
    imagePath: 'unused.jpg',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = _FakePathProvider();

  test('同军衔对（排长 vs 排长）应装配出两颗棋子（回放 2026-09-05 11:37:52 真实日志）', () async {
    // 数据来源：手机 assembler_log.txt 2026-09-05T11:37:52 那轮，
    // 4 个识别颜色全对，旧代码因"同 rank 坍缩成 1 个代表"而装配失败。
    final pieces = [
      _piece('排长', Rank.platoonCommander, PieceColor.white, PieceColor.blue,
          621, 911, 169, 352),
      _piece('排长', Rank.platoonCommander, PieceColor.white, PieceColor.blue,
          618, 980, 203, 407),
      _piece('排长', Rank.platoonCommander, PieceColor.green, PieceColor.yellow,
          338, 947, 197, 278),
      _piece('排长', Rank.platoonCommander, PieceColor.green, PieceColor.yellow,
          332, 924, 185, 375),
    ];

    final result = await PieceAssembler.assemble(
      allPieces: pieces,
      colorDetector: ColorDetector()..saveDebugImages = false,
      debugMode: false,
      log: (msg) {},
    );

    expect(result, isNotNull,
        reason: '两簇中心相距>200px 的同军衔识别必须产出两个代表');
    final bg1 = result!.piece1.bgColor;
    final bg2 = result.piece2.bgColor;
    final bgs = {bg1, bg2};
    expect(bgs.contains(PieceColor.blue), isTrue,
        reason: '蓝排长应被保留（实际: $bg1/$bg2）');
    expect(bgs.contains(PieceColor.yellow), isTrue,
        reason: '黄排长应被保留（实际: $bg1/$bg2）');
  });

  test('同军衔多次识别同一颗棋子（中心接近）应合并为一颗', () async {
    final pieces = [
      _piece('排长', Rank.platoonCommander, PieceColor.green, PieceColor.yellow,
          338, 947, 197, 278),
      _piece('排长', Rank.platoonCommander, PieceColor.green, PieceColor.yellow,
          345, 955, 197, 278),
      _piece('营长', Rank.battalionCommander, PieceColor.yellow, PieceColor.green,
          700, 950, 197, 278),
    ];
    final result = await PieceAssembler.assemble(
      allPieces: pieces,
      colorDetector: ColorDetector()..saveDebugImages = false,
      debugMode: false,
      log: (msg) {},
    );
    expect(result, isNotNull);
    final ranks = [result!.piece1.rank, result.piece2.rank];
    expect(ranks.where((r) => r == Rank.platoonCommander).length, 1,
        reason: '中心接近的多次识别应合并，不得拆成两颗');
  });

  test('权威颜色块棋子应压倒误读的 Normal 棋子（回放 2026-09-27 10:48 连长/营长互换）', () async {
    // 数据来源：手机 assembler_log.txt 2026-09-27T10:48:12 那轮。
    // 真身是 连长(蓝底)+营长(白底)，颜色块 map 已正确判出两者；
    // 但其它照片 Normal 路径把营长误读成"连长/长连长"，旧逻辑据此坍缩成
    // "连长 vs 连长"。装配应采信权威颜色块棋子，忽略带 box 的误读。
    final pieces = [
      _authoritative('连长', Rank.companyCommander, PieceColor.yellow, PieceColor.blue),
      _authoritative('营长', Rank.battalionCommander, PieceColor.yellow, PieceColor.white),
      _piece('连长', Rank.companyCommander, PieceColor.white, PieceColor.blue, 513, 850, 368, 352),
      _piece('长连长', Rank.companyCommander, PieceColor.blue, PieceColor.white, 745, 865, 251, 438),
      _piece('长连长', Rank.companyCommander, PieceColor.yellow, PieceColor.blue, 484, 865, 271, 438),
    ];

    final result = await PieceAssembler.assemble(
      allPieces: pieces,
      colorDetector: ColorDetector()..saveDebugImages = false,
      debugMode: false,
      log: (msg) {},
    );

    expect(result, isNotNull);
    final ranks = {result!.piece1.rank, result.piece2.rank};
    expect(ranks.contains(Rank.companyCommander), isTrue,
        reason: '应保留连长（实际: $ranks）');
    expect(ranks.contains(Rank.battalionCommander), isTrue,
        reason: '应识别出营长，而不是被误读的连长（实际: $ranks）');
    final bgs = {result.piece1.bgColor, result.piece2.bgColor};
    expect(bgs, containsAll(<PieceColor>[PieceColor.blue, PieceColor.white]),
        reason: '阵营取蓝底连长 + 白底营长（实际: $bgs）');
  });
}
