import 'dart:async';
import 'dart:io';
import 'dart:math' show sqrt, cos, sin, pi, min, max, atan2;
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/piece_color.dart';
import '../utils/text_region_utils.dart';
import 'seam_detector.dart';
import 'color_classifier.dart';
import 'piece_drift.dart';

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
  // 橙框收缩的比例类参数。原先还有 shrinkSigmaMultiplier / shrinkThresholdMin /
  // shrinkThresholdMax（按"框外亮度中位数 ± Nσ"判文字像素），已随缺陷1 修复删除：
  // 判据改成框内 RGB 聚类 + 边界一圈定底色，不再需要阈值。见 analyzeColor 方案A。
  // tightQuad 收缩前对橙框 Y 方向扩展比例（避免截断文字，调参阶段启用）
  static const double textExpandYRatio = 0.08;
  // 蓝框：tightQuad 每侧扩展比例
  static const double tightQuadExpandRatio = 0.25;
  // 橙框外侧背景采样偏移（像素）
  static const double outsideSampleOffset = 3.0;
  // 底色判定：区域边界一圈的宽度（像素）。棋子是圆角方块、字在中间，
  // 所以边界一圈必然是底色。用它替代"少数簇=字"——后者在粗白字上失效
  // （实测字占 45~50% 像素，比底色还多，见 _kMeansPixelRgb2 注释）。
  static const double bgRingDepth = 5.0;
  // 反光定义：高亮度 + 低饱和度 = 镜面反光白点
  static const double glareVHigh = 0.85;
  static const double glareSLow = 0.15;
  // 过曝：任意接近纯白
  static const double overExposedV = 0.92;
  // 反漂移只修彩色像素的色相；近中性白/灰像素走基线规则，避免中性被反推出色相
  static const double kDeDriftMinSaturation = 0.15;

  // 出画触发（面到边界）：定位框停在画面内侧时，若"棋子面色"的饱和带紧贴
  // 画面边缘，则认定该面本身越出画面，把该侧角点外扩到边界走"认准"读取。
  // 边缘带**亮度**下界：真出画子的可见面是明亮的纯色棋面（实测 V≈0.82）；
  // 而画面外的黑边/暗背景像素（如浅色边上 UI 的黑色条）虽在 HSV 里"高饱和"
  // （暗像素 delta/max 可很大），但亮度极低（实测 V≈0.02–0.07），据此分离。
  static const double kFaceBorderMinValue = 0.45;
  // 边缘带**中位饱和度**下界：真出画子可见面 S=190–243/255≈0.75–0.95。
  static const double kFaceBorderMinSat = 0.72;
  // 边缘带色相与框内面色代理的最大差（度）。真出画子同色相（Δ≈0–28°）。
  static const double kFaceBorderHueTol = 20.0;
  // 框内面色（含内环带）自身的饱和度下界：面色不饱和时无法可靠判定"面到边界"。
  static const double kFaceBorderMinFaceSat = 0.50;
}

class ColorDetector {

  /// 是否保存调试图片（带标注框线）
  bool saveDebugImages = false;

  /// [诊断专用] 颜色管线探针汇聚点。默认 null = 关闭，零行为影响。
  ///
  /// 非 null 时，[analyzeColor] 的 quad 分支会通过它吐出中间量
  /// （采样像素数、簇中位数、反漂移后中位数、投票与胜出），供设备端探针打印。
  /// **只读诊断，不改动任何控制流/阈值/输出。**
  static void Function(String)? debugSink;

  void _diag(String s) {
    final sink = debugSink;
    if (sink != null) sink(s);
  }

  static String _fmtRectDiag(Rect r) =>
      '${_n(r.left)},${_n(r.top)},${_n(r.right)},${_n(r.bottom)}';

  /// [诊断专用] 一组 HSVColor 的逐通道中位数 RGB。
  static (int, int, int) _medianRgbOf(List<HSVColor> xs) {
    if (xs.isEmpty) return (0, 0, 0);
    final r = xs.map((c) => c.r).toList()..sort();
    final g = xs.map((c) => c.g).toList()..sort();
    final b = xs.map((c) => c.b).toList()..sort();
    int m(List<int> a) => a[(a.length - 1) ~/ 2];
    return (m(r), m(g), m(b));
  }

  /// [诊断专用] 复刻 [_classifyColors] 的单像素反漂移门（供中位代表像素用）。
  static HSVColor _deDriftOne(HSVColor c) {
    if (ColorDrift.isSaturatedOrClipped(c)) return c;
    if (ColorDrift.inDomain(c) &&
        c.s > ColorDetectorConfig.kDeDriftMinSaturation) {
      return ColorDrift.deDrift(c);
    }
    return c;
  }

  /// [诊断专用] 复刻 [_classifyColors] 喂给分类器的像素列表。
  static List<HSVColor> _deDriftAll(List<HSVColor> colors) {
    final de = <HSVColor>[];
    for (final c in colors) {
      if (ColorDrift.isSaturatedOrClipped(c)) continue;
      if (ColorDrift.inDomain(c) &&
          c.s > ColorDetectorConfig.kDeDriftMinSaturation) {
        de.add(ColorDrift.deDrift(c));
      } else {
        de.add(c);
      }
    }
    return de;
  }

  static String _fmtVotesDiag(Map<PieceColor, int> v) =>
      'r${v[PieceColor.red]} b${v[PieceColor.blue]} g${v[PieceColor.green]} '
      'y${v[PieceColor.yellow]} k${v[PieceColor.black]} w${v[PieceColor.white]}';
  /// 鍒嗘瀽妫嬪瓙棰滆壊銆?
  /// [imagePath] - 瀹屾暣鍥惧儚璺緞
  /// [textRegion] - OCR璇嗗埆鍑虹殑鏂囧瓧鍖哄煙
  /// 杩斿洖鏂囧瓧棰滆壊鍜屽簳鑹插垎鏋愮粨鏋溿€?
  Future<PieceColorAnalysis> analyzeColor(
    String imagePath,
    Rect textRegion, {
    List<Offset>? cornerPoints,
    List<Rect>? siblingTextRegions,
    List<List<Offset>>? siblingQuads,
    Offset? adjacentPieceCenter,
    Offset? thisPieceCenter,
    Offset? charCenter1,
    Offset? charCenter2,
    double? splitX,
    SeamLine? seamLine,
    bool trustedTightQuad = false,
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

      // 钳制只作用于**本棋子采样**：定位器可能返回探出画面的角点（负/越界坐标），
      // 这里把 cornerPoints 夹到画面内，使 quad-shrink/"认准"读取只采可见面。
      // 而**兄弟几何**（processPhoto 用的 boundingBox/seamLine/adjacentPieceCenter）
      // 保持未钳制——故一颗棋子的钳制不会改变另一颗的结果（解耦，见 Fix2）。
      final double wD = width.toDouble(), hD = height.toDouble();
      if (cornerPoints != null && cornerPoints.isNotEmpty) {
        cornerPoints = cornerPoints
            .map((p) => Offset(p.dx.clamp(0.0, wD), p.dy.clamp(0.0, hD)))
            .toList();
      }

      // A locator-trusted tight quad is the physical piece boundary. Read
      // colour directly from its oriented edges/centre and never derive an
      // axis-aligned box: for a rotated piece the AABB reaches into the
      // neighbour and flips bg/text. If the oriented read fails, leave the
      // colour unknown instead of falling back to the AABB.
      if (trustedTightQuad && cornerPoints != null && cornerPoints.length >= 4) {
        final oriented = cornerPoints;
        final direct = _cutedgeRead(
              buffer, width, height, oriented,
              requireUniformBand: true,
            ) ??
            _cutedgeRead(buffer, width, height, oriented);
        if (direct != null) {
          return PieceColorAnalysis(
            textColor: direct.textColor,
            bgColor: direct.bgColor,
            glareRatio: 0.0,
          );
        }
        return const PieceColorAnalysis(
          textColor: PieceColor.unknown,
          bgColor: PieceColor.unknown,
        );
      }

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
      /// 区域边界一圈是否由"彩色度更高"的那一簇占据。
      /// true = 彩色是底色、白色那团是粗字（蓝底白字）。
      /// false = 白色那团是底色、彩色是字（白底红字）。
      /// 用于给色相分离加一条窄门禁，见 `_recoverByHue`。
      bool coloredOwnsBorder = false;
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
          // 【缺陷1 修复】这里原来会算 bgMedian/bgStd/threshold，然后用
          // "|亮度 - bgMedian| > threshold" 判定文字像素。已删除。
          //
          // 原因：bgMedian 采自 OCR 框**外侧 3px 一圈**。框一旦偏移（见 D1），
          // 那一圈采到的就不是本棋子的底色（可能是隔壁棋子或手指），
          // 于是真正的底色被当成"偏离背景"→ 判成文字，整体反转。
          // 现在改成在框内按 RGB 聚类、用**边界一圈**判定底色，见下方调用。
          //
          // `bgSamples` 仅保留作角点是否可用的合理性检查。

          // 3. 扫描橙框内的所有像素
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

          // 【缺陷1 修复】原来是"|亮度 - 框外中位数| > 阈值就算文字"。
          // 那个"框外中位数"来自 OCR 框外侧 3px 一圈，一旦框偏（D1）就会采到
          // 隔壁棋子或手指，底色参照物整个换人。实测蓝底白字棋子因此有 53%
          // 被判成"白底蓝字"（18/34）。
          // 现在改成**框内按 RGB 聚类、多数簇 = 底色**，不再依赖框外采样。
          final scanPixels = <_CollectedPixel>[];
          for (int py = qy0.round().clamp(0, height - 1);
               py <= qy1.round().clamp(0, height - 1); py += 2) {
            for (int px = qx0.round().clamp(0, width - 1);
                 px <= qx1.round().clamp(0, width - 1); px += 2) {
              final mp = Offset(px.toDouble(), py.toDouble());
              if (!_pointInQuad(mp, scanQuad)) continue;
              // 限制扫描范围到单颗棋子区域（effectiveRegion），
              // 避免 subCorners 覆盖两颗棋子导致扫描混合
              if (!effectiveRegion.contains(mp)) continue;
              // 轮廓互斥采样：跳过落在"另一颗已定位棋子轮廓"内的像素，
              // 否则位置重叠的两颗棋子会把彼此底色/文字色互相污染。
              if (_inAnySiblingQuad(mp, siblingQuads)) continue;

              // 接缝裁剪：跳过属于对面棋子的像素
              if (seamLine != null && !_isOnOwnSideOfSeam(mp, seamLine, referenceRect: textRegion)) continue;

              final idx = (py * width + px) * 4;
              final r = buffer[idx], g = buffer[idx + 1], b = buffer[idx + 2];
              final bright = (r + g + b) / 3;
              final hsv = HSVColor.fromRgb(r, g, b);
              textRegionPixelCount++;
              if (_isGlare(hsv)) { glarePixelCount++; continue; }
              scanPixels.add(_CollectedPixel(
                  x: px, y: py, brightness: bright, hsv: hsv));
            }
          }

          if (scanPixels.length > 20) {
            // 底色判定用 effectiveRegion 边界一圈（棋子边缘必然是底色）。
            final ring = ColorDetectorConfig.bgRingDepth;
            final ringMask = scanPixels
                .map((sp) => sp.x - effectiveRegion.left < ring ||
                    effectiveRegion.right - sp.x < ring ||
                    sp.y - effectiveRegion.top < ring ||
                    effectiveRegion.bottom - sp.y < ring)
                .toList();
            final kRes = _kMeansPixelRgb2(scanPixels, ringMask: ringMask);
            coloredOwnsBorder = _coloredOwnsBorder(scanPixels, kRes, ringMask);
            for (int i = 0; i < scanPixels.length; i++) {
              final sp = scanPixels[i];
              if (kRes.isText[i]) {
                textHSV.add(sp.hsv);
                textPx.add(Offset(sp.x.toDouble(), sp.y.toDouble()));
                final pv = sp.x * vDir.dx + sp.y * vDir.dy;
                final pu = sp.x * uDir.dx + sp.y * uDir.dy;
                if (pv < minV) minV = pv; if (pv > maxV) maxV = pv;
                if (pu < minU) minU = pu; if (pu > maxU) maxU = pu;
              } else {
                bgHSV.add(sp.hsv);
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

            // [诊断专用] quad 分支全链路转储（仅 debugSink != null 时触发）。
            if (debugSink != null) {
              final tm = _medianRgbOf(textHSV);
              final bm = _medianRgbOf(bgHSV);
              final tmDe = _deDriftOne(HSVColor.fromRgb(tm.$1, tm.$2, tm.$3));
              final bmDe = _deDriftOne(HSVColor.fromRgb(bm.$1, bm.$2, bm.$3));
              final tv = ColorClassifier.classify(_deDriftAll(textHSV));
              final bv = ColorClassifier.classify(_deDriftAll(bgHSV));
              _diag('path=quad|scanPx=${scanPixels.length}'
                  '|textN=${textHSV.length}|bgN=${bgHSV.length}');
              _diag('quad|eff=${_fmtRectDiag(effectiveRegion)}'
                  '|scanQuad=${_fmtPoints(scanQuad)}'
                  '|tightQuad=${_fmtPoints(tightQuad)}');
              _diag('textMed=${tm.$1},${tm.$2},${tm.$3}'
                  '|bgMed=${bm.$1},${bm.$2},${bm.$3}|captured');
              _diag('textDe=${tmDe.r},${tmDe.g},${tmDe.b}'
                  '|bgDe=${bmDe.r},${bmDe.g},${bmDe.b}|dedrifted');
              _diag('text=${textColor.name}|bg=${bgColor.name}'
                  '|textVotes=[${_fmtVotesDiag(tv.votes)}]'
                  '|bgVotes=[${_fmtVotesDiag(bv.votes)}]');
            }
          }
        }
      }

      // ========== 方案 B：k-means 回退（无 cornerPoints 或收缩失败） ==========
      if (tightQuad == null) {
        _diag('path=fallback'); // [诊断专用]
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
          // ---- k-means(k=2) 按 RGB 分离文字/背景 ----
          // 【缺陷1 修复】原为 `_kMeansBrightness1D`（按亮度）。白字与浅蓝底
          // 亮度接近，亮度轴分不开；且"少数簇=字"在粗白字上失效。
          // 详见 _kMeansPixelRgb2 注释。
          // 底色判定用 effectiveRegion 边界一圈（棋子边缘必然是底色）。
          final ring = ColorDetectorConfig.bgRingDepth;
          final ringMask = allPixels
              .map((p) => p.x - effectiveRegion.left < ring ||
                  effectiveRegion.right - p.x < ring ||
                  p.y - effectiveRegion.top < ring ||
                  effectiveRegion.bottom - p.y < ring)
              .toList();
          final kResult = _kMeansPixelRgb2(allPixels, ringMask: ringMask);
          coloredOwnsBorder = _coloredOwnsBorder(allPixels, kResult, ringMask);
          final ringSplit = _ringSplit(kResult, ringMask, allPixels);
          debugPrint('ColorDetector: k-means fallback text=${kResult.textCount} '
              'bg=${kResult.bgCount} '
              'cText=${kResult.textCentroid.toStringAsFixed(1)} '
              'cBg=${kResult.bgCentroid.toStringAsFixed(1)} '
              'ringText=${ringSplit.$1} ringBg=${ringSplit.$2}');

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
      // ========== 色相分离 ==========
      // 亮度分离（方案A/B）依赖"框内哪个簇是文字"，而 OCR 框是紧贴文字的：
      // 黄底绿字时绿字更暗会被分反，营长这种粗笔画黄字在框内又会占多数。
      // 色相分离用"面积多数 = 底色"来分，方向不同、失效模式也不同，
      // 所以它【无条件】接管——这是实测结论，不是保守选择：
      //   区域级台架（test/color_region_accuracy_test.dart，25 条真实 OCR 框）
      //     只用亮度分离            底色 60% 字色 76% 全对 56%
      //     有条件接管(试过，弃用)  底色 72% 字色 76% 全对 72%
      //     无条件接管(采用)        底色 88% 字色 92% 全对 88%
      // 曾试过"只在 primary 不自洽时接管"，结果反而更差并让 4 张已认对的图回归。
      // A locator-supplied tight quad is already the physical piece boundary.
      // Read bg/text straight from that oriented quad and bypass the whole-bbox
      // hue override, which is tuned for inflated OCR boxes.
      var directQuadRead = false;
      if (trustedTightQuad && cornerPoints != null && cornerPoints.length >= 4) {
        final direct = _cutedgeRead(
            buffer, width, height, cornerPoints,
            requireUniformBand: true);
        if (direct != null) {
          textColor = direct.textColor;
          bgColor = direct.bgColor;
          textHSV
            ..clear()
            ..addAll(direct.text);
          bgHSV
            ..clear()
            ..addAll(direct.bg);
          directQuadRead = true;
          if (debugSink != null) {
            final bm = _medianRgbOf(direct.bg);
            final tm = _medianRgbOf(direct.text);
            _diag('directquad|trigger=true|bg=${direct.bgColor.name}'
                '|text=${direct.textColor.name}'
                '|bgMed=${bm.$1},${bm.$2},${bm.$3}'
                '|textMed=${tm.$1},${tm.$2},${tm.$3}'
                '|bandN=${direct.bg.length}|textN=${direct.text.length}');
          }
        } else if (debugSink != null) {
          _diag('directquad|trigger=true|result=null');
        }
      }

      final recovered = directQuadRead
          ? null
          : _recoverByHue(buffer, width, height, hueRegion,
              whiteMassIsText: coloredOwnsBorder, siblingQuads: siblingQuads);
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

      // ========== 冲突消解：文字与底色物理上必然不同色 ==========
      // 真实棋子的文字和底色是两种可区分的颜色（可读性设计）。
      // 闪光灯下绿底/黄底色相都漂移到 40-50°（黄绿模糊区 15-80°），
      // 模糊区像素依赖 G/B 比值分类，阈值附近容易整体误判（如黄底被判绿）。
      // 依据物理不变量消解冲突：
      //   1. 文字色相明确为绿（≥80°，不在模糊区）且底色被判绿、底色色相在模糊区
      //      → 底色若为绿则与文字同色（不可能）→ 底色必为黄。
      //   2. 底色色相明确为绿（≥80°）且文字被判绿、文字色相在模糊区
      //      → 文字必为黄。
      if (textColor == PieceColor.green && bgColor == PieceColor.green) {
        double textHue = -1, bgHue = -1;
        if (textHSV.isNotEmpty) {
          double sh = 0;
          for (final hsv in textHSV) {
            sh += hsv.h;
          }
          textHue = sh / textHSV.length;
        }
        if (bgHSV.isNotEmpty) {
          double sh = 0;
          for (final hsv in bgHSV) {
            sh += hsv.h;
          }
          bgHue = sh / bgHSV.length;
        }
        if (textHue >= 80 && bgHue >= 15 && bgHue < 80) {
          bgColor = PieceColor.yellow;
          debugPrint('ColorDetector: conflict resolve text=green '
              '(bg hue ${bgHue.toStringAsFixed(0)}) -> bg=yellow');
        } else if (bgHue >= 80 && textHue >= 15 && textHue < 80) {
          textColor = PieceColor.yellow;
          debugPrint('ColorDetector: conflict resolve bg=green '
              '(text hue ${textHue.toStringAsFixed(0)}) -> text=yellow');
        }
      }

      // ========== 出画棋子鲁棒读取（Step3，diag-cutedge-full.md） ==========
      // 棋子探出画面边界时（角点被钳到图像边上），下游 quad-shrink/色相
      // 分离的"外框边界一圈 = 底色"前提被破坏（可见面被画面截断），
      // 换用"认准"法：底色 = 可见面内环带中位；文字 = 中心区去眩光后的
      // 色相异于底色 ∪ 近中性亮 ∪ 暗于底色 三路并集中位（宿主已验证 10/10）。
      // 仅当 cornerPoints 存在且接触画面边界时生效；画面内棋子完全不受影响。
      if (!directQuadRead && cornerPoints != null && cornerPoints.length >= 4) {
        var cutQuad = cornerPoints;
        var borderTouched = _quadTouchesImageBorder(cutQuad, width, height);
        // 定位框可能停在画面边界内侧（真实棋子却探出画面）：若**棋子面色**
        // 的饱和带紧贴画面边缘，把该侧角点外扩到边界，再走"认准"读取。
        var faceExtended = false;
        if (!borderTouched) {
          final extended =
              _extendQuadToFaceBorder(buffer, width, height, cutQuad);
          if (extended != null) {
            cutQuad = extended;
            borderTouched = true;
            faceExtended = true;
          }
        }
        final cutedge = borderTouched
            ? _cutedgeRead(buffer, width, height, cutQuad)
            : null;
        if (cutedge != null) {
          textColor = cutedge.textColor;
          bgColor = cutedge.bgColor;
          textHSV
            ..clear()
            ..addAll(cutedge.text);
          bgHSV
            ..clear()
            ..addAll(cutedge.bg);
          // [诊断专用] 出画"认准"路径的输入/输出。仅 debugSink != null 时触发，
          // 默认关闭，零行为影响。quad=喂入 _cutedgeRead 的四角；bgMed/textMed=
          // 内环带 / 中心区像素的逐通道中位 RGB；bandN/textN=参与中位的像素数。
          if (debugSink != null) {
            final bgm = _medianRgbOf(cutedge.bg);
            final txtm = _medianRgbOf(cutedge.text);
            _diag('cutedge|trigger=true|override=true|faceExtended=$faceExtended'
                '|bg=${cutedge.bgColor.name}|text=${cutedge.textColor.name}'
                '|bgMed=${bgm.$1},${bgm.$2},${bgm.$3}'
                '|textMed=${txtm.$1},${txtm.$2},${txtm.$3}'
                '|bandN=${cutedge.bg.length}|textN=${cutedge.text.length}'
                '|quad=${_fmtPoints(cutQuad)}');
          }
          debugPrint('ColorDetector: cutedge override text=${textColor.name} '
              'bg=${bgColor.name} (${cutedge.text.length}+${cutedge.bg.length} px)');
        } else if (borderTouched && debugSink != null) {
          _diag('cutedge|trigger=true|override=false|reason=null-or-samecolor'
              '|faceExtended=$faceExtended|quad=${_fmtPoints(cutQuad)}');
        }
      }

      final double glareRatio = textRegionPixelCount > 0
          ? glarePixelCount / textRegionPixelCount
          : 0.0;

      // ========== 白底兜底 ==========
      // 白底棋子在强光下绝大多数像素落入 v>0.85 且 s<0.15 的"反光"区间，
      // 在收集阶段（见上方 glarePixelCount）被整批丢弃，剩余彩色像素不足以
      // 定色，最终 text/bg 双双 unknown（实测：白底地雷 → "未知方"）。
      // 此时若反光像素占扫描像素的多数，说明整块就是近白面，按白色收口。
      // 仅在 text/bg 都判不出时生效，任何已成功识别（非 unknown）的样例不受影响。
      if (textColor == PieceColor.unknown &&
          bgColor == PieceColor.unknown &&
          glarePixelCount >= 20 &&
          glareRatio >= 0.5) {
        textColor = PieceColor.white;
        bgColor = PieceColor.white;
        debugPrint('ColorDetector: white fallback (glare '
            '${(glareRatio * 100).toStringAsFixed(0)}%) -> text=white bg=white');
      }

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

      // 计算HSV和RGB统计
      String textHsvInfo = '';
      String bgHsvInfo = '';
      if (textHSV.length > 0) {
        double sumH = 0, sumS = 0, sumV = 0;
        double sumR = 0, sumG = 0, sumB = 0;
        double minH = 360, maxH = 0;
        for (final hsv in textHSV) {
          sumH += hsv.h; sumS += hsv.s; sumV += hsv.v;
          sumR += hsv.r; sumG += hsv.g; sumB += hsv.b;
          if (hsv.h < minH) minH = hsv.h;
          if (hsv.h > maxH) maxH = hsv.h;
        }
        final n = textHSV.length;
        final avgR = sumR/n;
        final avgG = sumG/n;
        final avgB = sumB/n;
        textHsvInfo = ' textH=${(sumH/n).toStringAsFixed(0)}'
            ' S=${(sumS/n).toStringAsFixed(2)}'
            ' V=${(sumV/n).toStringAsFixed(2)}'
            ' RGB=${avgR.round()}/${avgG.round()}/${avgB.round()}'
            ' range=${minH.toStringAsFixed(0)}~${maxH.toStringAsFixed(0)}';
      }
      if (bgHSV.length > 0) {
        double sumH = 0, sumS = 0, sumV = 0;
        double sumR = 0, sumG = 0, sumB = 0;
        double minH = 360, maxH = 0;
        for (final hsv in bgHSV) {
          sumH += hsv.h; sumS += hsv.s; sumV += hsv.v;
          sumR += hsv.r; sumG += hsv.g; sumB += hsv.b;
          if (hsv.h < minH) minH = hsv.h;
          if (hsv.h > maxH) maxH = hsv.h;
        }
        final n = bgHSV.length;
        final avgR = sumR/n;
        final avgG = sumG/n;
        final avgB = sumB/n;
        final rOverG = avgG > 0 ? avgR / avgG : 0;
        final gOverB = avgB > 0 ? avgG / avgB : 0;
        bgHsvInfo = ' bgH=${(sumH/n).toStringAsFixed(0)}'
            ' S=${(sumS/n).toStringAsFixed(2)}'
            ' V=${(sumV/n).toStringAsFixed(2)}'
            ' RGB=${avgR.round()}/${avgG.round()}/${avgB.round()}'
            ' R/G=${rOverG.toStringAsFixed(2)}'
            ' G/B=${gOverB.toStringAsFixed(2)}'
            ' range=${minH.toStringAsFixed(0)}~${maxH.toStringAsFixed(0)}';
      }
      
      debugPrint('ColorDetector: result text=$textColor, bg=$bgColor '
          'glare=${(glareRatio * 100).toStringAsFixed(0)}% '
          'tightBox=$tightBox$textHsvInfo$bgHsvInfo');
      // 调试：写入文件日志（logcat 抓不到 print），记录区域大小、识别结果、反光比例、HSV统计
      //
      // 【2026-10-03 新增：把调用现场完整落盘】
      // 起因：发现 App 走的是 `cornerPoints != null` 的 **quad-shrink 路**，
      // 而主机台架（含 `color_region_accuracy_test.dart` 和新照片探针）
      // 全都只传框、走 **k-means 兜底路** —— 两者是不同的代码路径。
      // 于是台架可以 100% 通过而 App 明显出错（设备日志里 15 个 yellow/blue，
      // 而该配色根本不存在）。没有真实入参就无法在主机上复现 App 的行为。
      //
      // 所以这里把**全部入参 + 走的分支 + 中间区域**一起写到 `ARG|` 行，
      // 供 `tools/gen_color_regions_from_device.py` 生成忠实台架。
      try {
        final logDir = await getApplicationDocumentsDirectory();
        final logFile = File('${logDir.path}/color_log.txt');
        final argLine = StringBuffer()
          ..write('${DateTime.now().toIso8601String()} ')
          ..write('branch=${cornerPoints != null && cornerPoints.length >= 4 ? "quad" : "kmeans"} ')
          ..write('path=$imagePath ')
          ..write('textRegion=$textRegion ')
          ..write('effRegion=$effectiveRegion ')
          ..write('tightBox=$tightBox ')
          ..write('corner=${_fmtPoints(cornerPoints)} ')
          ..write('siblings=${_fmtRects(siblingTextRegions)} ')
          ..write('adjCtr=${_fmtPt(adjacentPieceCenter)} ')
          ..write('thisCtr=${_fmtPt(thisPieceCenter)} ')
          ..write('c1=${_fmtPt(charCenter1)} ')
          ..write('c2=${_fmtPt(charCenter2)} ')
          ..write('splitX=${splitX?.toStringAsFixed(1) ?? "-"} ')
          ..write('seam=${_fmtSeam(seamLine)} ')
          ..write('quad=${tightQuad == null ? "-" : _fmtPoints(tightQuad)} ');
        await logFile.writeAsString('$argLine\n', mode: FileMode.append);
        await logFile.writeAsString(
          'RES|${DateTime.now().toIso8601String()} regionW=${textRegion.width.round()} '
          'effW=${effectiveRegion.width.round()} text=$textColor bg=$bgColor '
          'glare=${(glareRatio * 100).toStringAsFixed(0)}%$textHsvInfo$bgHsvInfo\n',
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

    // 1. 基础扩展区域：文字框外扩 16%（面积扩大到1.74倍，避免溢出到棋子外部背景）
    final baseRegion = expandRect(textRegion, 0.16, imageSize: imageSize);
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
    // 反漂移只作用于"颜色命名"，不改动底/字分离（分离在 k-means，用原始像素）。
    final de = <HSVColor>[];
    for (final c in colors) {
      if (ColorDrift.isSaturatedOrClipped(c)) continue; // 带色相且夹断：不可靠反漂移，剔出投票
      if (ColorDrift.inDomain(c) && c.s > ColorDetectorConfig.kDeDriftMinSaturation) {
        de.add(ColorDrift.deDrift(c)); // 彩色像素：反漂移修色相
      } else {
        de.add(c); // 暗墨迹或近中性白/灰：保持原值（不外推、不反推出色相）
      }
    }
    final result = ColorClassifier.classify(de);
    _logColorVote(colors, result);
    return _ColorVoteResult(winner: result.winner, votes: result.votes);
  }

  /// 结构化调试日志：[ColorVote] 记录每个颜色的票数与整体 HSV 统计。
  void _logColorVote(List<HSVColor> colors, ColorVoteResult result) {
    var totalVotes = 0;
    for (final v in result.votes.values) {
      totalVotes += v;
    }
    if (totalVotes <= 0) return;
    var sumH = 0.0, sumS = 0.0, sumV = 0.0;
    var minH = 360.0, maxH = 0.0;
    for (final c in colors) {
      sumH += c.h;
      sumS += c.s;
      sumV += c.v;
      if (c.h < minH) minH = c.h;
      if (c.h > maxH) maxH = c.h;
    }
    final n = colors.length;
    final v = result.votes;
    debugPrint('[ColorVote] 样本=$n '
        '得票(红${v[PieceColor.red]} 蓝${v[PieceColor.blue]} '
        '绿${v[PieceColor.green]} 黄${v[PieceColor.yellow]} '
        '黑${v[PieceColor.black]} 白${v[PieceColor.white]}) '
        '胜出=${result.winner.label} '
        'avgH=${(sumH / n).toStringAsFixed(1)} '
        'avgS=${(sumS / n).toStringAsFixed(3)} '
        'avgV=${(sumV / n).toStringAsFixed(3)} '
        '色相范围=${minH.toStringAsFixed(1)}~${maxH.toStringAsFixed(1)}');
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

  /// 诊断日志格式化：把可空几何入参压成单行短文本。
  ///
  /// 配合 `analyzeColor` 末尾写入 `color_log.txt` 的 `ARG|` 行使用——那行记录
  /// 了**全部**几何入参（cornerPoints / seamLine / adjacentPieceCenter 等），
  /// 目的是让主机台架能复现 App 真实走的 quad-shrink 分支，而不是只测
  /// k-means 兜底分支。数值统一保留 1 位小数并去掉多余的 `.0`。
  static String _n(num v) {
    final s = v.toStringAsFixed(1);
    return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
  }

  static String _fmtPt(Offset? p) =>
      p == null ? '-' : '${_n(p.dx)},${_n(p.dy)}';

  static String _fmtPoints(List<Offset>? pts) {
    if (pts == null || pts.isEmpty) return '-';
    return pts.map((p) => '${_n(p.dx)},${_n(p.dy)}').join(';');
  }

  static String _fmtRects(List<Rect>? rs) {
    if (rs == null || rs.isEmpty) return '-';
    return rs
        .map((r) => '${_n(r.left)},${_n(r.top)},${_n(r.right)},${_n(r.bottom)}')
        .join(';');
  }

  static String _fmtSeam(SeamLine? s) {
    if (s == null) return '-';
    return '${_fmtPt(s.start)}>${_fmtPt(s.end)}'
        ' h=${s.isHorizontal ? 1 : 0} g=${_n(s.gradientStrength)}';
  }

  /// 区域边界一圈是否由"彩色度更高"的那一簇占据。
  ///
  /// 棋子是圆角方块、文字在中间，所以边界一圈必然是底色。
  /// - true：彩色簇在边界 → 彩色是底色、白色那团是粗字（**蓝底白字**）
  /// - false：白色那团在边界 → 白色是底色、彩色是字（**白底红字**）
  ///
  /// 两簇各占一半时视为无证据，返回 false（不干预）。
  static bool _coloredOwnsBorder(List<_CollectedPixel> pixels,
      _KMeansResult k, List<bool> ringMask) {
    var ringText = 0, ringBg = 0;
    double satText = 0, satBg = 0;
    for (var i = 0; i < pixels.length && i < ringMask.length; i++) {
      if (k.isText[i]) {
        satText += pixels[i].hsv.s;
        if (ringMask[i]) ringText++;
      } else {
        satBg += pixels[i].hsv.s;
        if (ringMask[i]) ringBg++;
      }
    }
    if (ringText == ringBg) return false;
    final nT = k.textCount == 0 ? 1 : k.textCount;
    final nB = k.bgCount == 0 ? 1 : k.bgCount;
    final textMoreChromatic = (satText / nT) > (satBg / nB);
    return textMoreChromatic ? (ringText > ringBg) : (ringBg > ringText);
  }

  /// 仅用于日志：统计边界一圈里文字簇 / 底色簇各占多少像素。
  static (int, int) _ringSplit(_KMeansResult k, List<bool> ringMask,
      List<_CollectedPixel> pixels) {
    var rt = 0, rb = 0;
    for (var i = 0; i < ringMask.length && i < pixels.length; i++) {
      if (!ringMask[i]) continue;
      if (k.isText[i]) {
        rt++;
      } else {
        rb++;
      }
    }
    return (rt, rb);
  }

  /// 2-means，按 **RGB**（而不是亮度）把棋子区域分成"字色簇"和"底色簇"。
  ///
  /// 【为什么不能用亮度】2026-10-03 实测：蓝底白字棋子的两簇亮度中心是
  /// c0≈190 / c1≈230，**都很亮**——白字和浅蓝底在亮度轴上本来就挨着。
  /// 于是 `_kMeansBrightness1D` 分不开，簇大小实测 ~45/55（p50=44.7%，
  /// 跨度 2.7%~49.9%），而"少数簇 = 文字"这条规则在两簇接近对半时就是
  /// 抛硬币。后果：同一枚蓝底白字棋子，16 个报 `blue/white`、
  /// 18 个报 `white/blue`，**53% 底色和字色互换**，应用自相矛盾。
  ///
  /// RGB 空间里这些组合都能干净分开：
  /// - 蓝底(S≈0.53) vs 白字(S≈0.08) → 饱和度差
  /// - 黄底 vs 绿字 / 绿底 vs 黄字 → 色相差
  /// - 白底 vs 红字 → 饱和度差
  /// - 黄底 vs 黑字 → 亮度差（RGB 同样能分开）
  ///
  /// 【哪个簇是底色】优先看**区域边界一圈**（[ringMask] 为 true 的像素）：
  /// 棋子是圆角方块、文字在中间，边界一圈必然是底色。这与像素计数无关。
  /// 只有边界一圈无法区分时（某一侧为 0），才退回"少数簇 = 文字"。
  ///
  /// 计数规则单独用会翻车：2026-10-03 实测白字又粗又占面积，字像素占 45~50%，
  /// **比底色还多**，于是"少数簇=字"把浅蓝底判成字、奶白字判成底（18/34 反了）。
  _KMeansResult _kMeansPixelRgb2(
      List<_CollectedPixel> pixels, {
      List<bool>? ringMask,
    }) {
    final n = pixels.length;
    if (n < 4) {
      return _KMeansResult(
        isText: List.filled(n, false),
        textCentroid: 0,
        bgCentroid: 0,
        textCount: 0,
        bgCount: n,
      );
    }

    // 初值沿用"最暗/最亮"两个像素的 RGB，保持结果确定性与旧实现一致。
    var iMin = 0, iMax = 0;
    for (int i = 1; i < n; i++) {
      if (pixels[i].brightness < pixels[iMin].brightness) iMin = i;
      if (pixels[i].brightness > pixels[iMax].brightness) iMax = i;
    }
    if (iMin == iMax) {
      return _KMeansResult(
        isText: List.filled(n, false),
        textCentroid: pixels[iMin].brightness,
        bgCentroid: pixels[iMin].brightness,
        textCount: 0,
        bgCount: n,
      );
    }
    double c0r = pixels[iMin].hsv.r.toDouble(),
        c0g = pixels[iMin].hsv.g.toDouble(),
        c0b = pixels[iMin].hsv.b.toDouble();
    double c1r = pixels[iMax].hsv.r.toDouble(),
        c1g = pixels[iMax].hsv.g.toDouble(),
        c1b = pixels[iMax].hsv.b.toDouble();

    final asgn = List<bool>.filled(n, true);
    for (int iter = 0; iter < 20; iter++) {
      var changed = false;
      for (int i = 0; i < n; i++) {
        final dr = pixels[i].hsv.r, dg = pixels[i].hsv.g, db = pixels[i].hsv.b;
        final d0 = (dr - c0r) * (dr - c0r) +
            (dg - c0g) * (dg - c0g) +
            (db - c0b) * (db - c0b);
        final d1 = (dr - c1r) * (dr - c1r) +
            (dg - c1g) * (dg - c1g) +
            (db - c1b) * (db - c1b);
        final a = d0 < d1;
        if (a != asgn[i]) {
          asgn[i] = a;
          changed = true;
        }
      }
      if (!changed) break;
      double s0r = 0, s0g = 0, s0b = 0, s1r = 0, s1g = 0, s1b = 0;
      int n0 = 0, n1 = 0;
      for (int i = 0; i < n; i++) {
        if (asgn[i]) {
          s0r += pixels[i].hsv.r; s0g += pixels[i].hsv.g; s0b += pixels[i].hsv.b; n0++;
        } else {
          s1r += pixels[i].hsv.r; s1g += pixels[i].hsv.g; s1b += pixels[i].hsv.b; n1++;
        }
      }
      if (n0 > 0 && n1 > 0) {
        c0r = s0r / n0; c0g = s0g / n0; c0b = s0b / n0;
        c1r = s1r / n1; c1g = s1g / n1; c1b = s1b / n1;
      } else {
        break;
      }
    }

    final n0 = asgn.where((a) => a).length, n1 = n - n0;
    // 标注：默认少数簇 = 文字。
    bool c0IsText;
    if (n0 < n1) {
      c0IsText = true;
    } else if (n1 < n0) {
      c0IsText = false;
    } else {
      var sum = 0.0;
      for (int i = 0; i < n; i++) {
        sum += pixels[i].brightness;
      }
      final mean = sum / n;
      double br0 = 0, br1 = 0;
      for (int i = 0; i < n; i++) {
        if (asgn[i]) {
          br0 += pixels[i].brightness;
        } else {
          br1 += pixels[i].brightness;
        }
      }
      br0 /= n0 == 0 ? 1 : n0;
      br1 /= n1 == 0 ? 1 : n1;
      c0IsText = (br0 - mean).abs() > (br1 - mean).abs();
    }

    // 边界一圈优先：占边界更多的那个簇是底色。
    if (ringMask != null && ringMask.length == n) {
      var ring0 = 0, ring1 = 0;
      for (int i = 0; i < n; i++) {
        if (!ringMask[i]) continue;
        if (asgn[i]) {
          ring0++;
        } else {
          ring1++;
        }
      }
      if (ring0 > 0 && ring1 > 0 && ring0 != ring1) {
        c0IsText = ring0 < ring1;
      }
    }

    // textCentroid/bgCentroid 仅用于日志，这里仍填亮度均值以保持日志可读。
    double br0 = 0, br1 = 0;
    for (int i = 0; i < n; i++) {
      if (asgn[i]) {
        br0 += pixels[i].brightness;
      } else {
        br1 += pixels[i].brightness;
      }
    }
    br0 /= n0 == 0 ? 1 : n0;
    br1 /= n1 == 0 ? 1 : n1;

    return _KMeansResult(
      isText: c0IsText ? asgn : asgn.map((a) => !a).toList(),
      textCentroid: c0IsText ? br0 : br1,
      bgCentroid: c0IsText ? br1 : br0,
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
      Uint8List buffer, int width, int height, Rect region,
      {bool whiteMassIsText = false,
      List<List<Offset>>? siblingQuads}) {
    final collected = _collectPixelsInRect(buffer, width, height, region, step: 1);
    // 轮廓互斥采样：剔除落在"另一颗已定位棋子轮廓"内的像素，
    // 短边相接时色相分离区域常混入相邻棋子底色，导致整段反转。
    final allPixels = (siblingQuads == null || siblingQuads.isEmpty)
        ? collected
        : collected
            .where((p) => !_inAnySiblingQuad(Offset(p.x.toDouble(), p.y.toDouble()), siblingQuads))
            .toList();
    if (allPixels.length < 20) return null;

    // 把像素分成两群：
    //   highlight  = 高亮低饱和（白底本体，或打在彩底上的闪光镜面高光）
    //   chromatic  = 正常过滤后保留下来的高饱和彩色像素（底色本体 / 文字）
    // 两群在单像素层面无法区分"白底"与"冲淡的彩底"，但群体结构可以，
    // 判据见 ColorClassifier.isHighlightFlashWash。
    final highlight = <HSVColor>[];
    final chromatic = <HSVColor>[];
    for (int i = 0; i < allPixels.length; i++) {
      final hsv = allPixels[i].hsv;
      // 白底（高亮低饱和）必须保留：白底红字棋子若排除白底只剩红字 → 误判。
      // 白底 v~0.85-0.92, s~0.15-0.25，会被 _isGlare/overExposed 误排除。
      if (hsv.v > 0.70 && hsv.s < 0.25) {
        highlight.add(hsv);
        continue;
      }
      if (_isGlare(hsv)) continue;
      if (hsv.v > ColorDetectorConfig.overExposedV) continue;
      // 保留高饱和彩色像素
      if (hsv.s < 0.50) continue;
      chromatic.add(hsv);
    }
    if (highlight.length + chromatic.length < 4) return null;

    final allSamples = <HSVColor>[...highlight, ...chromatic];
    // 低饱和群若是闪光打在彩底上（而不是白底本体），底色必须取本体色。
    final flashDiag = ColorClassifier.flashWashDiagnostics(
        chromatic: chromatic, highlight: highlight);
    final flashWashBody = flashDiag.bodyColor;
    final bgColor = flashWashBody ?? _classifyColors(allSamples).winner;
    if (bgColor == PieceColor.unknown) return null;

    // 【缺陷1 窄门禁】下面 `bgColor == white` 那条分支隐含一个假设：
    // "高亮低饱和的那团 = 白底本体，彩色 = 文字"。这在**白底红字**上成立，
    // 但在**蓝底白字**上正好反过来——那团白的是粗字，彩色簇才是底色，
    // 于是会把正确结果整体反转（2026-10-03 实测 53% 被判反）。
    //
    // 结构性证据可以区分二者：棋子是圆角方块、文字在中间，
    // **边界一圈必然是底色**。若边界一圈是彩色簇，则白色那团是字。
    // 只在"色相分离自己认定底色是白色"时才用这条证据，
    // 以免影响黄底绿字等 bgColor != white 的既有路径（台架 88%）。
    if (bgColor == PieceColor.white && whiteMassIsText) {
      debugPrint('ColorDetector: hue-recovery suppressed — '
          '边界一圈是彩色簇，说明白团是粗字、彩色才是底色');
      return null;
    }

    // 排除底色像素（色相近底色的），剩余像素分类得文字色
    final textSamples = <HSVColor>[];
    for (final hsv in allSamples) {
      final bool isHighlight = hsv.v > 0.70 && hsv.s < 0.25;
      if (flashWashBody != null) {
        // 闪光高光既不是底色本体也不是文字（文字是另一种颜料）→ 排除。
        if (isHighlight) continue;
        if (_isCloseToTextColor(hsv, bgColor)) continue;
      } else if (bgColor == PieceColor.white) {
        // 白底：排除高亮低饱和像素（白底），保留彩色（文字）
        if (isHighlight) continue;
      } else {
        if (_isCloseToTextColor(hsv, bgColor)) continue;
      }
      textSamples.add(hsv);
    }
    if (textSamples.length < 10) return null;
    final textColor = _classifyColors(textSamples).winner;
    if (textColor == PieceColor.unknown || textColor == bgColor) return null;

    debugPrint('ColorDetector: hue-separation recovered '
        'text=$textColor bg=$bgColor '
        '(all=${allSamples.length}px flashWashBody=$flashWashBody '
        'highlight=${highlight.length}px chromatic=${chromatic.length}px '
        'bg-excluded=${textSamples.length}px)');
    debugPrint('ColorDetector: [FlashWash] hlWarm=${flashDiag.hlWarm.toStringAsFixed(3)} '
        'chWarm=${flashDiag.chWarm.toStringAsFixed(3)} '
        'yellowEv=${flashDiag.yellowEv.toStringAsFixed(3)} '
        'greenEv=${flashDiag.greenEv.toStringAsFixed(3)} '
        'redEv=${flashDiag.redEv.toStringAsFixed(3)} '
        'blueEv=${flashDiag.blueEv.toStringAsFixed(3)} -> $flashWashBody');
    return (textColor: textColor, bgColor: bgColor);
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
    if (quad.length < 3) return false;
    var inside = false;
    for (var i = 0, j = quad.length - 1; i < quad.length; j = i++) {
      final a = quad[i], b = quad[j];
      if ((a.dy > p.dy) != (b.dy > p.dy)) {
        final x = (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx;
        if (p.dx < x) inside = !inside;
      }
    }
    return inside;
  }

  /// 四边形任一角点是否钳制到（≈接触）图像边界 —— 用于判定"出画棋子"。
  bool _quadTouchesImageBorder(List<Offset> quad, int width, int height) {
    for (final p in quad) {
      if (p.dx <= 1.0 ||
          p.dy <= 1.0 ||
          p.dx >= width - 1.0 ||
          p.dy >= height - 1.0) {
        return true;
      }
    }
    return false;
  }

  /// 点到四边形（按顺序连成的凸四边形）四条边的最短距离。
  double _distToQuad(Offset p, List<Offset> quad) {
    var best = double.infinity;
    for (var i = 0; i < quad.length; i++) {
      final a = quad[i];
      final b = quad[(i + 1) % quad.length];
      final dx = b.dx - a.dx;
      final dy = b.dy - a.dy;
      final l2 = dx * dx + dy * dy;
      double t;
      if (l2 < 1e-9) {
        t = 0;
      } else {
        t = ((p.dx - a.dx) * dx + (p.dy - a.dy) * dy) / l2;
        t = t.clamp(0.0, 1.0).toDouble();
      }
      final qx = a.dx + t * dx;
      final qy = a.dy + t * dy;
      final d = sqrt((p.dx - qx) * (p.dx - qx) + (p.dy - qy) * (p.dy - qy));
      if (d < best) best = d;
    }
    return best;
  }

  /// Background-colour class of a ring pixel. Text/glare/table return null,
  /// so the ring dominance test only counts painted piece face.
  PieceColor? _bandBgClass(HSVColor c) {
    // 白面在室内光下常偏灰（实测 v≈0.65–0.70、s≈0.02），旧阈值 v>0.70 把
    // 一半白面判成 null，使 white 占比不足 50% → 整枚判 unknown（白/红子）。
    // 白色本质是低饱和中性色，放宽 v 下限即可稳妥识别。
    if (c.s < 0.25 && c.v > 0.55) return PieceColor.white;
    if (c.h >= 190 && c.h < 270 && c.b > c.g * 1.1) return PieceColor.blue;
    if (c.h >= 80 && c.h < 190) return PieceColor.green;
    if (c.h < 80 && c.r > c.g * 1.02) return PieceColor.yellow;
    return null;
  }

  /// 出画棋子的"认准"读取（diag-cutedge-full.md 第 2–3 步，宿主已验证 10/10）：
  /// - 底色：可见面内 4–14px 环带（距四边形边界的垂直距离）的中位，并剔除被
  ///   画面截断那一侧 16px（该处不是棋子轮廓而是画面边 / 背景桌面）；
  /// - 文字：中心 60% 区域的像素（含字迹，不用去字后的面掩码），去镜面眩光
  ///   （v 高且 s 低）后，满足 色相异于底色 >40° ∪ 近中性亮 ∪ 暗于底色的并集；
  /// - 中位送既有分类器。像素不足或分类不可信时返回 null（沿用原路径）。
  ({List<HSVColor> text, List<HSVColor> bg, PieceColor textColor, PieceColor bgColor})?
      _polygonRead(
    Uint8List buffer,
    int width,
    int height,
    List<Offset> poly,
  ) {
    var x0 = poly.first.dx, x1 = poly.first.dx;
    var y0 = poly.first.dy, y1 = poly.first.dy;
    for (final p in poly) {
      if (p.dx < x0) x0 = p.dx;
      if (p.dx > x1) x1 = p.dx;
      if (p.dy < y0) y0 = p.dy;
      if (p.dy > y1) y1 = p.dy;
    }
    final ix0 = x0.round().clamp(0, width - 1);
    final iy0 = y0.round().clamp(0, height - 1);
    final ix1 = x1.round().clamp(0, width - 1);
    final iy1 = y1.round().clamp(0, height - 1);

    final face = <HSVColor>[];
    final band = <HSVColor>[];
    final counts = <PieceColor, int>{};
    for (var py = iy0; py <= iy1; py += 2) {
      for (var px = ix0; px <= ix1; px += 2) {
        final p = Offset(px.toDouble(), py.toDouble());
        if (!_pointInQuad(p, poly)) continue;
        final idx = (py * width + px) * 4;
        if (idx + 2 >= buffer.length) continue;
        final c = HSVColor.fromRgb(
            buffer[idx], buffer[idx + 1], buffer[idx + 2]);
        face.add(c);
        final d = _distToQuad(p, poly);
        if (d >= 4.0 && d <= 14.0) {
          band.add(c);
          final k = _bandBgClass(c);
          if (k != null) counts[k] = (counts[k] ?? 0) + 1;
        }
      }
    }
    if (face.length < 20) return null;
    var bgColor = PieceColor.unknown;
    var bestN = 0;
    for (final e in counts.entries) {
      if (e.value > bestN) {
        bgColor = e.key;
        bestN = e.value;
      }
    }
    late final HSVColor bgHsv;
    if (band.isEmpty || bestN / band.length < 0.35) {
      final bm = _medianRgbOf(face);
      bgHsv = HSVColor.fromRgb(bm.$1, bm.$2, bm.$3);
      bgColor = _classifyColors([bgHsv]).winner;
      if (bgColor == PieceColor.unknown) return null;
    } else {
      final bgPixels =
          band.where((c) => _bandBgClass(c) == bgColor).toList();
      final bm = _medianRgbOf(bgPixels);
      bgHsv = HSVColor.fromRgb(bm.$1, bm.$2, bm.$3);
    }

    final uDir = _quadDirection(poly);
    final vDir = Offset(-uDir.dy, uDir.dx);
    var cx = 0.0, cy = 0.0;
    for (final p in poly) {
      cx += p.dx;
      cy += p.dy;
    }
    cx /= poly.length;
    cy /= poly.length;
    var uMin = double.infinity, uMax = double.negativeInfinity;
    var vMin = double.infinity, vMax = double.negativeInfinity;
    for (final p in poly) {
      final du = (p.dx - cx) * uDir.dx + (p.dy - cy) * uDir.dy;
      final dv = (p.dx - cx) * vDir.dx + (p.dy - cy) * vDir.dy;
      if (du < uMin) uMin = du;
      if (du > uMax) uMax = du;
      if (dv < vMin) vMin = dv;
      if (dv > vMax) vMax = dv;
    }
    final uMid = (uMin + uMax) / 2, vMid = (vMin + vMax) / 2;
    final uHalf = (uMax - uMin) * 0.3, vHalf = (vMax - vMin) * 0.3;
    final center = <HSVColor>[];
    for (var py = iy0; py <= iy1; py += 2) {
      for (var px = ix0; px <= ix1; px += 2) {
        final p = Offset(px.toDouble(), py.toDouble());
        if (!_pointInQuad(p, poly)) continue;
        final du = (p.dx - cx) * uDir.dx + (p.dy - cy) * uDir.dy;
        final dv = (p.dx - cx) * vDir.dx + (p.dy - cy) * vDir.dy;
        if ((du - uMid).abs() > uHalf || (dv - vMid).abs() > vHalf) continue;
        final idx = (py * width + px) * 4;
        if (idx + 2 >= buffer.length) continue;
        center.add(HSVColor.fromRgb(
            buffer[idx], buffer[idx + 1], buffer[idx + 2]));
      }
    }
    if (center.length < 12) return null;
    final chromatic = <HSVColor>[];
    final brightNeutral = <HSVColor>[];
    final darkNeutral = <HSVColor>[];
    for (final c in center) {
      final hd = ColorClassifier.hueDistance(c.h, bgHsv.h);
      final faceIsNeutral = bgHsv.s < 0.25;
      final isChromaticInk =
          c.s > 0.30 && (faceIsNeutral ? c.s > 0.35 : hd > 30.0);
      final isBrightInk =
          c.s < 0.30 && c.v > 0.55 && c.v > bgHsv.v + 0.08;
      final isDarkInk = c.v < bgHsv.v - 0.20;
      if (isChromaticInk) {
        chromatic.add(c);
      } else if (isBrightInk) {
        brightNeutral.add(c);
      } else if (isDarkInk) {
        darkNeutral.add(c);
      }
    }
    final ink = chromatic.length >= 10
        ? chromatic
        : brightNeutral.length >= 8
            ? brightNeutral
            : darkNeutral.length >= 8
                ? darkNeutral
                : center;
    if (ink.length < 8) return null;
    var textColor = _classifyColors(ink).winner;
    final tm = _medianRgbOf(ink);
    final txHsv = HSVColor.fromRgb(tm.$1, tm.$2, tm.$3);
    if (textColor == PieceColor.unknown || textColor == bgColor) {
      final whiteN =
          center.where((c) => c.s < 0.25 && c.v > 0.55).length;
      final strongN = center
          .where((c) =>
              c.s > 0.45 && ColorClassifier.hueDistance(c.h, bgHsv.h) > 40.0)
          .length;
      if (bgColor != PieceColor.white &&
          whiteN * 2 >= center.length &&
          strongN * 20 < center.length) {
        textColor = PieceColor.white;
      }
    }
    if ((textColor == PieceColor.unknown || textColor == PieceColor.red) &&
        txHsv.s < 0.25 &&
        txHsv.v >= 0.55) {
      textColor = PieceColor.white;
    }
    if (bgColor == PieceColor.blue &&
        (textColor == PieceColor.red || textColor == PieceColor.yellow)) {
      textColor = PieceColor.white;
    }
    if (textColor == PieceColor.unknown) return null;
    if (textColor == bgColor && bgColor != PieceColor.white) return null;
    return (text: ink, bg: face, textColor: textColor, bgColor: bgColor);
  }

  ({List<HSVColor> text, List<HSVColor> bg, PieceColor textColor, PieceColor bgColor})?
      _cutedgeRead(
    Uint8List buffer,
    int width,
    int height,
    List<Offset> quad, {
    bool requireUniformBand = false,
  }) {
    if (quad.length > 4) {
      return _polygonRead(buffer, width, height, quad);
    }
    double qx0 = quad[0].dx, qx1 = quad[0].dx;
    double qy0 = quad[0].dy, qy1 = quad[0].dy;
    for (final p in quad) {
      qx0 = min(qx0, p.dx); qx1 = max(qx1, p.dx);
      qy0 = min(qy0, p.dy); qy1 = max(qy1, p.dy);
    }
    final x0 = qx0.round().clamp(0, width - 1);
    final y0 = qy0.round().clamp(0, height - 1);
    final x1 = qx1.round().clamp(0, width - 1);
    final y1 = qy1.round().clamp(0, height - 1);

    bool sideTouched(double v, double limit) => v <= 1.0 || v >= limit - 1.0;
    final leftTouch = sideTouched(qx0, width.toDouble());
    final rightTouch = sideTouched(qx1, width.toDouble());
    final topTouch = sideTouched(qy0, height.toDouble());
    final bottomTouch = sideTouched(qy1, height.toDouble());

    final band = <HSVColor>[];
    for (int py = y0; py <= y1; py += 2) {
      for (int px = x0; px <= x1; px += 2) {
        final p = Offset(px.toDouble(), py.toDouble());
        if (!_pointInQuad(p, quad)) continue;
        final d = _distToQuad(p, quad);
        if (d < 4.0 || d > 14.0) continue;
        if (leftTouch && px - x0 < 16) continue;
        if (rightTouch && x1 - px < 16) continue;
        if (topTouch && py - y0 < 16) continue;
        if (bottomTouch && y1 - py < 16) continue;
        final idx = (py * width + px) * 4;
        if (idx + 2 >= buffer.length) continue;
        band.add(HSVColor.fromRgb(buffer[idx], buffer[idx + 1], buffer[idx + 2]));
      }
    }
    if (band.length < 12) return null;

    // The 4–14px inner ring of a *tight* quad is pure piece face. If it is
    // mixed (the quad reaches into the neighbour, or glare/text dominates),
    // its median is not the background colour and a direct read would be
    // wrong. This gate applies only to locator-trusted tight quads; the
    // border-touched "cutedge" path has its own verified sampling.
    var dominant = PieceColor.unknown;
    if (requireUniformBand) {
      final counts = <PieceColor, int>{};
      for (final c in band) {
        final k = _bandBgClass(c);
        if (k != null) counts[k] = (counts[k] ?? 0) + 1;
      }
      var dominantN = 0;
      for (final e in counts.entries) {
        if (e.value > dominantN) {
          dominant = e.key;
          dominantN = e.value;
        }
      }
      if (dominant == PieceColor.unknown ||
          dominantN / band.length < 0.50) {
        return null;
      }
    }

    final bgMed = _medianRgbOf(band);
    final bgHsv = HSVColor.fromRgb(bgMed.$1, bgMed.$2, bgMed.$3);
    final bgColor = _classifyColors([bgHsv]).winner;
    if (bgColor == PieceColor.unknown) return null;
    if (requireUniformBand && bgColor != dominant) return null;

    // Text: oriented central 60% of the quad (glyph pixels included).
    final uDir = _quadDirection(quad);
    final vDir = Offset(-uDir.dy, uDir.dx);
    var cx = 0.0, cy = 0.0;
    for (final p in quad) { cx += p.dx; cy += p.dy; }
    cx /= quad.length; cy /= quad.length;
    var uMin = double.infinity, uMax = double.negativeInfinity;
    var vMin = double.infinity, vMax = double.negativeInfinity;
    for (final p in quad) {
      final du = (p.dx - cx) * uDir.dx + (p.dy - cy) * uDir.dy;
      final dv = (p.dx - cx) * vDir.dx + (p.dy - cy) * vDir.dy;
      if (du < uMin) uMin = du; if (du > uMax) uMax = du;
      if (dv < vMin) vMin = dv; if (dv > vMax) vMax = dv;
    }
    final uMid = (uMin + uMax) / 2, vMid = (vMin + vMax) / 2;
    final uHalf = (uMax - uMin) * 0.3, vHalf = (vMax - vMin) * 0.3;

    final text = <HSVColor>[];
    for (int py = y0; py <= y1; py += 2) {
      for (int px = x0; px <= x1; px += 2) {
        final p = Offset(px.toDouble(), py.toDouble());
        if (!_pointInQuad(p, quad)) continue;
        final du = (p.dx - cx) * uDir.dx + (p.dy - cy) * uDir.dy;
        final dv = (p.dx - cx) * vDir.dx + (p.dy - cy) * vDir.dy;
        if ((du - uMid).abs() > uHalf || (dv - vMid).abs() > vHalf) continue;
        final idx = (py * width + px) * 4;
        if (idx + 2 >= buffer.length) continue;
        final hsv = HSVColor.fromRgb(buffer[idx], buffer[idx + 1], buffer[idx + 2]);
        final glare = hsv.v > 0.85 && hsv.s < 0.30;
        final hueHit = !glare &&
            hsv.s > 0.25 &&
            ColorClassifier.hueDistance(hsv.h, bgHsv.h) > 40.0;
        final brightNeutral = hsv.s < 0.18 && hsv.v > 0.6;
        final darker = hsv.v < bgHsv.v - 0.15 && hsv.s > 0.2;
        // 近中性暗色（黑字）。black ink 的 s≈0，既不够 hueHit（s>0.25），
        // 也不够 darker（s>0.2），旧逻辑会把它整体丢掉，导致 textN=0 →
        // 直读失败 → 整颗棋子 unknown（黄底黑字工兵/地雷）。
        final darkNeutral = hsv.v < bgHsv.v - 0.15 && hsv.s <= 0.20;
        if (hueHit || brightNeutral || darker || darkNeutral) text.add(hsv);
      }
    }
    // Glare/text separation: if the glyph is chromatic (e.g. green on yellow),
    // near-neutral bright pixels are specular glare, not ink. Keep them only
    // when white is the actual ink (white-on-blue has no chromatic glyph set).
    //
    // This removal is kept exactly as verified (51/51). White ink on a glossy
    // coloured face is handled afterwards, only when this pass fails.
    final textAll = List<HSVColor>.of(text);
    final chromaticGlyph = text.where((c) =>
        c.s > 0.25 &&
        ColorClassifier.hueDistance(c.h, bgHsv.h) > 40.0).toList();
    if (chromaticGlyph.length >= 8) {
      text.removeWhere((c) => c.s < 0.18 && c.v > 0.6);
    }
    if (text.length < 8) return null;
    final txMed = _medianRgbOf(text);
    final txHsv = HSVColor.fromRgb(txMed.$1, txMed.$2, txMed.$3);
    var textColor = _classifyColors([txHsv]).winner;
    // White glyphs on glossy coloured faces: the warm off-white ink pixels are
    // partly removed with the glare, so the post-removal median drifts towards
    // the face colour → text==bg / unknown (device: blue 地雷/旅长 reported as
    // 未知方). Only in that failure case, re-read from the pre-removal centre:
    // majority near-neutral bright AND no strongly-chromatic glyph set AND a
    // non-white face ⇒ the ink is white. Chromatic glyphs (green on yellow,
    // red on white) keep their normal result, so verified cases are untouched.
    if (textColor == PieceColor.unknown || textColor == bgColor) {
      final preWhiteN =
          textAll.where((c) => c.s < 0.25 && c.v > 0.55).length;
      final preStrongN = textAll
          .where((c) =>
              c.s > 0.45 &&
              ColorClassifier.hueDistance(c.h, bgHsv.h) > 40.0)
          .length;
      if (bgColor != PieceColor.white &&
          preWhiteN * 2 >= textAll.length &&
          preStrongN * 20 < textAll.length) {
        textColor = PieceColor.white;
      }
    }
    // White glyphs on glossy faces also land just below the global white
    // threshold after glare is removed; the low-saturation median is white.
    if ((textColor == PieceColor.unknown || textColor == PieceColor.red) &&
        txHsv.s < 0.25 &&
        txHsv.v >= 0.55) {
      textColor = PieceColor.white;
    }
    if (textColor == PieceColor.unknown) return null;
    // 白底白字（白色棋子的字与底都接近中性白，颜色分不开）不是"无法判定"，
    // 它就是白色方；返回 white/white。否则会落到 unknown → "未知方胜"。
    // 其它"文字==底色"仍视为不可信。
    if (textColor == bgColor && bgColor != PieceColor.white) return null;
    return (text: text, bg: band, textColor: textColor, bgColor: bgColor);
  }

  /// 出画触发（面到边界）：定位框停在画面内侧时，若**棋子面色**的饱和带
  /// 紧贴画面边缘（在定位框的垂直/水平跨度内），说明该面本身越出画面——
  /// 把该侧两个角点外扩到画面边界，交给 [_cutedgeRead] 的"认准"读取。
  ///
  /// 仅在边缘带是"饱和 + 与框内面色代理同色相"时触发；居中棋子的边缘是
  /// 桌面/背景（低饱和或异色），不触发，故画面内棋子行为不变。
  List<Offset>? _extendQuadToFaceBorder(
      Uint8List buffer, int width, int height, List<Offset> quad) {
    double qx0 = double.infinity, qy0 = double.infinity;
    double qx1 = double.negativeInfinity, qy1 = double.negativeInfinity;
    for (final p in quad) {
      qx0 = min(qx0, p.dx); qx1 = max(qx1, p.dx);
      qy0 = min(qy0, p.dy); qy1 = max(qy1, p.dy);
    }
    // 面色代理优先用"内环带"（更接近纯棋面，中心含字迹/反光会拉低饱和），
    // 环带不可用时退回中心已区域中位。
    final face = _ringFaceHsv(buffer, width, height, quad) ??
        _medianFaceHsv(buffer, width, height, qx0, qy0, qx1, qy1);
    if (face == null || face.s < ColorDetectorConfig.kFaceBorderMinFaceSat) {
      return null;
    }
    var out = quad;
    var changed = false;
    if (qx0 > 1.0 &&
        _faceBandMatches(buffer, width, height, face,
            near: true, span0: qy0, span1: qy1)) {
      out = _setQuadBorderSide(out, axis: 0, atMin: true, value: 0.0);
      changed = true;
    }
    if (qx1 < width - 1.0 &&
        _faceBandMatches(buffer, width, height, face,
            near: false, span0: qy0, span1: qy1)) {
      out = _setQuadBorderSide(out, axis: 0, atMin: false, value: width.toDouble());
      changed = true;
    }
    if (qy0 > 1.0 &&
        _faceBandMatches(buffer, width, height, face,
            near: true, span0: qx0, span1: qx1, horizontal: true)) {
      out = _setQuadBorderSide(out, axis: 1, atMin: true, value: 0.0);
      changed = true;
    }
    if (qy1 < height - 1.0 &&
        _faceBandMatches(buffer, width, height, face,
            near: false, span0: qx0, span1: qx1, horizontal: true)) {
      out = _setQuadBorderSide(out, axis: 1, atMin: false, value: height.toDouble());
      changed = true;
    }
    return changed ? out : null;
  }

  /// 框内中心 60% 区域的逐通道中位 RGB，作为"面色代理"。
  HSVColor? _medianFaceHsv(Uint8List buffer, int width, int height,
      double qx0, double qy0, double qx1, double qy1) {
    final cx = (qx0 + qx1) / 2, cy = (qy0 + qy1) / 2;
    final hw = (qx1 - qx0) * 0.3, hh = (qy1 - qy0) * 0.3;
    final tx0 = (cx - hw).round().clamp(0, width - 1);
    final ty0 = (cy - hh).round().clamp(0, height - 1);
    final tx1 = (cx + hw).round().clamp(0, width - 1);
    final ty1 = (cy + hh).round().clamp(0, height - 1);
    final xs = <HSVColor>[];
    for (int py = ty0; py <= ty1; py += 2) {
      for (int px = tx0; px <= tx1; px += 2) {
        final idx = (py * width + px) * 4;
        if (idx + 2 >= buffer.length) continue;
        xs.add(HSVColor.fromRgb(buffer[idx], buffer[idx + 1], buffer[idx + 2]));
      }
    }
    if (xs.length < 8) return null;
    final m = _medianRgbOf(xs);
    return HSVColor.fromRgb(m.$1, m.$2, m.$3);
  }

  /// 四边形内 4–14px 环带（距边界垂距）的逐通道中位色——比中心 60% 更接近
  /// "纯棋面"（中心含字迹/反光会拉低饱和）。
  HSVColor? _ringFaceHsv(
      Uint8List buffer, int width, int height, List<Offset> quad) {
    double qx0 = double.infinity, qy0 = double.infinity;
    double qx1 = double.negativeInfinity, qy1 = double.negativeInfinity;
    for (final p in quad) {
      qx0 = min(qx0, p.dx); qx1 = max(qx1, p.dx);
      qy0 = min(qy0, p.dy); qy1 = max(qy1, p.dy);
    }
    final x0 = qx0.round().clamp(0, width - 1);
    final y0 = qy0.round().clamp(0, height - 1);
    final x1 = qx1.round().clamp(0, width - 1);
    final y1 = qy1.round().clamp(0, height - 1);
    final xs = <HSVColor>[];
    for (int py = y0; py <= y1; py += 2) {
      for (int px = x0; px <= x1; px += 2) {
        final p = Offset(px.toDouble(), py.toDouble());
        if (!_pointInQuad(p, quad)) continue;
        final d = _distToQuad(p, quad);
        if (d < 4.0 || d > 14.0) continue;
        final idx = (py * width + px) * 4;
        if (idx + 2 >= buffer.length) continue;
        xs.add(HSVColor.fromRgb(buffer[idx], buffer[idx + 1], buffer[idx + 2]));
      }
    }
    if (xs.length < 12) return null;
    final m = _medianRgbOf(xs);
    return HSVColor.fromRgb(m.$1, m.$2, m.$3);
  }

  /// 画面边缘 3px 薄带（垂直于 [span0]~[span1] 方向）的中位色是否"饱和且
  /// 与 [face] 同色相"。near=true 取 min 侧边界，否则取 max 侧边界。
  bool _faceBandMatches(Uint8List buffer, int width, int height, HSVColor face,
      {required bool near, required double span0, required double span1,
      bool horizontal = false}) {
    final xs = <HSVColor>[];
    void add(int x, int y) {
      final idx = (y * width + x) * 4;
      if (idx + 2 >= buffer.length) return;
      xs.add(HSVColor.fromRgb(buffer[idx], buffer[idx + 1], buffer[idx + 2]));
    }

    if (horizontal) {
      final y0 = near ? 0 : height - 3;
      final y1 = near ? 2 : height - 1;
      final p0 = span0.round().clamp(0, width - 1);
      final p1 = span1.round().clamp(0, width - 1);
      for (int y = y0; y <= y1; y++) {
        for (int x = p0; x <= p1; x += 2) {
          add(x, y);
        }
      }
    } else {
      final x0 = near ? 0 : width - 3;
      final x1 = near ? 2 : width - 1;
      final p0 = span0.round().clamp(0, height - 1);
      final p1 = span1.round().clamp(0, height - 1);
      for (int y = p0; y <= p1; y += 2) {
        for (int x = x0; x <= x1; x++) {
          add(x, y);
        }
      }
    }
    if (xs.length < 8) return false;
    final m = _medianRgbOf(xs);
    final band = HSVColor.fromRgb(m.$1, m.$2, m.$3);
    // 真出画子可见面：明亮（V 高）+ 高饱和 + 同色相。黑边/暗背景虽在 HSV
    // 里"高饱和"（暗像素 delta/max 大），但亮度极低，被 V 门下界挡掉。
    return band.v >= ColorDetectorConfig.kFaceBorderMinValue &&
        band.s >= ColorDetectorConfig.kFaceBorderMinSat &&
        ColorClassifier.hueDistance(band.h, face.h) <=
            ColorDetectorConfig.kFaceBorderHueTol;
  }

  /// 把四边形某条边上（坐标取值 = min/max 极值的两个角点）的坐标改到 [value]。
  List<Offset> _setQuadBorderSide(
      List<Offset> quad, {required int axis, required bool atMin,
      required double value}) {
    final coords = quad.map((p) => axis == 0 ? p.dx : p.dy).toList();
    final extreme = atMin ? coords.reduce(min) : coords.reduce(max);
    return quad.map((p) {
      final c = axis == 0 ? p.dx : p.dy;
      if ((c - extreme).abs() < 1.0) {
        return axis == 0 ? Offset(value, p.dy) : Offset(p.dx, value);
      }
      return p;
    }).toList();
  }

  /// 判断点是否落在任一兄弟棋子轮廓内（轮廓互斥采样用）。
  /// [quads] 为各兄弟棋子的 4 个定向角点；null/空/角点不足时返回 false。
  bool _inAnySiblingQuad(Offset p, List<List<Offset>>? quads) {
    if (quads == null) return false;
    for (final quad in quads) {
      if (quad.length < 4) continue;
      if (_pointInQuad(p, quad)) return true;
    }
    return false;
  }

  /// 取四边形上边（TL→TR）方向作为 X 轴单位向量。
  Offset _quadDirection(List<Offset> quad) {
    if (quad.length < 2) return const Offset(1, 0);
    var best = -1.0;
    var dx = 1.0, dy = 0.0;
    for (var i = 0; i < quad.length; i++) {
      final a = quad[i], b = quad[(i + 1) % quad.length];
      final ex = b.dx - a.dx, ey = b.dy - a.dy;
      final l = ex * ex + ey * ey;
      if (l > best) {
        best = l;
        dx = ex;
        dy = ey;
      }
    }
    final len = sqrt(dx * dx + dy * dy);
    if (len < 1) return const Offset(1, 0);
    return Offset(dx / len, dy / len);
  }

  /// 沿 uDir（文字高度方向）将四边形对称外扩 [ratio] 比例。
  /// 用于收缩前给橙色框补边距，避免 ML Kit 的 cornerPoints 在高度方向截断文字。
  /// quad 顺序 [TL, TR, BR, BL]，TL/BL 在 U 一侧，TR/BR 在另一侧。
  List<Offset> _expandQuadAlongU(
      List<Offset> quad, Offset uDir, double ratio) {
    if (quad.length != 4) return quad;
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

  /// 将矩形裁剪到接缝线的己侧（支持任意角度缝线）。
  /// 斜向缝线时，取缝线在矩形中心主轴坐标处的截距作为切割位置——
  /// 切割线跟随缝线坡度，优于水平/垂直近似。
  /// 返回裁剪后的矩形，如果矩形被完全裁掉则返回 null。
  Rect? _clipRectToSeamOwnSide(Rect rect, SeamLine? seamLine) {
    if (seamLine == null) return rect;
    final dir = seamLine.direction;

    if (seamLine.isHorizontal) {
      // 缝线大致水平：取缝线在矩形中心 x 处的 y 作为切割线
      double splitY;
      if (dir.dx.abs() < 0.2) {
        splitY = seamLine.start.dy; // 近垂直退化，防除零
      } else {
        final t = (rect.center.dx - seamLine.start.dx) / dir.dx;
        splitY = seamLine.start.dy + t * dir.dy;
      }
      splitY = splitY.clamp(rect.top, rect.bottom);
      final centerY = rect.center.dy;
      if (centerY < splitY) {
        return Rect.fromLTRB(rect.left, rect.top, rect.right, splitY);
      } else {
        return Rect.fromLTRB(rect.left, splitY, rect.right, rect.bottom);
      }
    } else {
      // 缝线垂直/斜向（纵向占优）：取缝线在矩形中心 y 处的 x 作为切割线
      double splitX;
      if (dir.dy.abs() < 0.2) {
        splitX = seamLine.start.dx; // 近水平退化，防除零
      } else {
        final t = (rect.center.dy - seamLine.start.dy) / dir.dy;
        splitX = seamLine.start.dx + t * dir.dx;
      }
      splitX = splitX.clamp(rect.left, rect.right);
      final centerX = rect.center.dx;
      if (centerX < splitX) {
        return Rect.fromLTRB(rect.left, rect.top, splitX, rect.bottom);
      } else {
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
      scanQuad = cornerPoints;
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

    // 1.7 接缝线：物理检测到的两颗棋子之间的真实边界（白色粗线，任意角度）。
    // 比 splitX 更可靠，因为它基于像素梯度突变而非 OCR 几何估算。
    if (seamLine != null) {
      final dir = seamLine.direction;
      final segLen = (seamLine.end - seamLine.start).distance;
      final steps = (segLen / 2).ceil().clamp(1, 4000);
      // 沿缝线线段逐点绘制，法向 ±2px 加粗（5px 宽）
      for (int i = 0; i <= steps; i++) {
        final t = i / steps;
        final px = seamLine.start.dx + (seamLine.end.dx - seamLine.start.dx) * t;
        final py = seamLine.start.dy + (seamLine.end.dy - seamLine.start.dy) * t;
        for (int d = -2; d <= 2; d++) {
          final nx = (px + dir.dy * d).round().clamp(0, width - 1);
          final ny = (py - dir.dx * d).round().clamp(0, height - 1);
          _setPixel(buf, width, height, nx, ny, 255, 255, 255);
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


