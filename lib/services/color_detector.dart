import 'dart:async';
import 'dart:io';
import 'dart:math' show sqrt, cos, sin, pi, min, max, atan2;
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/piece_color.dart';
import '../utils/text_region_utils.dart';
import 'seam_detector.dart';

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
class ColorDetectorConfig {
  // 橙框收缩灵敏度：背景亮度 std 的倍数（3σ → 2.0 已收紧红框）
  static const double shrinkSigmaMultiplier = 2.0;
  static const double shrinkThresholdMin = 15.0;
  static const double shrinkThresholdMax = 50.0;
  // tightQuad 收缩前对橙框 Y 方向扩展比例（避免截断文字，调参阶段启用）
  static const double textExpandYRatio = 0.08;
  // 蓝框：tightQuad 每侧扩展比例
  static const double tightQuadExpandRatio = 0.25;
  // 橙框外侧背景采样偏移（像素）
  static const double outsideSampleOffset = 3.0;
  // 反光定义：高亮度 + 低饱和度 = 镜面反光白点
  static const double glareVHigh = 0.85;
  static const double glareSLow = 0.15;
  // 过曝：任意接近纯白
  static const double overExposedV = 0.92;
}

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
    Offset? charCenter1,
    Offset? charCenter2,
    double? splitX,
    SeamLine? seamLine,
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
      final imageSize = Size(width.toDouble(), height.toDouble());

      // ML Kit 返回的文字框可能异常宽/高（覆盖两颗棋子，参数不可靠）。
      // 收缩到合理范围（单颗棋子大小），避免颜色采样跨两颗棋子。
      Rect effectiveRegion = _clampRegionWidth(textRegion, width, height);

      // 用"本棋子中心到相邻棋子中心的中点"进一步限制采样区域，
      // 只取自己这一侧，避免覆盖相邻棋子的底色（短边相接时最常发生）。
      if (adjacentPieceCenter != null && thisPieceCenter != null) {
        final dx = adjacentPieceCenter.dx - thisPieceCenter.dx;
        final dy = adjacentPieceCenter.dy - thisPieceCenter.dy;
        if (dx.abs() > dy.abs()) {
          if (thisPieceCenter.dx < adjacentPieceCenter.dx) {
            effectiveRegion = effectiveRegion.intersect(
                Rect.fromLTRB(effectiveRegion.left, effectiveRegion.top,
                    (effectiveRegion.left + adjacentPieceCenter.dx) / 2 < effectiveRegion.left
                        ? effectiveRegion.left
                        : (thisPieceCenter.dx + adjacentPieceCenter.dx) / 2,
                    effectiveRegion.bottom));
          } else {
            final cutX = (thisPieceCenter.dx + adjacentPieceCenter.dx) / 2;
            effectiveRegion = effectiveRegion.intersect(
                Rect.fromLTRB(cutX > effectiveRegion.right ? effectiveRegion.right : cutX,
                    effectiveRegion.top, effectiveRegion.right, effectiveRegion.bottom));
          }
        } else {
          if (thisPieceCenter.dy < adjacentPieceCenter.dy) {
            final cutY = (thisPieceCenter.dy + adjacentPieceCenter.dy) / 2;
            effectiveRegion = effectiveRegion.intersect(
                Rect.fromLTRB(effectiveRegion.left, effectiveRegion.top,
                    effectiveRegion.right, cutY > effectiveRegion.bottom ? effectiveRegion.bottom : cutY));
          } else {
            final cutY = (thisPieceCenter.dy + adjacentPieceCenter.dy) / 2;
            effectiveRegion = effectiveRegion.intersect(
                Rect.fromLTRB(effectiveRegion.left,
                    cutY < effectiveRegion.top ? effectiveRegion.top : cutY,
                    effectiveRegion.right, effectiveRegion.bottom));
          }
        }
      }

      int glarePixelCount = 0;
      int textRegionPixelCount = 0;
      PieceColor textColor = PieceColor.unknown;
      PieceColor bgColor = PieceColor.unknown;
      Rect tightBox = effectiveRegion; // 默认回退到收缩后的区域
      List<Offset> textPixelCoords = [];
      List<Offset>? tightQuad;
      Offset? effCenter1 = charCenter1;
      Offset? effCenter2 = charCenter2;

      // 用于颜色投票
      final textHSV = <HSVColor>[];
      final bgHSV = <HSVColor>[];

      // ========== 方案 A：橙框收缩 ==========
      // 用 ML Kit 的 cornerPoints 四边向内收缩，遇到文字像素停止。
      if (cornerPoints != null && cornerPoints.length >= 4) {
        // 1. 采样橙框外侧 3px 背景亮度
        final bgSamples = _sampleOutsideQuad(cornerPoints, buffer, width, height);

        // 2. 方向：直接取橙框上边方向
        final vDir = _quadDirection(cornerPoints);
        final uDir = Offset(-vDir.dy, vDir.dx);

        // 2.1 收缩前沿文字高度方向（uDir）外扩，避免橙色框本身截断文字
        final scanQuad = _expandQuadAlongU(
            cornerPoints, uDir, ColorDetectorConfig.textExpandYRatio);

        if (bgSamples.length >= 10) {
          final sorted = List<double>.from(bgSamples)..sort();
          final bgMedian = sorted[sorted.length ~/ 2];
          double sumSq = 0;
          for (final v in sorted) { sumSq += (v - bgMedian) * (v - bgMedian); }
          final bgStd = sqrt(sumSq / sorted.length);
          final threshold = (bgStd * ColorDetectorConfig.shrinkSigmaMultiplier)
              .clamp(ColorDetectorConfig.shrinkThresholdMin,
                  ColorDetectorConfig.shrinkThresholdMax);

          // 3. 扫描橙框内的所有像素，分文字/背景
          double minV = double.infinity, maxV = double.negativeInfinity;
          double minU = double.infinity, maxU = double.negativeInfinity;
          final textPx = <Offset>[];

          // 取（外扩后）扫描四边形的外接矩形作为扫描范围
          double qx0 = double.infinity, qy0 = double.infinity;
          double qx1 = double.negativeInfinity, qy1 = double.negativeInfinity;
          for (final p in scanQuad) {
            if (p.dx < qx0) qx0 = p.dx; if (p.dy < qy0) qy0 = p.dy;
            if (p.dx > qx1) qx1 = p.dx; if (p.dy > qy1) qy1 = p.dy;
          }

          for (int py = qy0.round().clamp(0, height - 1);
               py <= qy1.round().clamp(0, height - 1); py += 2) {
            for (int px = qx0.round().clamp(0, width - 1);
                 px <= qx1.round().clamp(0, width - 1); px += 2) {
              final mp = Offset(px.toDouble(), py.toDouble());
              if (!_pointInQuad(mp, scanQuad)) continue;
              // 限制扫描范围到单颗棋子区域（effectiveRegion），
              // 避免 subCorners 覆盖两颗棋子导致扫描混合
              if (!effectiveRegion.contains(mp)) continue;

              // 接缝裁剪：跳过属于对面棋子的像素
              if (seamLine != null && !_isOnOwnSideOfSeam(mp, seamLine, referenceRect: textRegion)) continue;

              final idx = (py * width + px) * 4;
              final r = buffer[idx], g = buffer[idx + 1], b = buffer[idx + 2];
              final bright = (r + g + b) / 3;
              final hsv = HSVColor.fromRgb(r, g, b);
              textRegionPixelCount++;
              if (_isGlare(hsv)) { glarePixelCount++; continue; }

              // 偏离背景亮度 = 文字像素
              if ((bright - bgMedian).abs() > threshold) {
                textHSV.add(hsv);
                textPx.add(mp);
                final pv = mp.dx * vDir.dx + mp.dy * vDir.dy;
                final pu = mp.dx * uDir.dx + mp.dy * uDir.dy;
                if (pv < minV) minV = pv; if (pv > maxV) maxV = pv;
                if (pu < minU) minU = pu; if (pu > maxU) maxU = pu;
              } else {
                bgHSV.add(hsv);
              }
            }
          }

          textPixelCoords = textPx;

          if (textPx.length >= 5) {
            // 4. 构造 tightQuad
            final tl = Offset(minV * vDir.dx + minU * uDir.dx,
                minV * vDir.dy + minU * uDir.dy);
            final tr = Offset(maxV * vDir.dx + minU * uDir.dx,
                maxV * vDir.dy + minU * uDir.dy);
            final br = Offset(maxV * vDir.dx + maxU * uDir.dx,
                maxV * vDir.dy + maxU * uDir.dy);
            final bl = Offset(minV * vDir.dx + maxU * uDir.dx,
                minV * vDir.dy + maxU * uDir.dy);
            tightQuad = [tl, tr, br, bl];

            // 5. 蓝框
            tightBox = _expandQuadBounds(
                tightQuad, vDir, uDir, ColorDetectorConfig.tightQuadExpandRatio, imageSize);

            // 6. 文字颜色
            if (textHSV.length > 10) {
              final textResult = _classifyColors(textHSV);
              textColor = textResult.winner;
              debugPrint('ColorDetector: text color=$textColor (${textHSV.length} px quad-shrink)');
            }

            // 7. 底色（框内非文字像素）
            if (bgHSV.length > 10) {
              if (textColor != PieceColor.unknown) {
                bgHSV.removeWhere((hsv) => _isCloseToTextColor(hsv, textColor));
              }
              if (bgHSV.length > 10) {
                final bgResult = _classifyColors(bgHSV);
                bgColor = bgResult.winner;
                debugPrint('ColorDetector: bg color=$bgColor (${bgHSV.length} px quad-shrink)');
              }
            }
          }
        }
      }

      // ========== 方案 B：k-means 回退（无 cornerPoints 或收缩失败） ==========
      if (tightQuad == null) {
        // k-means 像素收集：先用 effectiveRegion 作为扫描范围（单颗棋子）
        Rect scanRect = effectiveRegion;

        // 如果有接缝线，裁剪扫描区域到接缝己侧
        if (seamLine != null) {
          final clipped = _clipRectToSeamOwnSide(scanRect, seamLine);
          if (clipped != null && clipped.width >= 2 && clipped.height >= 2) {
            scanRect = clipped;
            debugPrint('ColorDetector: k-means scanRect clipped by seam to $scanRect');
          }
        }

        final allPixels = _collectPixelsInRect(
            buffer, width, height, scanRect, step: 2);

        if (allPixels.length > 20) {
          // ---- k-means(k=2) 按亮度分离文字/背景 ----
          final brightnessList = allPixels.map((p) => p.brightness).toList();
          final kResult = _kMeansBrightness1D(brightnessList);
          debugPrint('ColorDetector: k-means fallback text=${kResult.textCount} '
              'bg=${kResult.bgCount} '
              'cText=${kResult.textCentroid.toStringAsFixed(1)} '
              'cBg=${kResult.bgCentroid.toStringAsFixed(1)}');

          for (int i = 0; i < allPixels.length; i++) {
            final p = allPixels[i];
            textRegionPixelCount++;
            if (_isGlare(p.hsv)) { glarePixelCount++; }
            if (kResult.isText[i]) {
              textHSV.add(p.hsv);
              textPixelCoords.add(Offset(p.x.toDouble(), p.y.toDouble()));
            } else {
              bgHSV.add(p.hsv);
            }
          }

          if (textPixelCoords.length >= 5) {
            Offset vDir, uDir;
            if (effCenter1 != null && effCenter2 != null) {
              final dx = effCenter2.dx - effCenter1.dx;
              final dy = effCenter2.dy - effCenter1.dy;
              final len = sqrt(dx * dx + dy * dy);
              vDir = len > 0.001
                  ? Offset(dx / len, dy / len)
                  : const Offset(1, 0);
              debugPrint('ColorDetector: direction from charCenters '
                  'θ=${(atan2(dy, dx) * 180 / pi).toStringAsFixed(1)}°');
            } else if (cornerPoints != null && cornerPoints.length >= 4) {
              vDir = _directionFromCorners(cornerPoints);
            } else {
              vDir = _textDirectionPCA(textPixelCoords);
            }
            if (effCenter1 == null && textPixelCoords.length >= 5) {
              double mx = 0, my = 0;
              for (final p in textPixelCoords) { mx += p.dx; my += p.dy; }
              effCenter1 = Offset(mx / textPixelCoords.length, my / textPixelCoords.length);
            }
            uDir = Offset(-vDir.dy, vDir.dx);
            final (quad, axisBox) = _tightBoxFromProjection(
                textPixelCoords, vDir, uDir, imageSize);
            tightQuad = quad;
            if (tightQuad.length == 4) {
              tightBox = _expandQuadBounds(
                  tightQuad, vDir, uDir, ColorDetectorConfig.tightQuadExpandRatio, imageSize);
            } else {
              tightBox = axisBox;
            }
            debugPrint('ColorDetector: tightBox=$tightBox '
                'vDir=(${vDir.dx.toStringAsFixed(3)},${vDir.dy.toStringAsFixed(3)})');
          } else {
            debugPrint('ColorDetector: too few text pixels (${textPixelCoords.length}), '
                'skip direction search, keep textRegion as tightBox');
          }

          // 文字颜色
          if (textHSV.length > 10) {
            final textResult = _classifyColors(textHSV);
            textColor = textResult.winner;
            debugPrint('ColorDetector: text color=$textColor (${textHSV.length} px k-means)');
          }

          // 底色
          if (bgHSV.length > 10) {
            if (textColor != PieceColor.unknown) {
              bgHSV.removeWhere((hsv) => _isCloseToTextColor(hsv, textColor));
            }
            if (bgHSV.length > 10) {
              final bgResult = _classifyColors(bgHSV);
              bgColor = bgResult.winner;
              debugPrint('ColorDetector: bg color=$bgColor (${bgHSV.length} px k-means)');
            }
          }

          // 污染检查
          if (textColor != PieceColor.unknown &&
              bgColor != PieceColor.unknown &&
              bgColor != PieceColor.white &&
              bgColor != PieceColor.black &&
              textColor == bgColor) {
            debugPrint('ColorDetector: textColor($textColor) == bgColor, '
                'likely contaminated -> fallback');
            textColor = PieceColor.unknown;
          }

          // tightBox 外补充底色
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
            if (_isGlare(hsv)) { glarePixelCount++; continue; }
            if (hsv.v > ColorDetectorConfig.overExposedV) continue;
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
      }

      // ========== 色相分离 ==========
      // 军棋棋子的底色和文字色通常是两种不同色相（如黄底绿字），
      // 色相聚类比亮度聚类更可靠。只要色相分离成功，优先用其结果，
      // 避免方案A/B的亮度分离在"亮度接近但色相不同"时给出错误结果。
      // 如果采样区域异常高（可能覆盖上下两颗棋子），按文字中心分割取自己那颗。
      Rect hueRegion = effectiveRegion;
      final double maxRegionH = height * 0.25;
      if (effectiveRegion.height > maxRegionH) {
        final centerY = effCenter1?.dy ?? effectiveRegion.center.dy;
        final half = effectiveRegion.height / 2;
        if (centerY < effectiveRegion.center.dy) {
          hueRegion = Rect.fromLTRB(effectiveRegion.left, effectiveRegion.top,
              effectiveRegion.right, effectiveRegion.top + half);
        } else {
          hueRegion = Rect.fromLTRB(effectiveRegion.left, effectiveRegion.top + half,
              effectiveRegion.right, effectiveRegion.bottom);
        }
        debugPrint('ColorDetector: split tall region(${effectiveRegion.height.round()}px) '
            'using $hueRegion');
      }
      // 接缝裁剪：色相分离也必须只采样自己这一侧，
      // 否则短边相接时绿底区域混入相邻棋子的黄底，色相分离会把
      // "黄底误判为底色、绿底误判为文字"，导致颜色完全反转。
      if (seamLine != null) {
        final clippedHue = _clipRectToSeamOwnSide(hueRegion, seamLine);
        if (clippedHue != null && clippedHue.width >= 2 && clippedHue.height >= 2) {
          hueRegion = clippedHue;
          debugPrint('ColorDetector: hueRegion clipped by seam to $hueRegion');
        }
      }
      final recovered = _recoverByHue(buffer, width, height, hueRegion);
      if (recovered != null) {
        textColor = recovered.textColor;
        bgColor = recovered.bgColor;
      }

      // ========== 方案 C：饱和度底色采样（fallback） ==========
      // 当方案A/B无法区分底色时（bgColor unknown、textColor unknown、
      // 或 textColor==bgColor），用饱和度分离文字/底色。
      // 文字像素高饱和度，底色像素低饱和度。
      // 这是跨棋子底色检测的最可靠方法（经模拟验证）。
      if (bgColor == PieceColor.unknown ||
          textColor == PieceColor.unknown ||
          textColor == bgColor) {
        final satBg = _sampleBgBySaturation(
            buffer, width, height, effectiveRegion, cornerPoints, seamLine);
        if (satBg != PieceColor.unknown) {
          bgColor = satBg;
          debugPrint('ColorDetector: bg color=$bgColor (saturation fallback)');
        }
      }

      final double glareRatio = textRegionPixelCount > 0
          ? glarePixelCount / textRegionPixelCount
          : 0.0;

      // === 调试：保存带标注的图片 ===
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
        tightQuad: tightQuad,
        charCenter1: effCenter1,
        charCenter2: effCenter2,
        cornerPoints: cornerPoints,
        splitX: splitX,
        scanArea: textRegion,
        seamLine: seamLine,
      );

      debugPrint('ColorDetector: result text=$textColor, bg=$bgColor '
          'glare=${(glareRatio * 100).toStringAsFixed(0)}% '
          'tightBox=$tightBox');
      // 调试：写入文件日志（logcat 抓不到 print），记录区域大小和识别结果
      try {
        final logDir = await getApplicationDocumentsDirectory();
        final logFile = File('${logDir.path}/color_log.txt');
        await logFile.writeAsString(
          '${DateTime.now().toIso8601String()} regionW=${textRegion.width.round()} '
          'effW=${effectiveRegion.width.round()} text=$textColor bg=$bgColor\n',
          mode: FileMode.append,
        );
      } catch (_) {}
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

  /// 对颜色块区域分析颜色，已知底色 [knownBgColor]。
  ///
  /// 短边相接时，颜色连通块（mask）的 dominantColor 是物理真实的底色，
  /// 但块内只含底色像素、不含文字像素（文字是另一种颜色，不在 mask 里）。
  /// 文字色需在块的 bbox 内、排除底色像素后，对剩余饱和像素分类得到。
  /// 返回 (textColor, bgColor=knownBgColor)。
  Future<PieceColorAnalysis> analyzeColorBlock(
    String imagePath,
    Rect blockRegion,
    PieceColor knownBgColor,
  ) async {
    try {
      final file = File(imagePath);
      if (!await file.exists()) {
        return PieceColorAnalysis(textColor: PieceColor.unknown, bgColor: knownBgColor);
      }
      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final byteData =
          await image.toByteData(format: ImageByteFormat.rawRgba);
      if (byteData == null) {
        return PieceColorAnalysis(textColor: PieceColor.unknown, bgColor: knownBgColor);
      }
      final buffer = byteData.buffer.asUint8List();
      final width = image.width;
      final height = image.height;

      final x0 = blockRegion.left.round().clamp(0, width - 1);
      final y0 = blockRegion.top.round().clamp(0, height - 1);
      final x1 = blockRegion.right.round().clamp(0, width);
      final y1 = blockRegion.bottom.round().clamp(0, height);

      // 底色色相区间（用于排除底色像素，通用支持所有颜色）
      // 返回 (hStart, hEnd, 是否用饱和度辅助)
      ({double h0, double h1})? bgRange;
      switch (knownBgColor) {
        case PieceColor.red:
          bgRange = (h0: 330, h1: 30); // 跨0边界
          break;
        case PieceColor.yellow:
          bgRange = (h0: 15, h1: 80);
          break;
        case PieceColor.green:
          bgRange = (h0: 80, h1: 200);
          break;
        case PieceColor.blue:
          bgRange = (h0: 170, h1: 270);
          break;
        case PieceColor.black:
          bgRange = (h0: 0, h1: 360);
          break;
        case PieceColor.white:
          bgRange = null; // 白色低饱和，用饱和度排除
          break;
        default:
          bgRange = null;
      }

      final textSamples = <HSVColor>[];
      for (int py = y0; py < y1; py += 2) {
        for (int px = x0; px < x1; px += 2) {
          final idx = (py * width + px) * 4;
          if (idx + 3 >= buffer.length) continue;
          final r = buffer[idx], g = buffer[idx + 1], b = buffer[idx + 2];
          final hsv = HSVColor.fromRgb(r, g, b);
          if (_isGlare(hsv)) continue;
          if (hsv.v > ColorDetectorConfig.overExposedV) continue;
          if (hsv.s < 0.50) continue;
          // 排除底色像素
          if (bgRange != null) {
            final h = hsv.h;
            if (bgRange.h0 < bgRange.h1) {
              if (h >= bgRange.h0 && h < bgRange.h1) continue;
            } else {
              // 跨0边界（如红色 330-30）
              if (h >= bgRange.h0 || h < bgRange.h1) continue;
            }
          } else if (knownBgColor == PieceColor.white) {
            // 白底：排除低饱和像素（底色是白的，低饱和）
            if (hsv.s < 0.30) continue;
          }
          textSamples.add(hsv);
        }
      }

      PieceColor textColor = PieceColor.unknown;
      if (textSamples.length >= 10) {
        final result = _classifyColors(textSamples);
        textColor = result.winner;
        debugPrint('ColorDetector.analyzeColorBlock: region=$blockRegion '
            'bg=$knownBgColor text=$textColor (${textSamples.length} px)');
      }

      return PieceColorAnalysis(
        textColor: textColor,
        bgColor: knownBgColor,
        bgVotes: null,
        glareRatio: 0,
        debugImagePath: null,
      );
    } catch (e, st) {
      debugPrint('ColorDetector.analyzeColorBlock error: $e\n$st');
      return PieceColorAnalysis(textColor: PieceColor.unknown, bgColor: knownBgColor);
    }
  }

  /// 颜色分割：在 [region] 内用色相 k-means 分离两簇（两颗棋子的颜色），
  /// 分析空间分布找分界线。用于 CrossPiece 分割"司令营长"这类 OCR 合并块。
  /// 返回 SeamLine（水平或垂直），失败返回 null。
  /// 这比 SeamDetector（亮度梯度）或几何中点更可靠——两颗棋子颜色不同，
  /// 颜色边界就是真实接缝。
  Future<SeamLine?> findColorSeam(String imagePath, Rect region) async {
    try {
      final file = File(imagePath);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final byteData = await image.toByteData(format: ImageByteFormat.rawRgba);
      if (byteData == null) return null;
      final buffer = byteData.buffer.asUint8List();
      final width = image.width;
      final height = image.height;

      final x0 = region.left.round().clamp(0, width - 1);
      final x1 = region.right.round().clamp(0, width);
      final y0 = region.top.round().clamp(0, height - 1);
      final y1 = region.bottom.round().clamp(0, height);

      final hues = <double>[];
      final xs = <double>[];
      final ys = <double>[];
      for (int y = y0; y < y1; y += 2) {
        for (int x = x0; x < x1; x += 2) {
          final idx = (y * width + x) * 4;
          if (idx + 3 >= buffer.length) continue;
          final hsv = HSVColor.fromRgb(buffer[idx], buffer[idx + 1], buffer[idx + 2]);
          if (_isGlare(hsv)) continue;
          if (hsv.v > ColorDetectorConfig.overExposedV) continue;
          if (hsv.s < 0.50) continue;
          hues.add(hsv.h);
          xs.add(x.toDouble());
          ys.add(y.toDouble());
        }
      }
      if (hues.length < 20) return null;

      final k = _kMeansHue1D(hues);
      double c0x = 0, c0y = 0, c1x = 0, c1y = 0;
      int n0 = 0, n1 = 0;
      for (int i = 0; i < hues.length; i++) {
        if (k.isText[i]) { c0x += xs[i]; c0y += ys[i]; n0++; }
        else { c1x += xs[i]; c1y += ys[i]; n1++; }
      }
      if (n0 < 10 || n1 < 10) return null;
      c0x /= n0; c0y /= n0; c1x /= n1; c1y /= n1;

      final dx = (c1x - c0x).abs();
      final dy = (c1y - c0y).abs();
      final isHorizontal = dy > dx;

      if (isHorizontal) {
        double maxY0 = -1, minY1 = double.infinity;
        for (int i = 0; i < hues.length; i++) {
          if (k.isText[i]) { if (ys[i] > maxY0) maxY0 = ys[i]; }
          else { if (ys[i] < minY1) minY1 = ys[i]; }
        }
        if (minY1 == double.infinity || maxY0 < 0) return null;
        final splitY = (maxY0 + minY1) / 2;
        if (splitY < region.top || splitY > region.bottom) return null;
        debugPrint('ColorDetector: findColorSeam H y=$splitY '
            '(n0=$n0 hue0=${k.textCentroid.toStringAsFixed(0)} n1=$n1 hue1=${k.bgCentroid.toStringAsFixed(0)})');
        return SeamLine(
          start: Offset(region.left, splitY),
          end: Offset(region.right, splitY),
          isHorizontal: true,
          gradientStrength: 0,
        );
      } else {
        double maxX0 = -1, minX1 = double.infinity;
        for (int i = 0; i < hues.length; i++) {
          if (k.isText[i]) { if (xs[i] > maxX0) maxX0 = xs[i]; }
          else { if (xs[i] < minX1) minX1 = xs[i]; }
        }
        if (minX1 == double.infinity || maxX0 < 0) return null;
        final splitX = (maxX0 + minX1) / 2;
        if (splitX < region.left || splitX > region.right) return null;
        debugPrint('ColorDetector: findColorSeam V x=$splitX '
            '(n0=$n0 hue0=${k.textCentroid.toStringAsFixed(0)} n1=$n1 hue1=${k.bgCentroid.toStringAsFixed(0)})');
        return SeamLine(
          start: Offset(splitX, region.top),
          end: Offset(splitX, region.bottom),
          isHorizontal: false,
          gradientStrength: 0,
        );
      }
    } catch (e) {
      debugPrint('ColorDetector.findColorSeam error: $e');
      return null;
    }
  }

  /// 将采样区域限制在单颗棋子的合理范围。
  /// ML Kit 返回的文字框可能异常宽（覆盖左右两颗棋子）或异常高（覆盖上下两颗
  /// 棋子，如短边相接时），导致颜色采样跨两颗棋子、识别失败。这里收敛到
  /// 单颗棋子合理大小。
  Rect _clampRegionWidth(Rect region, int imageWidth, int imageHeight) {
    final double maxRegionW = imageWidth * 0.25; // 宽度上限：单颗棋子
    final double minRegionW = imageWidth * 0.15; // 宽度下限：避免采样不足
    final double maxRegionH = imageHeight * 0.25; // 高度上限：单颗棋子
    double w = region.width;
    if (w > maxRegionW) w = maxRegionW;
    if (w < minRegionW) w = minRegionW;
    double h = region.height;
    if (h > maxRegionH) h = maxRegionH;
    if (w == region.width && h == region.height) return region;
    final center = region.center;
    debugPrint('ColorDetector: textRegion ${region.width.round()}x${region.height.round()} '
        'clamped to ${w.round()}x${h.round()}');
    return Rect.fromCenter(
      center: center,
      width: w,
      height: h,
    );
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

  /// 反光判定：高亮度且低饱和度（镜面反光形成的近白亮点）。
  bool _isGlare(HSVColor hsv) {
    return hsv.v > ColorDetectorConfig.glareVHigh &&
        hsv.s < ColorDetectorConfig.glareSLow;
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
          if (_isGlare(hsv)) continue;
          if (hsv.v > ColorDetectorConfig.overExposedV) continue;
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
      if (_isGlare(hsv)) continue;
      // 鏉′欢锛氫寒搴?> overExposedV 鈫?浠讳綍鎺ヨ繎绾櫧鐨勮繃鏇濆儚绱犻兘璺宠繃
      if (v > ColorDetectorConfig.overExposedV) continue;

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

      if (((h >= 340 || h < 15) && r > g * 2.0) || (h >= 320 && s > 0.35)) {
        // 绾㈣壊锛氭敹绱ц竟鐣屽埌 h<15锛堝師 h<25锛夛紝閬垮厤闂厜鐏笅榛勮壊搴曡壊鑹茬浉
        // 婕傜Щ琚鍒や负绾㈣壊銆傚疄娴嬮粍鑹插簳鑹插湪闂厜鐏笅閮ㄥ垎鍍忕礌鑹茬浉闄嶈嚦 15-25锛?
        // 杩欎簺鍍忕礌搴斿綊涓洪粍鑹茶€岄潪绾㈣壊銆?
        red++;
      } else if (h >= 190 && h < 270 && b > g * 1.2) {
        // 钃濊壊
        blue++;
} else if (h >= 80 && h < 270) {
        // 绿色：色相下界从 60 放宽到 55，抓取闪光灯下色相漂移的绿底
        // 棋子。实测黄色底色色相集中在 42-48，极少达到 55+，安全。
        // 上界 160->190: 实测军绿真色色相主要在 140-188，高于 190
        // 的像素均为蓝色系（blue 分支优先），扩充对每日判定无冲突。
        green++;
      } else if (h < 80) {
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

  /// 色相 k-means(k=2)，在单位圆上聚类以正确处理环形色相（红 0/360 边界）。
  /// 用于分离"底色"和"文字色"——军棋棋子的底色和文字色通常是两种不同色相，
  /// 即使亮度接近（如黄底绿字），色相仍能区分。
  _KMeansResult _kMeansHue1D(List<double> hues) {
    final n = hues.length;
    if (n < 4) {
      return _KMeansResult(
        isText: List.filled(n, false),
        textCentroid: 0, bgCentroid: 0,
        textCount: 0, bgCount: n,
      );
    }
    // 映射到单位圆
    final xs = List<double>.filled(n, 0);
    final ys = List<double>.filled(n, 0);
    for (int i = 0; i < n; i++) {
      final rad = hues[i] * pi / 180;
      xs[i] = cos(rad);
      ys[i] = sin(rad);
    }
    // 初始中心：相距最远的两个点
    int i1 = 0;
    double maxD = -1;
    for (int i = 1; i < n; i++) {
      final d = (xs[i] - xs[0]) * (xs[i] - xs[0]) + (ys[i] - ys[0]) * (ys[i] - ys[0]);
      if (d > maxD) { maxD = d; i1 = i; }
    }
    if (maxD < 1e-6) {
      return _KMeansResult(
        isText: List.filled(n, false),
        textCentroid: hues[0], bgCentroid: hues[0],
        textCount: 0, bgCount: n,
      );
    }
    double c0x = xs[0], c0y = ys[0];
    double c1x = xs[i1], c1y = ys[i1];
    final asgn = List<bool>.filled(n, false);
    for (int iter = 0; iter < 20; iter++) {
      bool changed = false;
      for (int i = 0; i < n; i++) {
        final d0 = (xs[i] - c0x) * (xs[i] - c0x) + (ys[i] - c0y) * (ys[i] - c0y);
        final d1 = (xs[i] - c1x) * (xs[i] - c1x) + (ys[i] - c1y) * (ys[i] - c1y);
        final a = d0 < d1;
        if (a != asgn[i]) { asgn[i] = a; changed = true; }
      }
      if (!changed) break;
      double s0x = 0, s0y = 0, s1x = 0, s1y = 0;
      int n0 = 0, n1 = 0;
      for (int i = 0; i < n; i++) {
        if (asgn[i]) { s0x += xs[i]; s0y += ys[i]; n0++; }
        else { s1x += xs[i]; s1y += ys[i]; n1++; }
      }
      if (n0 > 0 && n1 > 0) {
        c0x = s0x / n0; c0y = s0y / n0;
        c1x = s1x / n1; c1y = s1y / n1;
      } else {
        break;
      }
    }
    final n0 = asgn.where((a) => a).length, n1 = n - n0;
    final bool c0IsText;
    if (n0 < n1) { c0IsText = true; }
    else if (n1 < n0) { c0IsText = false; }
    else {
      final mx = xs.reduce((a, b) => a + b) / n;
      final my = ys.reduce((a, b) => a + b) / n;
      final r0 = (c0x - mx) * (c0x - mx) + (c0y - my) * (c0y - my);
      final r1 = (c1x - mx) * (c1x - mx) + (c1y - my) * (c1y - my);
      c0IsText = r0 > r1;
    }
    double hFrom(double x, double y) => (atan2(y, x) * 180 / pi + 360) % 360;
    final c0h = hFrom(c0x, c0y);
    final c1h = hFrom(c1x, c1y);
    return _KMeansResult(
      isText: c0IsText ? asgn : asgn.map((a) => !a).toList(),
      textCentroid: c0IsText ? c0h : c1h,
      bgCentroid: c0IsText ? c1h : c0h,
      textCount: c0IsText ? n0 : n1,
      bgCount: c0IsText ? n1 : n0,
    );
  }

  /// 色相分离：收集 [region] 内像素，用色相聚类分离"底色"和"文字色"。
  /// 返回 (textColor, bgColor)；分离失败返回 null。
  /// 用于处理"底色和文字色亮度接近但色相不同"的棋子（如黄底绿字）。
  ({PieceColor textColor, PieceColor bgColor})? _recoverByHue(
      Uint8List buffer, int width, int height, Rect region) {
    final allPixels = _collectPixelsInRect(buffer, width, height, region, step: 1);
    if (allPixels.length < 20) return null;

    final validHues = <double>[];
    final validIdx = <int>[];
    for (int i = 0; i < allPixels.length; i++) {
      final hsv = allPixels[i].hsv;
      if (_isGlare(hsv)) continue;
      if (hsv.v > ColorDetectorConfig.overExposedV) continue;
      // 排除低饱和度背景（如黄色桌面，饱和度中位~0.36），
      // 棋子表面饱和度更高（绿0.77、黄0.93）。避免背景色混入色相分离。
      if (hsv.s < 0.50) continue;
      validHues.add(hsv.h);
      validIdx.add(i);
    }
    if (validHues.length < 4) return null;

    final hueK = _kMeansHue1D(validHues);
    final newTextHSV = <HSVColor>[];
    final newBgHSV = <HSVColor>[];
    for (int j = 0; j < validIdx.length; j++) {
      if (hueK.isText[j]) {
        newTextHSV.add(allPixels[validIdx[j]].hsv);
      } else {
        newBgHSV.add(allPixels[validIdx[j]].hsv);
      }
    }
    if (newTextHSV.length < 10 || newBgHSV.length < 10) return null;

    final newText = _classifyColors(newTextHSV).winner;
    final newBg = _classifyColors(newBgHSV).winner;
    if (newText == PieceColor.unknown || newBg == PieceColor.unknown) return null;
    if (newText == newBg) return null;

    debugPrint('ColorDetector: hue-separation recovered '
        'text=$newText bg=$newBg '
        '(cText=${hueK.textCentroid.toStringAsFixed(0)} '
        'cBg=${hueK.bgCentroid.toStringAsFixed(0)})');
    return (textColor: newText, bgColor: newBg);
  }

  /// 从 OCR 四边形角点计算文字基线方向。
  /// 4 角顺序 [TL, TR, BR, BL]，取 (TR-TL) 和 (BR-BL) 的均值归一化。
  Offset _directionFromCorners(List<Offset> corners) {
    if (corners.length < 4) return const Offset(1, 0);
    double dx = (corners[1].dx - corners[0].dx) + (corners[2].dx - corners[3].dx);
    double dy = (corners[1].dy - corners[0].dy) + (corners[2].dy - corners[3].dy);
    dx /= 2;
    dy /= 2;
    final len = sqrt(dx * dx + dy * dy);
    if (len < 1) return const Offset(1, 0);
    final v = Offset(dx / len, dy / len);
    debugPrint('ColorDetector: cornerPoints direction '
        'θ=${(atan2(dy, dx) * 180 / pi).toStringAsFixed(1)}°');
    return v;
  }

  /// PCA 计算文字主方向。
  /// 对文字像素坐标集做主成分分析，返回沿文字方向单位向量。
  Offset _textDirectionPCA(List<Offset> textPixels) {
    if (textPixels.length < 5) return const Offset(1, 0);

    double mx = 0, my = 0;
    for (final p in textPixels) { mx += p.dx; my += p.dy; }
    mx /= textPixels.length;
    my /= textPixels.length;

    double cxx = 0, cyy = 0, cxy = 0;
    for (final p in textPixels) {
      final dx = p.dx - mx;
      final dy = p.dy - my;
      cxx += dx * dx;
      cyy += dy * dy;
      cxy += dx * dy;
    }
    cxx /= textPixels.length;
    cyy /= textPixels.length;
    cxy /= textPixels.length;

    final theta = atan2(2 * cxy, cxx - cyy) / 2;
    final vx = cos(theta);
    final vy = sin(theta);

    debugPrint('ColorDetector: PCA direction θ=${(theta * 180 / pi).toStringAsFixed(1)}° '
        'v=(${vx.toStringAsFixed(3)},${vy.toStringAsFixed(3)}) '
        'n=${textPixels.length}');
    return Offset(vx, vy);
  }

  /// 从文字像素坐标和方向向量计算紧边框（无 margin，紧贴文字）。
  /// 返回 (旋转四边形4角, axis-aligned外接盒)。
  (List<Offset> tightQuad, Rect axisBounds) _tightBoxFromProjection(
      List<Offset> textPixels, Offset vDir, Offset uDir, Size imageSize) {
    if (textPixels.isEmpty) {
      final full = Rect.fromLTWH(0, 0, imageSize.width, imageSize.height);
      return ([Offset.zero, Offset.zero, Offset.zero, Offset.zero], full);
    }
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
    final quad = [tl, tr, br, bl];
    return (quad, Rect.fromLTRB(
      min(min(tl.dx, tr.dx), min(br.dx, bl.dx)).clamp(0, imageSize.width),
      min(min(tl.dy, tr.dy), min(br.dy, bl.dy)).clamp(0, imageSize.height),
      max(max(tl.dx, tr.dx), max(br.dx, bl.dx)).clamp(0, imageSize.width),
      max(max(tl.dy, tr.dy), max(br.dy, bl.dy)).clamp(0, imageSize.height),
    ));
  }

  /// 将 tightQuad 沿文字方向等比扩展，然后取 axis-aligned 外接作为蓝框。
  /// [ratio] 每侧扩展比例（0.25 = 每边向外扩 25%）。
  Rect _expandQuadBounds(
      List<Offset> quad, Offset vDir, Offset uDir, double ratio, Size imageSize) {
    // 将 4 角投影到 v/u 轴，得到当前范围
    double minV = double.infinity, maxV = double.negativeInfinity;
    double minU = double.infinity, maxU = double.negativeInfinity;
    for (final p in quad) {
      final pv = p.dx * vDir.dx + p.dy * vDir.dy;
      final pu = p.dx * uDir.dx + p.dy * uDir.dy;
      if (pv < minV) minV = pv; if (pv > maxV) maxV = pv;
      if (pu < minU) minU = pu; if (pu > maxU) maxU = pu;
    }
    final vSpan = maxV - minV;
    final uSpan = maxU - minU;
    minV -= vSpan * ratio;
    maxV += vSpan * ratio;
    minU -= uSpan * ratio;
    maxU += uSpan * ratio;
    // 按扩展后的范围重新计算 4 角
    final el = Offset(minV * vDir.dx + minU * uDir.dx, minV * vDir.dy + minU * uDir.dy);
    final er = Offset(maxV * vDir.dx + minU * uDir.dx, maxV * vDir.dy + minU * uDir.dy);
    final ebr = Offset(maxV * vDir.dx + maxU * uDir.dx, maxV * vDir.dy + maxU * uDir.dy);
    final ebl = Offset(minV * vDir.dx + maxU * uDir.dx, minV * vDir.dy + maxU * uDir.dy);
    // 取 axis-aligned 外接
    return Rect.fromLTRB(
      min(min(el.dx, er.dx), min(ebr.dx, ebl.dx)).clamp(0, imageSize.width),
      min(min(el.dy, er.dy), min(ebr.dy, ebl.dy)).clamp(0, imageSize.height),
      max(max(el.dx, er.dx), max(ebr.dx, ebl.dx)).clamp(0, imageSize.width),
      max(max(el.dy, er.dy), max(ebr.dy, ebl.dy)).clamp(0, imageSize.height),
    );
  }

  /// 采样四边形外侧 [pixelOffset] 像素处的亮度值，用于估算背景亮度。
  List<double> _sampleOutsideQuad(
    List<Offset> quad,
    Uint8List buffer,
    int width,
    int height, {
    double pixelOffset = ColorDetectorConfig.outsideSampleOffset,
  }) {
    final values = <double>[];
    final center = _quadCenter(quad);

    for (int i = 0; i < 4; i++) {
      final p1 = quad[i];
      final p2 = quad[(i + 1) % 4];

      final edx = p2.dx - p1.dx;
      final edy = p2.dy - p1.dy;
      final elen = sqrt(edx * edx + edy * edy);
      if (elen < 1) continue;

      // 向外法向量（指向远离中心的方向）
      double ndx = -edy / elen;
      double ndy = edx / elen;
      final midX = (p1.dx + p2.dx) / 2;
      final midY = (p1.dy + p2.dy) / 2;
      if (ndx * (midX - center.dx) + ndy * (midY - center.dy) > 0) {
        ndx = -ndx;
        ndy = -ndy;
      }

      // 沿边均匀采样
      final int n = elen.round().clamp(2, 200);
      for (int s = 0; s < n; s++) {
        final t = n > 1 ? s / (n - 1) : 0.5;
        final sx = (p1.dx + t * edx + pixelOffset * ndx).round();
        final sy = (p1.dy + t * edy + pixelOffset * ndy).round();
        if (sx >= 0 && sx < width && sy >= 0 && sy < height) {
          final idx = (sy * width + sx) * 4;
          values.add((buffer[idx] + buffer[idx + 1] + buffer[idx + 2]) / 3);
        }
      }
    }
    return values;
  }

  /// 四边形几何中心
  Offset _quadCenter(List<Offset> quad) {
    double cx = 0, cy = 0;
    for (final p in quad) { cx += p.dx; cy += p.dy; }
    return Offset(cx / quad.length, cy / quad.length);
  }

  /// 判断点是否在凸四边形内部。
  bool _pointInQuad(Offset p, List<Offset> quad) {
    // 先计算 widing（顺时针/逆时针）
    double sa = 0;
    for (int i = 0; i < 4; i++) {
      final a = quad[i];
      final b = quad[(i + 1) % 4];
      sa += (a.dx * b.dy - a.dy * b.dx);
    }
    final bool isCCW = sa > 0;

    for (int i = 0; i < 4; i++) {
      final a = quad[i];
      final b = quad[(i + 1) % 4];
      final cross = (b.dx - a.dx) * (p.dy - a.dy) -
          (b.dy - a.dy) * (p.dx - a.dx);
      if (isCCW) {
        if (cross < -1.0) return false;
      } else {
        if (cross > 1.0) return false;
      }
    }
    return true;
  }

  /// 取四边形上边（TL→TR）方向作为 X 轴单位向量。
  Offset _quadDirection(List<Offset> quad) {
    if (quad.length < 2) return const Offset(1, 0);
    double dx = quad[1].dx - quad[0].dx;
    double dy = quad[1].dy - quad[0].dy;
    final len = sqrt(dx * dx + dy * dy);
    if (len < 1) return const Offset(1, 0);
    return Offset(dx / len, dy / len);
  }

  /// 沿 uDir（文字高度方向）将四边形对称外扩 [ratio] 比例。
  /// 用于收缩前给橙色框补边距，避免 ML Kit 的 cornerPoints 在高度方向截断文字。
  /// quad 顺序 [TL, TR, BR, BL]，TL/BL 在 U 一侧，TR/BR 在另一侧。
  List<Offset> _expandQuadAlongU(
      List<Offset> quad, Offset uDir, double ratio) {
    if (quad.length < 4) return quad;
    final u0 = quad[0].dx * uDir.dx + quad[0].dy * uDir.dy;
    final u1 = quad[1].dx * uDir.dx + quad[1].dy * uDir.dy;
    final uSpan = (u1 - u0).abs();
    final amt = uSpan * ratio;
    Offset shift(Offset p, double uVal) {
      final sign = uVal > u0 ? 1.0 : -1.0;
      return Offset(p.dx + sign * amt * uDir.dx,
          p.dy + sign * amt * uDir.dy);
    }
    return [
      shift(quad[0], u0),
      shift(quad[1], u1),
      shift(quad[2], u1),
      shift(quad[3], u0),
    ];
  }

  // ===================================================================
  // 接缝裁剪：确保像素采样不跨过两颗棋子之间的物理接缝
  // ===================================================================

  /// 判断点是否在接缝线的己侧（不跨越到对面棋子）。
  /// 以 seamLine 为分界，点在 textRegion 中心所在的那一侧为"己侧"。
  bool _isOnOwnSideOfSeam(Offset point, SeamLine seamLine, {Rect? referenceRect}) {
    final double side = seamLine.sideOf(point);
    // 如果 referenceRect 已知，用它的中心判断哪侧是"己侧"
    if (referenceRect != null) {
      final double refSide = seamLine.sideOf(referenceRect.center);
      // 同侧：符号相同（都 > 0 或都 < 0，或都 ≈ 0）
      return (side * refSide) >= -1.0; // 允许点在接缝线上（side ≈ 0）
    }
    // 无参考区域时，默认 seamLine.sideOf(point) <= 0 为己侧
    return side <= 1.0;
  }

  /// 将矩形裁剪到接缝线的己侧。
  /// 返回裁剪后的矩形，如果矩形被完全裁掉则返回 null。
  Rect? _clipRectToSeamOwnSide(Rect rect, SeamLine? seamLine) {
    if (seamLine == null) return rect;

    if (seamLine.isHorizontal) {
      // 水平分割线：y = seamLine.start.dy
      final splitY = seamLine.start.dy;
      final centerY = rect.center.dy;
      if (centerY < splitY) {
        // 上方棋子：裁剪底部到分割线
        return Rect.fromLTRB(rect.left, rect.top, rect.right, splitY);
      } else {
        // 下方棋子：裁剪顶部到分割线
        return Rect.fromLTRB(rect.left, splitY, rect.right, rect.bottom);
      }
    } else {
      // 垂直分割线：x = seamLine.start.dx
      final splitX = seamLine.start.dx;
      final centerX = rect.center.dx;
      if (centerX < splitX) {
        // 左侧棋子：裁剪右边界到分割线
        return Rect.fromLTRB(rect.left, rect.top, splitX, rect.bottom);
      } else {
        // 右侧棋子：裁剪左边界到分割线
        return Rect.fromLTRB(splitX, rect.top, rect.right, rect.bottom);
      }
    }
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

  /// 绘制旋转四边形（4 条边）
  void _drawQuad(Uint8List buf, int w, int h, List<Offset> corners, int r, int g, int b) {
    for (int i = 0; i < 4; i++) {
      final p1 = corners[i];
      final p2 = corners[(i + 1) % 4];
      _drawLine(buf, w, h, p1.dx.round(), p1.dy.round(),
          p2.dx.round(), p2.dy.round(), r, g, b);
    }
  }

  /// 填充圆点
  void _drawDot(Uint8List buf, int w, int h, double x, double y, int r, int g, int b, {int radius = 3}) {
    final cx = x.round(), cy = y.round();
    for (int dy = -radius; dy <= radius; dy++) {
      for (int dx = -radius; dx <= radius; dx++) {
        if (dx * dx + dy * dy <= radius * radius) {
          _setPixel(buf, w, h, cx + dx, cy + dy, r, g, b);
        }
      }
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

  /// 基于饱和度的底色采样（方案C）。
  /// 在橙色框（cornerPoints）或 textRegion 内扫描所有像素，
  /// 排除高饱和度像素（文字笔画），剩余像素的主色即为底色。
  /// 适用于跨棋子场景：文字和底色亮度接近但饱和度不同。
  PieceColor _sampleBgBySaturation(
      Uint8List buf, int w, int h, Rect textRegion, List<Offset>? cornerPoints, [SeamLine? seamLine]) {
    // 确定扫描范围：优先用 cornerPoints 围成的四边形，否则用 textRegion
    final List<Offset> scanQuad;
    if (cornerPoints != null && cornerPoints.length >= 4) {
      scanQuad = cornerPoints.sublist(0, 4);
    } else {
      scanQuad = [
        Offset(textRegion.left, textRegion.top),
        Offset(textRegion.right, textRegion.top),
        Offset(textRegion.right, textRegion.bottom),
        Offset(textRegion.left, textRegion.bottom),
      ];
    }

    // 计算四边形外接矩形作为扫描范围
    double qx0 = double.infinity, qy0 = double.infinity;
    double qx1 = double.negativeInfinity, qy1 = double.negativeInfinity;
    for (final p in scanQuad) {
      if (p.dx < qx0) qx0 = p.dx; if (p.dy < qy0) qy0 = p.dy;
      if (p.dx > qx1) qx1 = p.dx; if (p.dy > qy1) qy1 = p.dy;
    }

    final bgPixels = <HSVColor>[];
    final textPixels = <HSVColor>[];

    for (int py = qy0.round().clamp(0, h - 1);
         py <= qy1.round().clamp(0, h - 1); py += 2) {
      for (int px = qx0.round().clamp(0, w - 1);
           px <= qx1.round().clamp(0, w - 1); px += 2) {
        final mp = Offset(px.toDouble(), py.toDouble());
        if (!_pointInQuad(mp, scanQuad)) continue;

        // 接缝裁剪：跳过对面棋子的像素
        if (seamLine != null && !_isOnOwnSideOfSeam(mp, seamLine, referenceRect: textRegion)) continue;

        final idx = (py * w + px) * 4;
        final r = buf[idx], g = buf[idx + 1], b = buf[idx + 2];
        final hsv = HSVColor.fromRgb(r, g, b);

        // 排除反光和过曝
        if (_isGlare(hsv)) continue;
        if (hsv.v > 0.92) continue;
        // 排除纯黑（黑线/阴影）
        if (hsv.v < 0.05) continue;

        // 高饱和度 = 文字笔画，低饱和度 = 底色/棋子体
        if (hsv.s > 0.25 && hsv.v > 0.15) {
          textPixels.add(hsv);
        } else {
          bgPixels.add(hsv);
        }
      }
    }

    debugPrint('ColorDetector: saturationFallback text=${textPixels.length} '
        'bg=${bgPixels.length} in quad(${scanQuad.length} pts)');

    if (bgPixels.length < 10) return PieceColor.unknown;

    final result = _classifyColors(bgPixels);
    return result.winner;
  }

  /// 保存带标注的调试图片到 [appDir]/debug_ocr/ 目录。
  /// 标注内容：
  ///   - 黄色点：文字像素（k-means 分离出的文字笔画像素）
  ///   - 红色旋转四边形：tightQuad — 包住文字的最小旋转矩形（用户方法：两字连线为 X 轴，投影取极值）
  ///   - 蓝色框：tightBox — 红框的 axis-aligned 外接（底色扫描范围）
  ///   - 橙色四边形：cornerPoints — ML Kit 返回的原始 OCR 四边形
  ///   - 绿色点 & 连线：两个字几何中心及连线（绿线方向 = X 轴方向）
  ///   - 绿色/青色矩形框：底色采样区域（扩展 20% / 两字缝隙）
  ///   - 品红射线：本棋子 → 相邻棋子的边界方向
  ///   - 白色十字：红框（tightQuad）中心（与两字连线中点基本接近）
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
    List<Offset>? tightQuad,
    Offset? charCenter1,
    Offset? charCenter2,
    List<Offset>? cornerPoints,
    double? splitX,
    Rect? scanArea,
    SeamLine? seamLine,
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

    // 1. 红色旋转四边形：最小旋转矩形（文字像素在方向轴上的投影极值）
    if (tightQuad != null && tightQuad.length == 4) {
      _drawQuad(buf, width, height, tightQuad, 255, 0, 0);
    } else {
      _drawRect(buf, width, height, textRegion, 255, 0, 0);
    }

    // 1.1 蓝色虚线框：axis-aligned 外接（对比用）
    if (tightBox != null && tightQuad != null) {
      _drawRect(buf, width, height, tightBox, 0, 0, 255);
    }

    // 1.2 橙色四边形：原始 OCR 角点（cornerPoints）
    if (cornerPoints != null) {
      final n = cornerPoints.length;
      if (n >= 4) {
        _drawQuad(buf, width, height, cornerPoints.sublist(0, 4), 255, 165, 0);
      }
      if (n >= 8) {
        _drawQuad(buf, width, height, cornerPoints.sublist(4, 8), 255, 200, 0);
      }
    }

    // 1.5 绿色点 & 连线：两个字几何中心
    if (charCenter1 != null) {
      _drawDot(buf, width, height, charCenter1.dx, charCenter1.dy, 0, 255, 0, radius: 4);
    }
    if (charCenter2 != null) {
      _drawDot(buf, width, height, charCenter2.dx, charCenter2.dy, 0, 255, 0, radius: 4);
    }
    if (charCenter1 != null && charCenter2 != null) {
      _drawLine(buf, width, height,
          charCenter1.dx.round(), charCenter1.dy.round(),
          charCenter2.dx.round(), charCenter2.dy.round(),
          0, 255, 0);
    }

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

    // 4. 白色十字：红框（tightQuad）几何中心
    //   优先级：红框四角均值 → thisPieceCenter（两字中点）→ 蓝框中心 → 文字框中心
    Offset? tightQuadCenter;
    if (tightQuad != null && tightQuad.length == 4) {
      double tqx = 0, tqy = 0;
      for (final p in tightQuad) { tqx += p.dx; tqy += p.dy; }
      tightQuadCenter = Offset(tqx / 4, tqy / 4);
    }
    final center = tightQuadCenter ?? thisPieceCenter ?? tightBox?.center ?? textRegion.center;
    final cx = center.dx.round();
    final cy = center.dy.round();
    for (int i = -6; i <= 6; i++) {
      _setPixel(buf, width, height, cx + i, cy, 255, 255, 255);
      _setPixel(buf, width, height, cx, cy + i, 255, 255, 255);
    }

    // 1.6 黑色竖线：两颗棋子相邻的相接线（splitX）。
    // 该线由 OCR 文字边界推算，不受手指干扰，必为竖直直线，用于核对分割位置是否准确。
    // 黑线高度限制在 scanArea 范围内（棋子所在区域），不画全图。
    if (splitX != null) {
      final bx = splitX.round().clamp(0, width - 1);
      final y0 = scanArea != null ? scanArea.top.round().clamp(0, height - 1) : 0;
      final y1 = scanArea != null ? scanArea.bottom.round().clamp(0, height - 1) : height - 1;
      // 3px 宽，确保清晰可见
      for (int d = -1; d <= 1; d++) {
        final x = (bx + d).clamp(0, width - 1);
        _drawLine(buf, width, height, x, y0, x, y1, 0, 0, 0);
      }
    }

    // 1.7 接缝线：物理检测到的两颗棋子之间的真实边界（白色虚线）。
    // 比 splitX 更可靠，因为它基于像素梯度突变而非 OCR 几何估算。
    if (seamLine != null) {
      final sx = seamLine.start.dx.round().clamp(0, width - 1);
      final sy = seamLine.start.dy.round().clamp(0, height - 1);
      final ex = seamLine.end.dx.round().clamp(0, width - 1);
      final ey = seamLine.end.dy.round().clamp(0, height - 1);
      // 用白色粗线绘制（5px 宽），与 splitX 的黑色线对比
      for (int d = -2; d <= 2; d++) {
        if (seamLine.isHorizontal) {
          final y = (sy + d).clamp(0, height - 1);
          _drawLine(buf, width, height, sx, y, ex, y, 255, 255, 255);
        } else {
          final x = (sx + d).clamp(0, width - 1);
          _drawLine(buf, width, height, x, sy, x, ey, 255, 255, 255);
        }
      }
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


