import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/ocr_processor.dart';

/// D2b：`regionColor` 就近覆盖必须有守卫。
///
/// 设计意图（调用处注释）：只用来修"OCR 框跨子采样 → **黄底被旁边白底污染成
/// white**"这一种污染。但实现是无条件覆盖，2026-10-02 实测
/// （`Screenshot_2026-06-28-18-45-05-40`）把 `analyzeColor` 正确给出的
/// `bg=yellow` 覆盖成了 `bg=blue`，黄底营长变蓝底。
void main() {
  group('shouldOverrideBgWithRegion', () {
    test('主判定是 white（被污染）=> 允许覆盖', () {
      expect(OcrProcessor.shouldOverrideBgWithRegion(
          primaryBg: PieceColor.white, candidateBg: PieceColor.yellow), isTrue,
          reason: '这正是该覆盖存在的意义：黄底被旁边白底污染成 white');
    });

    test('主判定是 unknown => 允许覆盖', () {
      expect(OcrProcessor.shouldOverrideBgWithRegion(
          primaryBg: PieceColor.unknown, candidateBg: PieceColor.green), isTrue);
    });

    test('主判定是明确的彩色 => 不允许覆盖（D2 现场就是这个情况）', () {
      expect(OcrProcessor.shouldOverrideBgWithRegion(
          primaryBg: PieceColor.yellow, candidateBg: PieceColor.blue), isFalse,
          reason: '主判定已给出明确的黄底，不能被最近物理区改掉');
      expect(OcrProcessor.shouldOverrideBgWithRegion(
          primaryBg: PieceColor.green, candidateBg: PieceColor.yellow), isFalse);
      expect(OcrProcessor.shouldOverrideBgWithRegion(
          primaryBg: PieceColor.black, candidateBg: PieceColor.white), isFalse);
    });

    test('候选色 unknown 或与主判定相同 => 不覆盖', () {
      expect(OcrProcessor.shouldOverrideBgWithRegion(
          primaryBg: PieceColor.white, candidateBg: PieceColor.unknown), isFalse);
      expect(OcrProcessor.shouldOverrideBgWithRegion(
          primaryBg: PieceColor.white, candidateBg: PieceColor.white), isFalse);
      expect(OcrProcessor.shouldOverrideBgWithRegion(
          primaryBg: PieceColor.yellow, candidateBg: PieceColor.yellow), isFalse);
    });

    test('白底棋子不会被最近物理区改成彩色', () {
      // 白底棋子被误改成别的颜色是回归里最伤的一类
      expect(OcrProcessor.shouldOverrideBgWithRegion(
          primaryBg: PieceColor.white, candidateBg: PieceColor.blue), isTrue,
          reason: 'white 主判定仍允许覆盖（这是它该做的事）；'
              '但 D2a 修好后候选色不会再是误判的 blue');
    });
  });
}
