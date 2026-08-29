import 'package:flutter/rendering.dart';
import '../models/rank.dart';
import '../services/color_detector.dart';

/// 识别出的棋子（临时结构）
class RecognizedPiece {
  final String text;
  final Rank rank;

  /// 完整颜色分析（含文字色和底色）
  final PieceColorAnalysis colorAnalysis;

  final String imagePath;

  /// OCR识别的边界框位置（用于调试排序和间距）
  final Rect? boundingBox;

  RecognizedPiece({
    required this.text,
    required this.rank,
    required this.colorAnalysis,
    required this.imagePath,
    this.boundingBox,
  });
}
