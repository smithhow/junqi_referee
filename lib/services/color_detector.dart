import 'dart:async';
import 'dart:io';
import 'dart:math' show sqrt, atan2, cos, sin, min, max;
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/piece_color.dart';
import '../utils/text_region_utils.dart';

class PieceColorAnalysis {
  /// 鏂囧瓧棰滆壊锛堢孩瀛?榛戝瓧/钃濆瓧绛夛級
  final PieceColor textColor;

  /// 妫嬪瓙搴曡壊锛堟湪绾?鐧藉簳/钃濆簳/缁垮簳绛夛級
  final PieceColor bgColor;

  /// 搴曡壊鍍忕礌鐨勬姇绁ㄥ垎甯冿紙鍚勮壊寰楃エ鏁帮級锛岀敤浜庡尯鍒嗙櫧搴曟瀛愶紙鍙楅棯鍏夌伅褰卞搷鍛堥粍鑹诧級鍜岀湡姝ｇ殑榛勫簳妫嬪瓙
  final Map<PieceColor, int>? bgVotes;

  /// OCR 鏂囧瓧鍖哄煙鍐呭弽鍏夊儚绱犲崰姣旓紙0~1锛夈€?
  /// 鍙嶅厜瀹氫箟锛歷 > 0.85 && s < 0.15銆?
  /// 鍊艰秺楂樿鏄庢枃瀛楀尯鍩熻鍙嶅厜姹℃煋瓒婁弗閲嶏紝棰滆壊鍒嗘瀽瓒婁笉鍙俊銆?
  final double glareRatio;

  /// 调试：带标注框线/射线的图片路径（如果 saveDebugImages=true）
  final String? debugImagePath;

  const PieceColorAnalysis({
    required this.textColor,
    required this.bgColor,
    this.bgVotes,
    this.glareRatio = 0.0,
    this.debugImagePath,
  });

  bool get isValid => textColor != PieceColor.unknown || bgColor != PieceColor.unknown;

  String get debugString {
    String s = '鏂囧瓧鑹?$textColor, 搴曡壊=$bgColor';
    if (glareRatio > 0) {
      s += ' glare=${(glareRatio * 100).toStringAsFixed(0)}%';
    }
    if (bgVotes != null && bgVotes!.isNotEmpty) {
      s += ' bg鎶曠エ={';
      final parts = <String>[];
      for (final entry in bgVotes!.entries) {
        if (entry.value > 0) {
          parts.add('${entry.key.label}=${entry.value}');
        }
      }
      s += parts.join(',');
      s += '}';
    }
    return s;
  }
}

/// 棰滆壊鍒嗙被鎶曠エ缁撴灉
class _ColorVoteResult {
  final PieceColor winner;
  final Map<PieceColor, int> votes;

  const _ColorVoteResult({required this.winner, required this.votes});
}

/// 带原始 RGB 的颜色样本，用于 _sampleBgPixels 的采集结果
class _ColorSample {
  final HSVColor hsv;
  final int r;
  final int g;
  final int b;

  const _ColorSample({
    required this.hsv,
    required this.r,
    required this.g,
    required this.b,
  });
}
/// 妫€娴嬫瀛愰鑹层€?
///
/// 鍐涙妫嬪瓙鏈変袱绉嶅父瑙佽璁★細
/// 1. 搴曡壊鐩稿悓锛堝鏈ㄧ汗锛夛紝瀛椾綋棰滆壊涓嶅悓锛堢孩 vs 钃?榛戯級鈫?闈犲瓧浣撻鑹插尯鍒?
/// 2. 瀛椾綋棰滆壊鐩稿悓锛堝绾㈠瓧锛夛紝搴曡壊涓嶅悓锛堢櫧搴?vs 钃濆簳锛夆啋 闈犲簳鑹插尯鍒?
///
/// 绛栫暐锛氬悓鏃跺垎鏋愭枃瀛楀尯鍩熷拰灞曞紑鍖哄煙锛屽垎鍒彁鍙栨枃瀛楄壊鍜屽簳鑹层€?
class ColorDetector {

  /// 是否保存调试图片（带标注框线）
  bool saveDebugImages = true;
  /// 鍒嗘瀽妫嬪瓙棰滆壊銆?
  /// [imagePath] - 瀹屾暣鍥惧儚璺緞
  /// [textRegion] - OCR璇嗗埆鍑虹殑鏂囧瓧鍖哄煙
  /// 杩斿洖鏂囧瓧棰滆壊鍜屽簳鑹插垎鏋愮粨鏋溿€?
  Future<PieceColorAnalysis> analyzeColor(
    String imagePath,
    Rect textRegion, {
    List<Offset>? cornerPoints,
    List<Rect>? siblingTextRegions,
    Offset? adjacentPieceCenter,
    Offset? thisPieceCenter,
  }) async {
    debugPrint('ColorDetector: analyzing $imagePath at $textRegion');
    try {
      final file = File(imagePath);
      if (!await file.exists()) {
        debugPrint('ColorDetector: file not exists: $imagePath');
        return const PieceColorAnalysis(textColor: PieceColor.unknown, bgColor: PieceColor.unknown);
      }

      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;

      final byteData = await image.toByteData(
        format: ImageByteFormat.rawRgba,
      );
      if (byteData == null) {
        debugPrint('ColorDetector: byteData is null');
        return const PieceColorAnalysis(textColor: PieceColor.unknown, bgColor: PieceColor.unknown);
      }

      final buffer = byteData.buffer.asUint8List();
      final width = image.width;
      final height = image.height;

      // ========== 1. 收集 OCR 框内所有像素 ==========
      // 用 k-means(k=2) 聚类分离文字和背景，不再依赖 axis-aligned 框的精度。
      // 然后文字像素在方向轴上的投影极值直接给出紧贴文字的边框，
      // 框外就是底色（用户提出的原理）。
      final allPixels = _collectPixelsInRect(
        buffer, width, height, textRegion, step: 2);

      int glarePixelCount = 0;
      int textRegionPixelCount = 0;
      PieceColor textColor = PieceColor.unknown;
      PieceColor bgColor = PieceColor.unknown;
      Rect tightBox = textRegion; // 默认回退到 OCR 框
      List<Offset> textPixelCoords = [];

      if (allPixels.length > 20) {
        // === 1b. k-means(k=2) 按亮度分离文字/背景 ===
        final brightnessList = allPixels.map((p) => p.brightness).toList();
        final kResult = _kMeansBrightness1D(brightnessList);
        debugPrint('ColorDetector: k-means text=${kResult.textCount} '
            'bg=${kResult.bgCount} '
            'cText=${kResult.textCentroid.toStringAsFixed(1)} '
            'cBg=${kResult.bgCentroid.toStringAsFixed(1)}');

        // === 1c. 分别收集文字和背景 ===
        final textHSV = <HSVColor>[];
        final bgHSV = <HSVColor>[];
        textPixelCoords = [];

        for (int i = 0; i < allPixels.length; i++) {
          final p = allPixels[i];
          textRegionPixelCount++;
          if (p.hsv.v > 0.85 && p.hsv.s < 0.15) {
            glarePixelCount++;
          }
          if (kResult.isText[i]) {
            textHSV.add(p.hsv);
            textPixelCoords.add(Offset(p.x.toDouble(), p.y.toDouble()));
          } else {
            bgHSV.add(p.hsv);
          }
        }

        // === 2. 计算文字方向 ===
        // 优先用 cornerPoints 的 TL→TR 方向，回退用 PCA 或 textRegion 宽高比
        final direction = _textDirection(cornerPoints, textPixelCoords, textRegion);
        final dirLen = sqrt(direction.dx * direction.dx + direction.dy * direction.dy);
        if (dirLen > 0.001) {
          final vDir = Offset(direction.dx / dirLen, direction.dy / dirLen);
          final uDir = Offset(-vDir.dy, vDir.dx);
          // 文字像素在方向上的投影极值 → 紧边框（无 margin，穿过 4 个方向的边缘点）
          tightBox = _tightBoxFromProjection(textPixelCoords, vDir, uDir,
              Size(width.toDouble(), height.toDouble()));
          debugPrint('ColorDetector: tightBox=$tightBox '
              'vDir=(${vDir.dx.toStringAsFixed(3)},${vDir.dy.toStringAsFixed(3)})');
        }

        // === 3. 文字颜色分类 ===
        if (textHSV.length > 10) {
          final textResult = _classifyColors(textHSV);
          textColor = textResult.winner;
          debugPrint('ColorDetector: text color=$textColor (${textHSV.length} px)');
        }

        // === 4. 底色分类 ===
        // 优先用 k-means 背景簇（框内非文字像素）
        if (bgHSV.length > 10) {
          if (textColor != PieceColor.unknown) {
            bgHSV.removeWhere((hsv) => _isCloseToTextColor(hsv, textColor));
          }
          if (bgHSV.length > 10) {
            final bgResult = _classifyColors(bgHSV);
            bgColor = bgResult.winner;
            debugPrint('ColorDetector: bg color=$bgColor (${bgHSV.length} px from k-means)');
          }
        }

        // === 5a. 污染检查 ===
        if (textColor != PieceColor.unknown &&
            bgColor != PieceColor.unknown &&
            bgColor != PieceColor.white &&
            bgColor != PieceColor.black &&
            textColor == bgColor) {
          debugPrint('ColorDetector: textColor($textColor) == bgColor, '
              'likely contaminated -> fallback');
          textColor = PieceColor.unknown;
        }

        // === 5b. 如果底色仍未知，从 tightBox 外补充采样 ===
        // 框外就是底色（用户原理）
        if (bgColor == PieceColor.unknown && textPixelCoords.isNotEmpty) {
          final extraBg = <HSVColor>[];
          for (final p in allPixels) {
            final px = p.x.toDouble();
            final py = p.y.toDouble();
            if (px < tightBox.left || px > tightBox.right ||
                py < tightBox.top || py > tightBox.bottom) {
              if (textColor == PieceColor.unknown ||
                  !_isCloseToTextColor(p.hsv, textColor)) {
                extraBg.add(p.hsv);
              }
            }
          }
          if (extraBg.length > 10) {
            final bgResult = _classifyColors(extraBg);
            bgColor = bgResult.winner;
            debugPrint('ColorDetector: bg color=$bgColor (${extraBg.length} px outside tightBox)');
          }
        }
      } else {
        // === 回退：像素太少（<20），走旧亮度阈值法 ===
        debugPrint('ColorDetector: too few pixels (${allPixels.length}), brightness fallback');
        final shrunkRegion = shrinkRect(textRegion, 0.10,
            imageSize: Size(width.toDouble(), height.toDouble()));
        final tx = shrunkRegion.left.clamp(0, width - 1).toInt();
        final ty = shrunkRegion.top.clamp(0, height - 1).toInt();
        final tw = shrunkRegion.width.clamp(1, width - tx).toInt();
        final th = shrunkRegion.height.clamp(1, height - ty).toInt();
        final oldTextPixels = <HSVColor>[];
        for (int py = ty; py < ty + th; py += 2) {
          for (int px = tx; px < tx + tw; px += 2) {
            final idx = (py * width + px) * 4;
            if (idx + 3 >= buffer.length) continue;
            final r = buffer[idx], g = buffer[idx + 1], b = buffer[idx + 2];
            final brightness = (r + g + b) / 3;
            final hsv = HSVColor.fromRgb(r, g, b);
            textRegionPixelCount++;
            if (hsv.v > 0.85 && hsv.s < 0.15) { glarePixelCount++; continue; }
            if (hsv.v > 0.92) continue;
            if (brightness > 220 && hsv.s < 0.10) continue;
            if (brightness < 110) { oldTextPixels.add(hsv); }
            else if (brightness < 180 && hsv.s > 0.12) { oldTextPixels.add(hsv); }
          }
        }
        if (oldTextPixels.length > 10) {
          textColor = _classifyColors(oldTextPixels).winner;
        }
        if (textColor == PieceColor.unknown) {
          final darkPixels = <HSVColor>[];
          for (int py = ty; py < ty + th; py += 2) {
            for (int px = tx; px < tx + tw; px += 2) {
              final idx = (py * width + px) * 4;
              if (idx + 3 >= buffer.length) continue;
              final r = buffer[idx], g = buffer[idx + 1], b = buffer[idx + 2];
              if ((r + g + b) / 3 < 100) darkPixels.add(HSVColor.fromRgb(r, g, b));
            }
          }
          if (darkPixels.length > 5) {
            textColor = _classifyColors(darkPixels).winner;
          }
        }
        final oldBgSamples = _sampleBgPixels(
          buffer, width, height, shrunkRegion, textColor,
          siblingTextRegions: siblingTextRegions,
          adjacentPieceCenter: adjacentPieceCenter,
          thisPieceCenter: thisPieceCenter,
        );
        if (oldBgSamples.length > 10) {
          final oldBgHSV = oldBgSamples.map((s) => s.hsv).toList();
          if (textColor != PieceColor.unknown) {
            oldBgHSV.removeWhere((hsv) => _isCloseToTextColor(hsv, textColor));
          }
          if (oldBgHSV.length > 10) {
            bgColor = _classifyColors(oldBgHSV).winner;
          }
        }
      }

      final double glareRatio = textRegionPixelCount > 0
          ? glarePixelCount / textRegionPixelCount
          : 0.0;

      // === 调试：保存带标注的图片 ===
      final imageSize = Size(width.toDouble(), height.toDouble());
      final samplingZones = _computeBgSamplingZones(
        textRegion, imageSize,
        siblingTextRegions: siblingTextRegions,
        adjacentPieceCenter: adjacentPieceCenter,
        thisPieceCenter: thisPieceCenter,
      );
      final debugImagePath = await _saveDebugImage(
        buffer, width, height,
        textRegion, samplingZones,
        adjacentPieceCenter: adjacentPieceCenter,
        thisPieceCenter: thisPieceCenter,
        tightBox: tightBox,
        textPixelCoords: textPixelCoords.isNotEmpty ? textPixelCoords : null,
      );

      debugPrint('ColorDetector: result text=$textColor, bg=$bgColor '
          'glare=${(glareRatio * 100).toStringAsFixed(0)}% '
          'tightBox=$tightBox');
      return PieceColorAnalysis(
        textColor: textColor,
        bgColor: bgColor,
        bgVotes: null,
        glareRatio: glareRatio,
        debugImagePath: debugImagePath,
      );
    } catch (e, st) {
      debugPrint('ColorDetector.analyzeColor error: $e\n$st');
      return const PieceColorAnalysis(textColor: PieceColor.unknown, bgColor: PieceColor.unknown);
    }

  }
  /// 判断像素 HSV 是否接近已知文字色。
  /// 如果像素色相落在文字色的色相 ±30° 内，认为是字迹残留，排除。
  bool _isCloseToTextColor(HSVColor pixel, PieceColor textColor) {
    switch (textColor) {
      case PieceColor.red:
        return (pixel.h >= 340 || pixel.h < 30);
      case PieceColor.blue:
        return pixel.h >= 200 && pixel.h < 270;
      case PieceColor.green:
        return pixel.h >= 80 && pixel.h < 200;
      case PieceColor.yellow:
        return pixel.h >= 15 && pixel.h < 80;
      default:
        return false;
    }
  }

  /// 计算底色采样的几何区域列表。
  /// 返回各个待采样 Zone，供 [_sampleBgPixels] 和调试图共用。
  List<Rect> _computeBgSamplingZones(
    Rect textRegion,
    Size imageSize, {
    List<Rect>? siblingTextRegions,
    Offset? adjacentPieceCenter,
    Offset? thisPieceCenter,
  }) {
    final zones = <Rect>[];

    // 1. 基础扩展区域：文字框外扩 20%（从 40% 降低，因 textRegion 已收缩，避免溢出到相邻棋子）
    final baseRegion = expandRect(textRegion, 0.2, imageSize: imageSize);
    zones.add(baseRegion);

    // 2. 如果有兄弟文字框（同棋子另一字），加入缝隙区域
    if (siblingTextRegions != null) {
      for (final sibling in siblingTextRegions) {
        final gap = gapBetweenRects(textRegion, sibling);
        if (gap != null) zones.add(gap);
      }
    }

    // 3. 如果有相邻棋子方向，裁剪到自身一侧
    if (adjacentPieceCenter != null && thisPieceCenter != null) {
      final seamPoint = Offset(
        (thisPieceCenter.dx + adjacentPieceCenter.dx) / 2,
        (thisPieceCenter.dy + adjacentPieceCenter.dy) / 2,
      );
      for (int i = 0; i < zones.length; i++) {
        zones[i] = clipToOwnSide(
          zones[i], thisPieceCenter, seamPoint,
          imageSize: imageSize,
        );
      }
    }

    return zones;
  }

  /// 在文字框邻域采样底色像素。
  /// 不找棋子边缘，只依赖"文字框外侧 = 棋子表面"这一物理事实。
  List<_ColorSample> _sampleBgPixels(
    Uint8List buffer, int width, int height,
    Rect textRegion, PieceColor textColor, {
    List<Rect>? siblingTextRegions,
    Offset? adjacentPieceCenter,
    Offset? thisPieceCenter,
  }) {
    final samples = <_ColorSample>[];

    final imageSize = Size(width.toDouble(), height.toDouble());
    final samplingZones = _computeBgSamplingZones(
      textRegion,
      imageSize,
      siblingTextRegions: siblingTextRegions,
      adjacentPieceCenter: adjacentPieceCenter,
      thisPieceCenter: thisPieceCenter,
    );

    // 4. 在每个采样区内收集像素
    for (final zone in samplingZones) {
      final zx = zone.left.clamp(0, width - 1).toInt();
      final zy = zone.top.clamp(0, height - 1).toInt();
      final zw = zone.width.clamp(1, width - zx).toInt();
      final zh = zone.height.clamp(1, height - zy).toInt();

      if (zw < 2 || zh < 2) continue;

      for (int py = zy; py < zy + zh; py += 2) {
        for (int px = zx; px < zx + zw; px += 2) {
          final idx = (py * width + px) * 4;
          if (idx + 3 >= buffer.length) continue;

          final r = buffer[idx];
          final g = buffer[idx + 1];
          final b = buffer[idx + 2];
          final brightness = (r + g + b) / 3;
          final hsv = HSVColor.fromRgb(r, g, b);

          // 跳过反光
          if (hsv.v > 0.80 && hsv.s < 0.25) continue;
          if (hsv.v > 0.90) continue;
          if (brightness > 220 && hsv.s < 0.10) continue;

          // 跳过纯黑背景
          if (brightness < 70 && hsv.s < 0.15) continue;

          // 跳过字迹色（与已知文字色接近的像素）
          if (textColor != PieceColor.unknown &&
              _isCloseToTextColor(hsv, textColor)) continue;

          samples.add(_ColorSample(hsv: hsv, r: r, g: g, b: b));
        }
      }
    }

    debugPrint('ColorDetector: _sampleBgPixels got ${samples.length} pixels '
        'from ${samplingZones.length} zones');
    return samples;
  }


  /// 鍒嗙被涓€缁凥SV棰滆壊鏍锋湰銆傛敮鎸侀鑹诧細绾€佽摑銆佺豢銆侀粍銆侀粦銆佺櫧銆?
  /// 杩斿洖鎶曠エ缁撴灉锛堝惈姣忚壊寰楃エ鏁帮級銆?
  ///
  /// 鍏抽敭璁捐锛堜慨姝ｏ級锛?
  /// - 涔嬪墠鐢?`v < 0.30 鈫?榛戣壊` 鍜?`v < 0.55 鈫?璺宠繃` 涓ゆ潯纭鍒欍€?
  ///   杩欎袱鏉¤鍒欐妸鎵€鏈夋繁鑹插ⅷ姘达紙缁裤€佺孩銆佽摑锛夐兘杩囨护鎺変簡锛屽鑷达細
  ///   - 娣辩豢澧ㄦ按锛坴 < 0.30锛夎閿欒褰掍负榛戣壊
  ///   - 涓瓑浜害缁垮ⅷ姘达紙v 0.30-0.55锛夎鐩存帴璺宠繃
  ///   缁撴灉锛氱豢鑹叉枃瀛楀嚑涔庢案杩滆瘑鍒笉鍑恒€?
  /// - 鏂伴€昏緫锛氬彧瑕佸儚绱犳湁鏄庣‘鑹茬浉锛坰 鈮?0.12锛? 钀藉湪鑹茬浉鍒嗙被鍖洪棿锛屽氨鎸夎壊鐩稿垎绫汇€?
  ///   鍙湁"浣庨ケ鍜屽害 + 浠绘剰浜害"鐨勫儚绱犳墠绠楅粦鑹?鐏拌壊/鐧借壊鍣偣銆?
  /// - 绾?钃濆ⅷ姘村湪甯歌鍏夌収涓?v 杈冮珮锛? 0.5锛夛紝鍘熸湰灏辫蛋閫氫簡鑹茬浉鍒嗘敮锛岃涓轰笉鍙樸€?
  _ColorVoteResult _classifyColors(List<HSVColor> colors) {
    if (colors.isEmpty) {
      return _ColorVoteResult(
        winner: PieceColor.unknown,
        votes: const {},
      );
    }

    int red = 0, blue = 0, green = 0, yellow = 0, black = 0, white = 0;

    for (final hsv in colors) {
      final h = hsv.h;
      final s = hsv.s;
      final v = hsv.v;
      final r = hsv.r;
      final g = hsv.g;
      final b = hsv.b;

      // ===== 鍙嶅厜/杩囨洕鍍忕礌杩囨护 =====
      // 闂厜鐏湪妫嬪瓙閲夐潰褰㈡垚闀滈潰鍙嶅皠锛屼骇鐢熸瀬楂樹寒搴?鏋佷綆楗卞拰搴︾殑鐧借壊鍏夋枒銆?
      // 杩欎簺鍍忕礌涓嶅寘鍚湁鏁堥鑹蹭俊鎭紝蹇呴』鎺掗櫎锛屽惁鍒欎細涓ラ噸鎷夊亸鎶曠エ缁撴灉銆?
      // 鏉′欢锛氫寒搴?> 85% 涓?楗卞拰搴?< 15% 鈫?鐧戒寒鍙嶅厜鐐?
      if (v > 0.85 && s < 0.15) continue;
      // 鏉′欢锛氫寒搴?> 92% 鈫?浠讳綍鎺ヨ繎绾櫧鐨勮繃鏇濆儚绱犻兘璺宠繃
      if (v > 0.92) continue;

      // ===== 鏋佷綆鏄庡害 + 浣庨ケ鍜屽害 鈫?鐪熸鐨勯粦鑹?=====
      // 鏆楀ⅷ姘达紙缁?绾?钃濓級閫氬父 v 杈冧綆浣?s 杈冮珮锛屽簲鎸夎壊鐩稿垎绫汇€?
      // 鍙湁"浣庝寒搴?+ 浣庨ケ鍜屽害"鐨勫儚绱犳墠鏄湡姝ｇ殑榛戣壊/娣辩伆銆?
      if (v < 0.20 && s < 0.25) {
        black++;
        continue;
      }

      // ===== 鐧借壊锛氶珮鏄庡害 + 浣庨ケ鍜屽害 =====
      if (v > 0.80 && s < 0.12) {
        white++;
        continue;
      }

      // ===== 浣庨ケ鍜屽害鍣偣/娴呯伆 鈫?璺宠繃 =====
      // 杩囨护鎺夊弽鍏夈€佸櫔鐐广€佽繃娓″尯鍩熺瓑鏃犺壊褰╀俊鎭殑鍍忕礌
      if (s < 0.12) continue;

      // ===== 褰╄壊鍒嗙被锛堟寜鑹茬浉锛屼笉鍐嶇敤 v 闃堝€艰烦杩囷級 =====
      // 鍏抽敭鏀瑰姩锛氱Щ闄?v < 0.55 鈫?璺宠繃"瑙勫垯
      // 鏆楄壊澧ㄦ按锛坴 鍦?0.2-0.55 涔嬮棿锛夊彧瑕佽壊鐩搁矞鏄庡氨搴旇璇嗗埆

      if ((h >= 340 || h < 15) || (h >= 320 && s > 0.35)) {
        // 绾㈣壊锛氭敹绱ц竟鐣屽埌 h<15锛堝師 h<25锛夛紝閬垮厤闂厜鐏笅榛勮壊搴曡壊鑹茬浉
        // 婕傜Щ琚鍒や负绾㈣壊銆傚疄娴嬮粍鑹插簳鑹插湪闂厜鐏笅閮ㄥ垎鍍忕礌鑹茬浉闄嶈嚦 15-25锛?
        // 杩欎簺鍍忕礌搴斿綊涓洪粍鑹茶€岄潪绾㈣壊銆?
        red++;
      } else if (h >= 190 && h < 270) {
        // 钃濊壊
        blue++;
      } else if (h >= 55 && h < 160) {
        // 缁胯壊锛氳壊鐩镐笅闄愪粠 60 鏀惧鍒?55锛屾崟鎹夐棯鍏夌伅涓嬭壊鐩告紓绉荤殑缁垮簳
        // 妫嬪瓙銆傚疄娴嬮粍鑹插簳鑹茶壊鐩搁泦涓湪 42-48锛屾瀬灏戣揪鍒?55+锛屽畨鍏ㄣ€?
        green++;
      } else if (h >= 15 && h < 80) {
        // ===== 榛勭豢閲嶅彔鍖猴紙鑹茬浉婕傜Щ娑电洊鑼冨洿 = 15-80锛?=====
        // 闂厜鐏笅涓ゆ柟闈㈣壊鐩告紓绉伙細
        //   1. 缁胯壊搴曡壊/鏂囧瓧 鑹茬浉浠?80-160 婕傜Щ鍒?25-80锛堥粍鑹插尯闂达級
        //   2. 榛勮壊搴曡壊 鑹茬浉婕傜Щ鍒?15-25锛堟殩榛?娴呮鍖洪棿锛?
        //
        // 鍖哄垎绛栫暐锛氬湪閲嶅彔鍖哄唴鐢?RGB 閫氶亾姣斿€煎垎绂?鐪熼粍"鍜?闂厜婕傜豢鐨勫亣榛?銆?
        // 闂厜鐏粰鎵€鏈夐€氶亾绛夐噺鍔犵櫧锛屼絾缁胯壊濉戞枡鐨?G 閫氶亾澶╃劧楂樹簬 R銆?
        // 闂厜鍚?R 璧朵笂 G锛屼絾 R > G * 1.05 鎵嶈鏄庢槸鐪熼粍锛堢孩鏄捐憲楂樹簬缁匡級锛?
        // R 鈮?G * 1.05 璇存槑鏄棯鍏夋紓鐧界殑缁匡紙R 铏芥帴杩?G 浣嗘湭鏄捐憲瓒呰秺锛夈€?
        // G > B 瑕佹眰锛氭棤璁虹湡榛勬紓缁匡紝G 閮藉簲楂樹簬 B銆?
        if (g > b && r < g * 1.10) {
          // G 通道占优 or R 未显著超过 G（10% 以内）→ 绿色
          // 绿色字在闪光灯下 R 会抬升接近 G，但仍小于 G×1.10
          green++;
        } else {
          yellow++;
        }
      }
    }

    final votes = <PieceColor, int>{
      PieceColor.red: red,
      PieceColor.blue: blue,
      PieceColor.green: green,
      PieceColor.yellow: yellow,
      PieceColor.black: black,
      PieceColor.white: white,
    };

    PieceColor best = PieceColor.unknown;
    int maxVotes = 0;
    int totalVotes = 0;

    for (final entry in votes.entries) {
      totalVotes += entry.value;
      if (entry.value > maxVotes) {
        maxVotes = entry.value;
        best = entry.key;
      }
    }

    // ---- 缁撴瀯鍖栬皟璇曟棩蹇楋細[ColorVote] ----
    if (totalVotes > 0) {
      double sumH = 0, sumS = 0, sumV = 0;
      double minH = 360, maxH = 0;
      for (final c in colors) {
        // 璺宠繃琚笂闈㈣繃婊よ鍒欒烦杩囩殑鍍忕礌锛堟垜浠粺璁℃墍鏈変紶鍏ョ殑鏍锋湰锛?
        sumH += c.h; sumS += c.s; sumV += c.v;
        if (c.h < minH) minH = c.h;
        if (c.h > maxH) maxH = c.h;
      }
      final n = colors.length;
      debugPrint('[ColorVote] 鏍锋湰=$n '
          '寰楃エ(绾?$red 钃?$blue 缁?$green 榛?$yellow 榛?$black 鐧?$white) '
          '鑳滃嚭=${best.label} '
          'avgH=${(sumH/n).toStringAsFixed(1)} '
          'avgS=${(sumS/n).toStringAsFixed(3)} '
          'avgV=${(sumV/n).toStringAsFixed(3)} '
          '鑹茬浉鑼冨洿=${minH.toStringAsFixed(1)}~${maxH.toStringAsFixed(1)}');
    }

    // 寰楃エ鐜囪秴杩?0%鎵嶈瀹?
    if (totalVotes > 0 && maxVotes > totalVotes * 0.3) {
      return _ColorVoteResult(winner: best, votes: votes);
    }
    return _ColorVoteResult(winner: PieceColor.unknown, votes: votes);
  }

  /// 收集矩形区域内的所有像素（含坐标、亮度、HSV）
  List<_CollectedPixel> _collectPixelsInRect(
    Uint8List buffer, int width, int height, Rect rect, {int step = 2}) {
    final pixels = <_CollectedPixel>[];
    final x0 = rect.left.clamp(0, width - 1).toInt();
    final y0 = rect.top.clamp(0, height - 1).toInt();
    final x1 = rect.right.clamp(0, width - 1).toInt();
    final y1 = rect.bottom.clamp(0, height - 1).toInt();
    for (int py = y0; py <= y1; py += step) {
      for (int px = x0; px <= x1; px += step) {
        final idx = (py * width + px) * 4;
        if (idx + 3 >= buffer.length) continue;
        final r = buffer[idx];
        final g = buffer[idx + 1];
        final b = buffer[idx + 2];
        final brightness = (r + g + b) / 3;
        final hsv = HSVColor.fromRgb(r, g, b);
        pixels.add(_CollectedPixel(x: px, y: py, brightness: brightness, hsv: hsv));
      }
    }
    return pixels;
  }

  /// 1D k-means (k=2) 按亮度分离文字/背景。
  /// 像素数少的簇判定为文字（OCR 框通常有额外边距）。
  /// 两簇大小接近时，选中心亮度离全局均值更远的作为文字。
  _KMeansResult _kMeansBrightness1D(List<double> values) {
    if (values.length < 4) {
      return _KMeansResult(
        isText: List.filled(values.length, false),
        textCentroid: 0, bgCentroid: 0,
        textCount: 0, bgCount: values.length,
      );
    }
    double c0 = double.infinity, c1 = double.negativeInfinity;
    for (final v in values) { if (v < c0) c0 = v; if (v > c1) c1 = v; }
    if (c1 - c0 < 1) {
      return _KMeansResult(
        isText: List.filled(values.length, false),
        textCentroid: 0, bgCentroid: c0,
        textCount: 0, bgCount: values.length,
      );
    }
    List<bool> asgn = List.filled(values.length, false);
    for (int iter = 0; iter < 20; iter++) {
      bool changed = false;
      for (int i = 0; i < values.length; i++) {
        final to0 = (values[i] - c0).abs(), to1 = (values[i] - c1).abs();
        final a = to0 < to1;
        if (a != asgn[i]) { asgn[i] = a; changed = true; }
      }
      if (!changed) break;
      double s0 = 0, s1 = 0; int n0 = 0, n1 = 0;
      for (int i = 0; i < values.length; i++) {
        if (asgn[i]) { s0 += values[i]; n0++; } else { s1 += values[i]; n1++; }
      }
      if (n0 > 0 && n1 > 0) { c0 = s0 / n0; c1 = s1 / n1; } else break;
    }
    final n0 = asgn.where((a) => a).length, n1 = values.length - n0;
    final bool c0IsText;
    if (n0 < n1) { c0IsText = true; }
    else if (n1 < n0) { c0IsText = false; }
    else {
      final mean = values.reduce((a, b) => a + b) / values.length;
      c0IsText = (c0 - mean).abs() > (c1 - mean).abs();
    }
    return _KMeansResult(
      isText: c0IsText ? asgn : asgn.map((a) => !a).toList(),
      textCentroid: c0IsText ? c0 : c1,
      bgCentroid: c0IsText ? c1 : c0,
      textCount: c0IsText ? n0 : n1,
      bgCount: c0IsText ? n1 : n0,
    );
  }

  /// 计算文字方向。
  /// 1. cornerPoints 的 TL→TR 方向（最优先）
  /// 2. 文字像素坐标的 PCA 主方向
  /// 3. textRegion 宽高比（回退）
  Offset _textDirection(List<Offset>? cornerPoints, List<Offset> textPixels, Rect textRegion) {
    if (cornerPoints != null && cornerPoints.length >= 2) {
      final dx = cornerPoints[1].dx - cornerPoints[0].dx;
      final dy = cornerPoints[1].dy - cornerPoints[0].dy;
      if (dx.abs() > 0.1 || dy.abs() > 0.1) return Offset(dx, dy);
    }
    if (textPixels.length >= 3) {
      double mx = 0, my = 0;
      for (final p in textPixels) { mx += p.dx; my += p.dy; }
      mx /= textPixels.length; my /= textPixels.length;
      double xx = 0, xy = 0, yy = 0;
      for (final p in textPixels) {
        final dx = p.dx - mx, dy = p.dy - my;
        xx += dx * dx; xy += dx * dy; yy += dy * dy;
      }
      if (xx > 0 || yy > 0) {
        final theta = 0.5 * atan2(2 * xy, xx - yy);
        return Offset(cos(theta), sin(theta));
      }
    }
    return textRegion.width > textRegion.height ? const Offset(1, 0) : const Offset(0, 1);
  }

  /// 从文字像素坐标和方向向量计算紧边框（无 margin，紧贴文字）。
  /// 原理：文字像素在方向 v 和垂直方向 u 上的投影极值 → 4 条边界线。
  Rect _tightBoxFromProjection(List<Offset> textPixels, Offset vDir, Offset uDir, Size imageSize) {
    if (textPixels.isEmpty) return Rect.fromLTWH(0, 0, imageSize.width, imageSize.height);
    double minV = double.infinity, maxV = double.negativeInfinity;
    double minU = double.infinity, maxU = double.negativeInfinity;
    for (final p in textPixels) {
      final pv = p.dx * vDir.dx + p.dy * vDir.dy;
      final pu = p.dx * uDir.dx + p.dy * uDir.dy;
      if (pv < minV) minV = pv; if (pv > maxV) maxV = pv;
      if (pu < minU) minU = pu; if (pu > maxU) maxU = pu;
    }
    final tl = Offset(minV * vDir.dx + minU * uDir.dx, minV * vDir.dy + minU * uDir.dy);
    final tr = Offset(maxV * vDir.dx + minU * uDir.dx, maxV * vDir.dy + minU * uDir.dy);
    final br = Offset(maxV * vDir.dx + maxU * uDir.dx, maxV * vDir.dy + maxU * uDir.dy);
    final bl = Offset(minV * vDir.dx + maxU * uDir.dx, minV * vDir.dy + maxU * uDir.dy);
    return Rect.fromLTRB(
      min(min(tl.dx, tr.dx), min(br.dx, bl.dx)).clamp(0, imageSize.width),
      min(min(tl.dy, tr.dy), min(br.dy, bl.dy)).clamp(0, imageSize.height),
      max(max(tl.dx, tr.dx), max(br.dx, bl.dx)).clamp(0, imageSize.width),
      max(max(tl.dy, tr.dy), max(br.dy, bl.dy)).clamp(0, imageSize.height),
    );
  }

  // ===================================================================
  // 调试：在原始图像上绘制 OCR 框、扫描射线和采样边界后保存
  // ===================================================================

  /// 在 RGBA 缓冲区的 (x,y) 处设置像素颜色
  void _setPixel(Uint8List buf, int w, int h, int x, int y, int r, int g, int b) {
    if (x < 0 || x >= w || y < 0 || y >= h) return;
    final idx = (y * w + x) * 4;
    if (idx + 3 >= buf.length) return;
    buf[idx] = r.clamp(0, 255);
    buf[idx + 1] = g.clamp(0, 255);
    buf[idx + 2] = b.clamp(0, 255);
    buf[idx + 3] = 255; // 不透明
  }

  /// 绘制矩形边框（1px 宽）
  void _drawRect(Uint8List buf, int w, int h, Rect rect, int r, int g, int b) {
    final x1 = rect.left.round().clamp(0, w - 1);
    final y1 = rect.top.round().clamp(0, h - 1);
    final x2 = rect.right.round().clamp(0, w - 1);
    final y2 = rect.bottom.round().clamp(0, h - 1);
    for (int x = x1; x <= x2; x++) {
      _setPixel(buf, w, h, x, y1, r, g, b);
      _setPixel(buf, w, h, x, y2, r, g, b);
    }
    for (int y = y1; y <= y2; y++) {
      _setPixel(buf, w, h, x1, y, r, g, b);
      _setPixel(buf, w, h, x2, y, r, g, b);
    }
  }

  /// Bresenham 直线绘制
  void _drawLine(Uint8List buf, int w, int h, int x0, int y0, int x1, int y1, int r, int g, int b) {
    int dx = (x1 - x0).abs();
    int dy = -(y1 - y0).abs();
    int sx = x0 < x1 ? 1 : -1;
    int sy = y0 < y1 ? 1 : -1;
    int err = dx + dy;
    int x = x0, y = y0;
    while (true) {
      _setPixel(buf, w, h, x, y, r, g, b);
      if (x == x1 && y == y1) break;
      final int e2 = 2 * err;
      if (e2 >= dy) { err += dy; x += sx; }
      if (e2 <= dx) { err += dx; y += sy; }
    }
  }

  /// 保存带标注的调试图片到 [appDir]/debug_ocr/ 目录。
  /// 标注内容：
  ///   - 红色框：OCR 文字区域（原始 textRegion）
  ///   - 蓝色框：紧边框 tightBox（k-means+投影计算，紧贴文字）
  ///   - 黄色点：文字像素（k-means 分离出的文字簇）
  ///   - 绿色框：采样区域（扩展 20%）
  ///   - 青色框：缝隙区域（两字之间）
  ///   - 白色十字：文字框中心
  /// 返回保存的文件路径，失败时返回 null。
  Future<String?> _saveDebugImage(
    Uint8List originalBuffer,
    int width,
    int height,
    Rect textRegion,
    List<Rect> samplingZones, {
    Offset? adjacentPieceCenter,
    Offset? thisPieceCenter,
    Rect? tightBox,
    List<Offset>? textPixelCoords,
  }) async {
    if (!saveDebugImages) return null;

    // 拷贝原始 RGBA 缓冲区
    final buf = Uint8List.fromList(originalBuffer);

    // 0. 黄色点：文字像素（k-means 分离出的文字笔画）
    if (textPixelCoords != null) {
      for (final p in textPixelCoords) {
        _setPixel(buf, width, height, p.dx.round(), p.dy.round(), 255, 255, 0);
      }
    }

    // 0.5 蓝色框：紧边框 tightBox（无 margin，紧贴文字）
    if (tightBox != null) {
      _drawRect(buf, width, height, tightBox, 0, 0, 255);
    }

    // 1. 红色框：OCR 文字区域（全文框）
    _drawRect(buf, width, height, textRegion, 255, 0, 0);

    // 2. 采样区域：
    //    - 索引 0（基础扩展区域）→ 绿色
    //    - 索引 1+（缝隙区域）→ 青色
    for (int i = 0; i < samplingZones.length; i++) {
      final r = (i == 0) ? 0 : 0;
      final g = (i == 0) ? 255 : 200;
      final b = (i == 0) ? 0 : 255;
      _drawRect(buf, width, height, samplingZones[i], r, g, b);
    }

    // 3. 分界线：从本棋子中心指向相邻棋子中点的方向（品红）
    if (adjacentPieceCenter != null && thisPieceCenter != null) {
      final seamPoint = Offset(
        (thisPieceCenter.dx + adjacentPieceCenter.dx) / 2,
        (thisPieceCenter.dy + adjacentPieceCenter.dy) / 2,
      );
      _drawLine(buf, width, height,
        thisPieceCenter.dx.round(), thisPieceCenter.dy.round(),
        seamPoint.dx.round(), seamPoint.dy.round(),
        255, 0, 255);
    }

    // 4. 白色十字：文字框中心
    final cx = textRegion.center.dx.round();
    final cy = textRegion.center.dy.round();
    for (int i = -6; i <= 6; i++) {
      _setPixel(buf, width, height, cx + i, cy, 255, 255, 255);
      _setPixel(buf, width, height, cx, cy + i, 255, 255, 255);
    }

    // 转换为 PNG 并保存
    try {
      final completer = Completer<Image>();
      decodeImageFromPixels(
        buf, width, height, PixelFormat.rgba8888,
        (Image img) { completer.complete(img); },
      );
      final img = await completer.future;
      final pngData = await img.toByteData(format: ImageByteFormat.png);
      if (pngData == null) {
        debugPrint('ColorDetector: _saveDebugImage png encode failed');
        return null;
      }

      final dir = await getApplicationDocumentsDirectory();
      final subDir = Directory('${dir.path}/debug_ocr');
      if (!await subDir.exists()) {
        await subDir.create(recursive: true);
      }

      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final file = File('${subDir.path}/ocr_$timestamp.png');
      await file.writeAsBytes(pngData.buffer.asUint8List());
      debugPrint('ColorDetector: debug image -> ' + file.path);
      return file.path;
    } catch (e) {
      debugPrint('ColorDetector: _saveDebugImage error: ' + e.toString());
      return null;
    }
  }
}


/// Simple HSV color representation with original RGB values retained.
///
/// 淇濈暀鍘熷 RGB 鏄负浜嗗湪 HSV 鑹茬浉婕傜Щ鏃讹紙濡傞棯鍏夌伅涓嬬豢鑹测啋榛勮壊锛夛紝
/// 鑳界敤 RGB 閫氶亾姣斿€煎仛浜屾鍒ゅ埆銆?
class HSVColor {
  final double h; // 0-360
  final double s; // 0-1
  final double v; // 0-1
  final int r; // 鍘熷 R 0-255
  final int g; // 鍘熷 G 0-255
  final int b; // 鍘熷 B 0-255

  HSVColor._({
    required this.h,
    required this.s,
    required this.v,
    required this.r,
    required this.g,
    required this.b,
  });

  factory HSVColor.fromRgb(int r, int g, int b) {
    final double rd = r / 255.0;
    final double gd = g / 255.0;
    final double bd = b / 255.0;

    final double max = [rd, gd, bd].reduce((a, b) => a > b ? a : b);
    final double min = [rd, gd, bd].reduce((a, b) => a < b ? a : b);
    final double delta = max - min;

    // Hue
    double h = 0;
    if (delta > 0) {
      if (max == rd) {
        h = 60 * (((gd - bd) / delta) % 6);
      } else if (max == gd) {
        h = 60 * (((bd - rd) / delta) + 2);
      } else {
        h = 60 * ((rd - gd) / delta + 4);
      }
    }
    if (h < 0) h += 360;

    // Saturation
    final double s = max == 0 ? 0 : delta / max;

    // Value
    final double v = max;

    return HSVColor._(h: h, s: s, v: v, r: r, g: g, b: b);
  }
}

/// 收集的像素数据（含坐标和亮度）
class _CollectedPixel {
  final int x;
  final int y;
  final double brightness;
  final HSVColor hsv;
  const _CollectedPixel({
    required this.x,
    required this.y,
    required this.brightness,
    required this.hsv,
  });
}

/// k-means(k=2) 结果
class _KMeansResult {
  final List<bool> isText; // true = 文字簇
  final double textCentroid;
  final double bgCentroid;
  final int textCount;
  final int bgCount;
  const _KMeansResult({
    required this.isText,
    required this.textCentroid,
    required this.bgCentroid,
    required this.textCount,
    required this.bgCount,
  });
}

/// 带亮度的像素记录，用于 OCR 框内按亮度排序取文字像素。
/// 刻写凹槽的物理阴影保证文字像素始终是局部最暗的。
class _BrightnessPixel {
  final int brightness;
  final _ColorSample sample;
  const _BrightnessPixel({required this.brightness, required this.sample});
}
