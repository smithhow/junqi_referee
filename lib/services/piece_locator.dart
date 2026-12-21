import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../models/piece_color.dart';
import '../models/rank.dart';
import '../utils/char_knowledge.dart';
import '../utils/rank_mapping.dart';
import '../utils/rank_voting.dart';
import 'color_blob_region.dart';
import 'color_classifier.dart';
import 'edge_grid_fit.dart';
import 'edge_hough_fit.dart';
import 'line_detector.dart';
import 'ocr_service.dart';
import 'pair_regions.dart';
import 'region_quad.dart';
import 'wall_piece_locator.dart';

/// 涓€涓煩褰㈠€欓€夈€?
///
/// 琛ㄧず鎴?涓績 + 涓ゆ潯杈归暱 + 鏈濆悜"锛岃€屼笉鏄洓涓鐐光€斺€斿洜涓烘瀯閫犲畠鐨勪袱鏉?
/// 骞宠绾挎湰韬氨鏄酱锛岃竟闀?鏈濆悜鏇磋创杩戞潵婧愶紝鎵撳垎鏃朵篃鏇村ソ绠椼€?
///
/// **鏈濆悜涓庤竟闀跨殑鍏崇郴锛堟槗閿欑偣锛?*锛?
/// 璁?a 缁勬槸涓ゆ潯骞宠绾匡紙娉曠嚎瑙?`n`锛宺ho 鍒嗗埆涓?蟻鈧併€佅佲倐锛夛紝b 缁勪笌鍏跺瀭鐩淬€?
/// 鍒?`sideA = |蟻鈧?- 蟻鈧倈` 鈥斺€?杩欐槸**娌挎硶绾挎柟鍚?*閲忓嚭鏉ョ殑璺濈锛?
/// 鎵€浠?`sideA` 鐨勫欢灞曟柟鍚?= 娉曠嚎鏂瑰悜 `n`銆?
/// 鏈被鐨?`angleDeg` 鍥犳**绛変簬 a 缁勭殑娉曠嚎瑙?*锛? `LineSegment.normalDeg`锛夛紝
/// 琛ㄧず `sideA` 娌垮摢涓柟鍚戝欢灞曪紱`sideB` 娌垮叾娉曞悜锛堝嵆 a 缁勭嚎娈佃嚜韬殑鏂瑰悜锛夈€?
class RectCandidate {
  final double cx, cy;
  final double sideA, sideB; // sideA 娌?angleDeg锛泂ideB 娌?angleDeg 鐨勬硶鍚?
  final double angleDeg;
  final double score;
  final double edgeSupport;

  /// 鑼冨洿閽冲埗锛氶潪榛樿鏃讹紝[corners()] 浼氭妸姣忎釜瑙掔偣閽冲埌
  /// `[minX, maxX]脳[minY, maxY]` 鍐咃紙瑙?[clampedTo]锛夈€?
  ///
  /// **涓轰粈涔堥渶瑕侀挸鍒?*锛氭瀛愭帰鍑虹敾闈㈣竟鐣屾椂锛堚€滃嚭鐢烩€濇瀛愶級锛屾湭閽冲埗鐨勫洓杈瑰舰
  /// 瑙掔偣浼氬緱鍒拌礋鍧愭爣/瓒婄晫鍧愭爣銆備笅娓?`analyzeColor` 鐨?periphery 鐜甫銆?
  /// `_recoverByHue` 閲囨牱鍖洪兘鎸夆€滃鎺ユ杈圭晫涓€鍦堚€濆彇搴曡壊锛堟涓€鏃︽帰鍑虹敾闈紝
  /// 鐢婚潰鍐呭儚绱犵浉瀵规杈圭晫灏变笉鍐嶆槸鈥滆竟鐣屼竴鍦堚€濓紝搴曡壊閲囨牱澶辨晥锛夛紝OCR 鎵弿鍖?
  /// 涔熶細璺ㄥ嚭鐢婚潰銆傞挸鍒扮敾闈㈣竟鐣屽悗锛屼笅娓稿彧閲囨牱鍙锛堢敾闈㈠唴锛夐儴鍒嗐€?
  ///
  /// 娉ㄦ剰锛氬钩琛屽洓杈瑰舰閽宠鍚庝竴鑸笉鍐嶆槸骞宠鍥涜竟褰紝浣嗕粛鏄?*鍑?*鍥涜竟褰笖淇濇寔
  /// 椤剁偣鐨勫惊鐜『搴忥紙宸︿笂鈫掑彸涓娾啋鍙充笅鈫掑乏涓嬶級锛宍analyzeColor` 鐨勫嚫鍥涜竟褰?
  /// 鍒ゅ畾锛坄_pointInQuad`锛変笉鍙楀奖鍝嶃€?
  final double minX, minY, maxX, maxY;

  /// 鑹插潡杞粨鍥涜竟褰紙涓€鑸洓杈瑰舰锛屽洓瑙掞級銆備负绌烘椂 [corners] 鐢?sideA/sideB/angle
  /// 鐨勭悊鎯崇煩褰紙鏃ц涓猴級銆傛帴缂濆嵆鐩搁偦涓よ壊鍧楀叡浜竟銆?
  final List<(double, double)>? rawCorners;

  const RectCandidate({
    required this.cx,
    required this.cy,
    required this.sideA,
    required this.sideB,
    required this.angleDeg,
    required this.score,
    required this.edgeSupport,
    this.minX = double.negativeInfinity,
    this.minY = double.negativeInfinity,
    this.maxX = double.infinity,
    this.maxY = double.infinity,
    this.rawCorners,
  });

  RectCandidate copyWith({double? score, double? edgeSupport}) => RectCandidate(
    cx: cx,
    cy: cy,
    sideA: sideA,
    sideB: sideB,
    angleDeg: angleDeg,
    score: score ?? this.score,
    edgeSupport: edgeSupport ?? this.edgeSupport,
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
    rawCorners: rawCorners,
  );

  /// 杩斿洖閽冲埗鍒板浘鍍忚寖鍥?`[0, imageW]脳[0, imageH]` 鐨勫壇鏈紙浠?[corners()]
  /// 鐢熸晥锛屼腑蹇?杈归暱/鏈濆悜绛夊師濮嬪嚑浣曚笉鍙橈級銆傝 [minX]/[maxX] 鐨勬敞閲娿€?
  RectCandidate clampedTo(double imageW, double imageH) => RectCandidate(
    cx: cx,
    cy: cy,
    sideA: sideA,
    sideB: sideB,
    angleDeg: angleDeg,
    score: score,
    edgeSupport: edgeSupport,
    minX: 0,
    minY: 0,
    maxX: imageW,
    maxY: imageH,
    rawCorners: rawCorners,
  );

  /// 鍥涜鐐癸紝椤哄簭 宸︿笂鈫掑彸涓娾啋鍙充笅鈫掑乏涓嬶紙鐩稿 angleDeg 鐨勫眬閮ㄥ潗鏍囷級銆?
  /// 鑻ヨ缃簡 [minX]~[maxY] 閽冲埗鑼冨洿锛屽垯姣忎釜瑙掔偣鍏堟寜骞宠鍥涜竟褰㈢畻鍑猴紝
  /// 鍐嶅悇鑷挸鍒拌寖鍥村唴锛堜繚璇佸湪鐢婚潰鍐咃級銆?
  List<(double, double)> corners() {
    double c(double v, double lo, double hi) => math.min(math.max(v, lo), hi);
    final rc = rawCorners;
    if (rc != null && rc.length == 4) {
      return [
        (c(rc[0].$1, minX, maxX), c(rc[0].$2, minY, maxY)),
        (c(rc[1].$1, minX, maxX), c(rc[1].$2, minY, maxY)),
        (c(rc[2].$1, minX, maxX), c(rc[2].$2, minY, maxY)),
        (c(rc[3].$1, minX, maxX), c(rc[3].$2, minY, maxY)),
      ];
    }
    final t = angleDeg * math.pi / 180.0;
    final ux = math.cos(t), uy = math.sin(t); // 娌?sideA
    final vx = -uy, vy = ux; // 娉曞悜锛屾部 sideB
    final ha = sideA / 2, hb = sideB / 2;
    return [
      (
        c(cx - ux * ha - vx * hb, minX, maxX),
        c(cy - uy * ha - vy * hb, minY, maxY),
      ),
      (
        c(cx + ux * ha - vx * hb, minX, maxX),
        c(cy + uy * ha - vy * hb, minY, maxY),
      ),
      (
        c(cx + ux * ha + vx * hb, minX, maxX),
        c(cy + uy * ha + vy * hb, minY, maxY),
      ),
      (
        c(cx - ux * ha + vx * hb, minX, maxX),
        c(cy - uy * ha + vy * hb, minY, maxY),
      ),
    ];
  }

  double get area => sideA * sideB;

  @override
  String toString() =>
      'Rect(胃=${angleDeg.toStringAsFixed(0)}掳 '
      '${sideA.toStringAsFixed(0)}x${sideB.toStringAsFixed(0)} '
      '@(${cx.toStringAsFixed(0)},${cy.toStringAsFixed(0)}) '
      'support=${edgeSupport.toStringAsFixed(2)})';
}

/// 鐢变竴鑸洓杈瑰舰锛堣壊鍧楄疆寤擄級鏋勯€?[RectCandidate]锛歝x/cy 鍙栬川蹇冿紝sideA/sideB
/// 鍙栧杈瑰钩鍧囷紝angleDeg 鍙栭杈规柟鍚戯紱鐪熷疄鍥涜瀛樿繘 rawCorners銆?
List<RegionQuad> _wallRegionsOrFallback(Uint8List rgba, int w, int h) {
  final q = fitEdgeRansacQuads(rgba, w, h);
  if (q.length >= 2) return q;
  return edgeRegions(rgba, w, h);
}

RectCandidate _rectFromQuad(List<(double, double)> q) {
  var cx = 0.0, cy = 0.0;
  for (final p in q) {
    cx += p.$1;
    cy += p.$2;
  }
  cx /= q.length;
  cy /= q.length;
  final sides = <double>[];
  final angles = <double>[];
  for (var i = 0; i < q.length; i++) {
    final a = q[i], b = q[(i + 1) % q.length];
    final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
    sides.add(math.sqrt(dx * dx + dy * dy));
    angles.add(math.atan2(dy, dx));
  }
  final sideA = (sides[0] + sides[2]) / 2;
  final sideB = (sides[1] + sides[3]) / 2;
  var ang = angles[0] * 180 / math.pi;
  ang %= 180;
  if (ang < 0) ang += 180;
  return RectCandidate(
    cx: cx,
    cy: cy,
    sideA: sideA,
    sideB: sideB,
    angleDeg: ang,
    score: 0.9,
    edgeSupport: 0.9,
    rawCorners: q,
  );
}

/// 鐢辩洿绾挎鏋勯€犵煩褰㈠€欓€夈€?
///
/// 鍒ゆ嵁锛堢敤鎴峰彛杩扮殑"鎵惧儚"锛夛細涓ゆ潯骞宠绾?+ 鍨傜洿鐨勪袱鏉″钩琛岀嚎銆?
/// 杩欓噷鍦?[LineSegment] 鐨勮搴︿笂鍋氾細浠诲彇涓ょ粍绾?`(a1,a2)` 涓?`(b1,b2)`锛?
/// 鑻?a 缁勬柟鍚戜笌 b 缁勬柟鍚戣繎浼煎瀭鐩达紝涓斿悇鑷袱鏉＄嚎杩戜技骞宠锛屽垯鍥涚嚎鍥存垚涓€鐭╁舰銆?
///
/// 绾嚑浣曪紝**涓嶆秹鍙婇鑹?*銆傛墍鏈夐暱搴﹂槇鍊间负缁濆鍍忕礌锛堣皟鐢ㄦ柟鎸夊伐浣滃垎杈ㄧ巼缁欙級銆?
///
/// **绱ц嚧鎬э紙2026-10-17锛?*锛氱洿绾挎鏉ヨ嚜 [detectLines]锛屽凡甯︽湁闄愮鐐?
/// `(ax,ay)-(bx,by)`銆傝嫢鍙敤鏃犻檺鐩寸嚎閰嶅锛屼細鎶婁袱棰楃浉閭绘瀛愬悇鑷殑涓€鏉″杈?
/// 褰撴垚鐭╁舰涓よ竟锛屽緱鍒拌法涓ゅ瓙鐨?骞堕泦"銆傚洜姝よ繖閲屽湪鏃犻檺鐩寸嚎閰嶅涔嬪锛岃繕瑕佹眰锛?
/// 1. A 缁勭殑姣忔潯绾挎娌?B 鏂瑰悜鐨勫疄闄呰法搴﹁瑕嗙洊 B 缁勯棿璺濈殑澶ч儴鍒嗭紱
/// 2. B 缁勫悓鐞嗚鐩?A 缁勯棿璺濓紱
/// 3. 涓ょ粍涔嬮棿涓嶈兘澶圭潃涓€鏉?灞呬腑涓旀í绌?鐨勫悓鍚戠嚎娈碉紙涓ら妫嬪瓙鐨勬帴缂濆氨鏄繖绉嶇嚎锛夈€?
///
/// 杩欐牱鐭╁舰鐢?*瀹為檯绾挎**鍥存垚锛岃€屼笉鏄敱绾跨殑鏃犻檺寤堕暱鍥存垚锛涘苟闆嗕細琚 3 鏉℃尅鎺夛紝
/// 涓ら妫嬪瓙鍒嗗埆鐢扁€滃杈?+ 鎺ョ紳鈥濆洿鎴愪袱涓揣鍥涜竟褰€?
///
/// 鑻ョ嚎娈电鐐归€€鍖栵紙鏃ц皟鐢ㄦ柟/鎵嬪伐鏋勯€犵殑鏃犻檺鐩寸嚎锛夛紝鑷姩鍥為€€鍒版棫琛屼负锛?
/// 淇濊瘉鏃㈡湁璋冪敤涓嶅彈褰卞搷銆?
///
/// **澶嶆潅搴?*锛氭湰瀹炵幇鏄洓閲嶅惊鐜紙O(n鈦?锛夛紝涓旀瘡娆″€欓€夎繕瑕佹壂涓€閬嶇嚎鍋氱揣鑷存€ф鏌?
/// 锛圤(n)锛夈€傛晠**璋冪敤鍓嶅繀椤诲厛闄愬埗绾挎暟** 鈥斺€?瑙?[selectLinesForRects]銆?
List<RectCandidate> candidateRects(
  List<LineSegment> lines, {
  double angleTolDeg = 12,
  double minSidePx = 40,
  double maxSidePx = 1e9,
  double minAspectRatio = 0.55,
  double maxAspectRatio = 1.8,
  double minExtentFrac = 0.30,
}) {
  final bounded = lines.where(_hasEndpoints).toList(growable: false);
  // 鍙鏈変竴鏍圭嚎娌℃湁绔偣锛屽氨璧版棫璺緞锛氳繖鏄€滅嚎娈佃寖鍥撮€€鍖栤€濈殑鍏煎闂搁棬銆?
  if (bounded.length != lines.length || bounded.length < 4) {
    return _candidateRectsFromLines(
      lines,
      angleTolDeg: angleTolDeg,
      minSidePx: minSidePx,
      maxSidePx: maxSidePx,
    );
  }

  final out = <_QuadSeed>[];
  for (var i = 0; i < bounded.length; i++) {
    for (var j = i + 1; j < bounded.length; j++) {
      final a1 = bounded[i], a2 = bounded[j];
      if (_angDiff(a1.normalDeg, a2.normalDeg) > angleTolDeg) continue;
      // 闈炰弗鏍煎钩琛屾椂 |rho 宸畖 浼氶珮浼?浣庝及瀹為檯杈归暱锛涘彧鐢ㄥ畠鍋氬鏉鹃绛涳紝
      // 鐪熸鐨勮竟闀跨敱鍥涙潯鐩寸嚎鐨勪氦鐐圭畻鍑猴紙涓庝富鏈哄師鍨嬩竴鑷达級銆?
      final rhoSepA = (a1.rho - a2.rho).abs();
      if (rhoSepA < minSidePx * 0.25 || rhoSepA > maxSidePx * 3.0) continue;

      for (var k = 0; k < bounded.length; k++) {
        for (var l = k + 1; l < bounded.length; l++) {
          final b1 = bounded[k], b2 = bounded[l];
          if (_angDiff(b1.normalDeg, b2.normalDeg) > angleTolDeg) continue;
          if ((_angDiff(b1.normalDeg, a1.normalDeg) - 90).abs() > angleTolDeg) {
            continue;
          }
          final rhoSepB = (b1.rho - b2.rho).abs();
          if (rhoSepB < minSidePx * 0.25 || rhoSepB > maxSidePx * 3.0) {
            continue;
          }

          final p11 = _intersect(a1, b1);
          final p12 = _intersect(a1, b2);
          final p21 = _intersect(a2, b1);
          final p22 = _intersect(a2, b2);
          if (p11 == null || p12 == null || p21 == null || p22 == null) {
            continue;
          }
          final pts = _orderQuad([p11, p12, p21, p22]);
          final sides = <double>[];
          for (var q = 0; q < 4; q++) {
            final p = pts[q], r = pts[(q + 1) % 4];
            sides.add(math.sqrt(
              (r.$1 - p.$1) * (r.$1 - p.$1) +
                  (r.$2 - p.$2) * (r.$2 - p.$2),
            ));
          }
          final mn = sides.reduce(math.min);
          final mx = sides.reduce(math.max);
          if (mn < minSidePx || mx > maxSidePx) continue;
          final aspect = mx / math.max(1e-6, mn);
          if (aspect < minAspectRatio || aspect > maxAspectRatio) continue;
          // 瀵硅竟闀垮害宸紙闈炲钩琛屽洓杈瑰舰/閫忚锛夎繃澶?-> 涓嶆槸鍗曢妫嬪瓙鐨勭揣鍥涜竟褰€?
          if ((sides[0] - sides[2]).abs() / math.max(sides[0], sides[2]) >
              0.35) {
            continue;
          }
          if ((sides[1] - sides[3]).abs() / math.max(sides[1], sides[3]) >
              0.35) {
            continue;
          }
          // 鍥涜鎺ヨ繎鐩磋锛?0掳鈥?10掳锛夈€?
          // 闀垮姣?>2 鐨勫€欓€夊彧鑳芥槸"涓ら妫嬪瓙鐭竟鐩告帴鐨勫苟闆?鈥斺€斿簲鏄煩褰€?
          // 鑻ヨ搴︽槑鏄惧亸绂荤洿瑙掞紝璇存槑鍥涙潯绾垮洿鎴愮殑鏄枩妗嗭紙涓嶆槸骞堕泦锛夛紝蹇呴』鎷掔粷锛?
          // 鍚﹀垯浼氳 splitUnionQuadBySeam 璇垏鎴愬崐棰楁瀛愶紙瀹炴祴锛氭帓闀垮彧妗嗕竴涓瓧锛夈€?
          final isUnionLike = aspect > 2.0;
          const loDeg = 70.0, hiDeg = 110.0;
          const unionLoDeg = 76.0, unionHiDeg = 104.0;
          var anglesOk = true;
          for (var q = 0; q < 4; q++) {
            final p0 = pts[(q + 3) % 4], p1 = pts[q], p2 = pts[(q + 1) % 4];
            final v1x = p0.$1 - p1.$1, v1y = p0.$2 - p1.$2;
            final v2x = p2.$1 - p1.$1, v2y = p2.$2 - p1.$2;
            final dot = v1x * v2x + v1y * v2y;
            final n1 = math.sqrt(v1x * v1x + v1y * v1y);
            final n2 = math.sqrt(v2x * v2x + v2y * v2y);
            final cosA = (dot / math.max(1e-9, n1 * n2)).clamp(-1.0, 1.0);
            final ang = math.acos(cosA) * 180.0 / math.pi;
            final lo = isUnionLike ? unionLoDeg : loDeg;
            final hi = isUnionLike ? unionHiDeg : hiDeg;
            if (ang < lo || ang > hi) {
              anglesOk = false;
              break;
            }
          }
          if (!anglesOk) continue;

          // 绔偣瑕嗙洊锛堜繚鐣欏師鍒ゆ嵁锛岄槻姝㈣繙闅斿钩琛岀嚎鍑棤闄愬欢闀垮鎵╂垚骞堕泦锛?
          final aLo = math.min(a1.rho, a2.rho);
          final aHi = math.max(a1.rho, a2.rho);
          final a1Span = _span(a1, a1.normalDeg, alongNormal: false);
          final a2Span = _span(a2, a1.normalDeg, alongNormal: false);
          final b1T = _project(b1, a1.normalDeg, alongNormal: false);
          final b2T = _project(b2, a1.normalDeg, alongNormal: false);
          final bLo = math.min(b1T, b2T);
          final bHi = math.max(b1T, b2T);
          final ca1 = _coverage(a1Span.$1, a1Span.$2, bLo, bHi);
          final ca2 = _coverage(a2Span.$1, a2Span.$2, bLo, bHi);
          if (ca1 < minExtentFrac || ca2 < minExtentFrac) continue;

          final b1Span = _span(b1, a1.normalDeg, alongNormal: true);
          final b2Span = _span(b2, a1.normalDeg, alongNormal: true);
          final cb1 = _coverage(b1Span.$1, b1Span.$2, aLo, aHi);
          final cb2 = _coverage(b2Span.$1, b2Span.$2, aLo, aHi);
          if (cb1 < minExtentFrac || cb2 < minExtentFrac) continue;

          // sideA 娌?a1.normalDeg锛氬彇鏂瑰悜鏈€鎺ヨ繎瀹冪殑涓€瀵瑰杈规眰骞冲潎锛?
          // sideB 鍙栧彟涓€瀵广€傝繖鏍烽潪涓ユ牸骞宠绾跨殑瀹為檯浜ょ偣杈归暱鎵嶈淇濈暀銆?
          final dirs = <double>[];
          for (var q = 0; q < 4; q++) {
            final p = pts[q], r = pts[(q + 1) % 4];
            var d = math.atan2(r.$2 - p.$2, r.$1 - p.$1) * 180.0 / math.pi;
            d %= 180.0;
            if (d < 0) d += 180.0;
            dirs.add(d);
          }
          final d02 = (_angDiff(dirs[0], a1.normalDeg) +
                  _angDiff(dirs[2], a1.normalDeg)) /
              2;
          final d13 = (_angDiff(dirs[1], a1.normalDeg) +
                  _angDiff(dirs[3], a1.normalDeg)) /
              2;
          final double sideA, sideB;
          if (d02 <= d13) {
            sideA = (sides[0] + sides[2]) / 2;
            sideB = (sides[1] + sides[3]) / 2;
          } else {
            sideA = (sides[1] + sides[3]) / 2;
            sideB = (sides[0] + sides[2]) / 2;
          }
          final cx = (pts[0].$1 + pts[1].$1 + pts[2].$1 + pts[3].$1) / 4;
          final cy = (pts[0].$2 + pts[1].$2 + pts[2].$2 + pts[3].$2) / 4;

          out.add(
            _QuadSeed(
              RectCandidate(
                cx: cx,
                cy: cy,
                sideA: sideA,
                sideB: sideB,
                angleDeg: a1.normalDeg,
                score: 0,
                edgeSupport: 0,
              ),
              ca1 + ca2 + cb1 + cb2,
            ),
          );
        }
      }
    }
  }
  final seeds = _dedupeSeeds(out);
  return [for (final s in seeds) s.rect];
}

/// 鍥涗釜浜ょ偣鎸夌粫涓績鐨勮搴︽帓搴忥紙淇濊瘉椤剁偣寰幆椤哄簭锛夈€?
List<(double, double)> _orderQuad(List<(double, double)> pts) {
  var cx = 0.0, cy = 0.0;
  for (final p in pts) {
    cx += p.$1;
    cy += p.$2;
  }
  cx /= pts.length;
  cy /= pts.length;
  return [...pts]..sort((a, b) {
    final aa = math.atan2(a.$2 - cy, a.$1 - cx);
    final bb = math.atan2(b.$2 - cy, b.$1 - cx);
    return aa.compareTo(bb);
  });
}

/// 鏃х殑鏃犵鐐癸紙鏃犻檺鐩寸嚎锛夐厤瀵归€昏緫銆傜鐐圭己澶辨椂浣滀负鍏煎鍥為€€銆?
List<RectCandidate> _candidateRectsFromLines(
  List<LineSegment> lines, {
  required double angleTolDeg,
  required double minSidePx,
  required double maxSidePx,
}) {
  final out = <RectCandidate>[];
  for (var i = 0; i < lines.length; i++) {
    for (var j = i + 1; j < lines.length; j++) {
      final a1 = lines[i], a2 = lines[j];
      if (_angDiff(a1.normalDeg, a2.normalDeg) > angleTolDeg) continue;
      final sideA = (a1.rho - a2.rho).abs();
      if (sideA < minSidePx || sideA > maxSidePx) continue;

      for (var k = 0; k < lines.length; k++) {
        for (var l = k + 1; l < lines.length; l++) {
          final b1 = lines[k], b2 = lines[l];
          if (_angDiff(b1.normalDeg, b2.normalDeg) > angleTolDeg) continue;
          if ((_angDiff(b1.normalDeg, a1.normalDeg) - 90).abs() > angleTolDeg) {
            continue;
          }
          final sideB = (b1.rho - b2.rho).abs();
          if (sideB < minSidePx || sideB > maxSidePx) continue;

          final c = _intersectCenter(a1, a2, b1, b2);
          if (c == null) continue;
          out.add(
            RectCandidate(
              cx: c.$1,
              cy: c.$2,
              sideA: sideA,
              sideB: sideB,
              angleDeg: a1.normalDeg,
              score: 0,
              edgeSupport: 0,
            ),
          );
        }
      }
    }
  }
  return out;
}

bool _hasEndpoints(LineSegment l) =>
    l.ax != null && l.ay != null && l.bx != null && l.by != null;

/// 绾挎鍦?[angleDeg] 鍧愭爣绯讳笅鐨勮法搴︼細娌挎硶鍚戯紙n锛夋垨娌垮垏鍚戯紙t锛夈€?
(double, double) _span(
  LineSegment l,
  double angleDeg, {
  required bool alongNormal,
}) {
  final p = _project(l, angleDeg, alongNormal: alongNormal);
  final q = _project2(l, angleDeg, alongNormal: alongNormal);
  return (math.min(p, q), math.max(p, q));
}

double _project(LineSegment l, double angleDeg, {required bool alongNormal}) {
  final t = angleDeg * math.pi / 180.0;
  final x = l.ax!, y = l.ay!;
  return alongNormal
      ? x * math.cos(t) + y * math.sin(t)
      : -x * math.sin(t) + y * math.cos(t);
}

double _project2(LineSegment l, double angleDeg, {required bool alongNormal}) {
  final t = angleDeg * math.pi / 180.0;
  final x = l.bx!, y = l.by!;
  return alongNormal
      ? x * math.cos(t) + y * math.sin(t)
      : -x * math.sin(t) + y * math.cos(t);
}

double _coverage(
  double segLo,
  double segHi,
  double intervalLo,
  double intervalHi,
) {
  final len = intervalHi - intervalLo;
  if (len <= 1e-6) return 0;
  final overlap = math.min(segHi, intervalHi) - math.max(segLo, intervalLo);
  return overlap <= 0 ? 0 : overlap / len;
}

/// 鍊欓€?+ 鍥涙潯杈圭殑绾挎瑕嗙洊璐ㄩ噺锛堢敤浜庡尯鍒嗏€滅揣鍥涜竟褰⑩€濆拰灞€閮?澶栨墿妗嗭級銆?
class _QuadSeed {
  final RectCandidate rect;
  final double coverage;
  const _QuadSeed(this.rect, this.coverage);
}

List<_QuadSeed> _dedupeSeeds(List<_QuadSeed> seeds) {
  final kept = <_QuadSeed>[];
  for (final s in seeds) {
    final i = kept.indexWhere(
      (k) =>
          (k.rect.cx - s.rect.cx).abs() <= 2.0 &&
          (k.rect.cy - s.rect.cy).abs() <= 2.0 &&
          (k.rect.sideA - s.rect.sideA).abs() <= 2.0 &&
          (k.rect.sideB - s.rect.sideB).abs() <= 2.0 &&
          _angDiff(k.rect.angleDeg, s.rect.angleDeg) <= 2.0,
    );
    if (i < 0) {
      kept.add(s);
    } else if (s.coverage > kept[i].coverage) {
      kept[i] = s;
    }
  }
  return kept;
}

/// 鍘绘帀鈥滅敱涓ら妫嬪瓙鎷兼垚鐨勫苟闆嗏€濆€欓€夈€?
///
/// 浠呮湁绔偣璺ㄥ害杩樹笉澶燂細涓ら妫嬪瓙鐩搁偦鏃讹紝澶栦晶杈瑰彲鑳藉湪 Hough 闃舵杩炴垚涓€鏉￠暱绾匡紝
/// 浜庢槸鈥滃乏涓婂杈?+ 鍙充笅澶栬竟 + 涓ゆ潯鐭竟鈥濅篃鑳藉洿鍑轰竴涓悎娉曠殑銆佺鐐硅鐩栬壇濂界殑
/// 澶х煩褰⑩€斺€斾絾瀹冭法杩囦簡涓ゅ瓙銆傝繖閲屽仛**鍊欓€夌骇**鏍￠獙锛氳嫢鏌愪釜鍊欓€夋伆濂借兘琚袱涓?
/// 闈㈢Н鏇村皬鐨勫€欓€夋部涓€鏉¤酱鎷煎嚭鏉ワ紙鍚屽悜銆佸叡浜暱杈广€佺煭杈圭浉鍔犮€佷腑蹇冨垎灞呬袱渚э級锛?
/// 鍒欏畠鏄苟闆嗭紝涓㈠純銆傛枃瀛楃瑪鐢婚€犳垚鐨勫皬鍐呯嚎涓嶄細鍑┖鐢熸垚涓や釜鍙嫾鎺ョ殑瀛愬€欓€夛紝
/// 鍥犳涓嶄細鍍忊€滄鏌ュ唴閮ㄧ嚎鈥濋偅鏍疯鏉€鍗曢妫嬪瓙銆?
/// 鍘绘帀鈥滅敱涓ら妫嬪瓙鎷兼垚鐨勫苟闆嗏€濆€欓€夛紙鍦ㄦ墦鍒嗕箣鍚庤皟鐢級銆?
///
/// 涓ら妫嬪瓙鐨勫瓙鍊欓€夋湰韬氨鏄珮缃俊妫嬪瓙锛坄score` 涓庣埗妗嗗悓閲忕骇锛夛紱鑰屽崟棰楁瀛?
/// 鍐呴儴鐢辨枃瀛?灞€閮ㄨ竟鎷煎嚭鏉ョ殑鍋囧瓙妗嗗垎鏁版槑鏄炬洿浣庛€傜敤杩欎釜宸紓閬垮厤鎶婂崟棰楁瀛?
/// 璇垽鎴愬苟闆嗐€俙score` 蹇呴』宸茬敱 [scoreRect] 濉ソ銆?
List<RectCandidate> suppressCompositeRects(List<RectCandidate> rs) {
  final keep = List<bool>.filled(rs.length, true);
  for (var i = 0; i < rs.length; i++) {
    final r = rs[i];
    for (var a = 0; a < rs.length && keep[i]; a++) {
      if (a == i || !keep[a]) continue;
      final ca = rs[a];
      // 鐪熷苟闆嗭細姣忎釜瀛愭闈㈢Н閮芥帴杩戠埗妗嗙殑涓€鍗婏紙鐖?瀛?鈮?.85锛夈€?
      if (ca.area * 1.85 > r.area) continue;
      if (ca.score < r.score * 0.88) continue;
      for (var b = a + 1; b < rs.length; b++) {
        if (b == i || !keep[b]) continue;
        final cb = rs[b];
        if (cb.area * 1.85 > r.area) continue;
        if (cb.score < r.score * 0.88) continue;
        if (_isComposite(r, ca, cb)) {
          keep[i] = false;
          break;
        }
      }
    }
  }
  return [
    for (var i = 0; i < rs.length; i++)
      if (keep[i]) rs[i],
  ];
}

/// 涓や釜瀛愬€欓€夋槸鍚﹀儚鈥滀袱棰楀悓绫绘瀛愨€濓紙灏哄鐩歌繎锛夈€?
///
/// 妫嬪瓙闈㈤噷涔熷彲鑳藉嚭鐜颁袱涓皬鍐呮鎭板ソ鎷兼垚涓€涓€滅埗妗嗏€濓紝鑻ヤ笉鍔犲昂瀵哥浉浼肩害鏉燂紝
/// 浼氭妸鍗曢妫嬪瓙璇垽鎴愬苟闆嗐€傜浉閭讳袱瀛愯櫧鐒跺ぇ灏忓彲鏈夊樊寮傦紝浣嗛暱/鐭竟閮藉湪
/// 鍚屼竴閲忕骇锛堝疄娴嬩袱瀛愰暱杈规瘮 鈮?.1銆佺煭杈规瘮 鈮?.2锛夈€?
bool _similarPieceSize(RectCandidate a, RectCandidate b) {
  final as = a.sideA < a.sideB ? (a.sideA, a.sideB) : (a.sideB, a.sideA);
  final bs = b.sideA < b.sideB ? (b.sideA, b.sideB) : (b.sideB, b.sideA);
  final longRatio = math.max(as.$2, bs.$2) / math.min(as.$2, bs.$2);
  final shortRatio = math.max(as.$1, bs.$1) / math.min(as.$1, bs.$1);
  return longRatio <= 1.25 && shortRatio <= 1.30;
}

bool _isComposite(RectCandidate parent, RectCandidate a, RectCandidate b) {
  if ((a.area + b.area - parent.area).abs() > parent.area * 0.20) return false;
  if (!_similarPieceSize(a, b)) return false;
  final ea = _localExtent(parent, a);
  final eb = _localExtent(parent, b);
  final u = parent.sideA, v = parent.sideB;

  bool nearlyFull(double len, double target) =>
      len >= target * 0.72 && len <= target * 1.28;

  // 娌?v 杞存嫾鎺ワ細涓ゅ瓙閮芥í璺ㄦ暣涓?u锛寁 鏂瑰悜闀垮害鐩稿姞銆?
  final splitV =
      nearlyFull(ea.uLen, u) &&
      nearlyFull(eb.uLen, u) &&
      ea.vLen > v * 0.15 &&
      eb.vLen > v * 0.15 &&
      ea.vLen < v * 0.85 &&
      eb.vLen < v * 0.85 &&
      (ea.vLen + eb.vLen - v).abs() <= v * 0.15 &&
      ea.cu.abs() <= u * 0.20 &&
      eb.cu.abs() <= u * 0.20 &&
      ea.cv * eb.cv < 0 &&
      ((ea.cv - eb.cv).abs() - (ea.vLen + eb.vLen) / 2).abs() <= v * 0.20;

  // 娌?u 杞存嫾鎺ワ細涓ゅ瓙閮界旱璺ㄦ暣涓?v锛寀 鏂瑰悜闀垮害鐩稿姞銆?
  final splitU =
      nearlyFull(ea.vLen, v) &&
      nearlyFull(eb.vLen, v) &&
      ea.uLen > u * 0.15 &&
      eb.uLen > u * 0.15 &&
      ea.uLen < u * 0.85 &&
      eb.uLen < u * 0.85 &&
      (ea.uLen + eb.uLen - u).abs() <= u * 0.15 &&
      ea.cv.abs() <= v * 0.20 &&
      eb.cv.abs() <= v * 0.20 &&
      ea.cu * eb.cu < 0 &&
      ((ea.cu - eb.cu).abs() - (ea.uLen + eb.uLen) / 2).abs() <= u * 0.20;

  return splitV || splitU;
}

class _LocalExtent {
  final double uMin, uMax, vMin, vMax;
  const _LocalExtent(this.uMin, this.uMax, this.vMin, this.vMax);
  double get uLen => uMax - uMin;
  double get vLen => vMax - vMin;
  double get cu => (uMin + uMax) / 2;
  double get cv => (vMin + vMax) / 2;
}

/// 瀛愬€欓€夊湪鐖跺€欓€夊眬閮ㄥ潗鏍囩郴锛坲 娌跨埗 sideA锛寁 娌跨埗 sideB锛変腑鐨勮寖鍥淬€?
_LocalExtent _localExtent(RectCandidate parent, RectCandidate child) {
  final t = parent.angleDeg * math.pi / 180.0;
  final c = math.cos(t), s = math.sin(t);
  final pu = parent.cx * c + parent.cy * s;
  final pv = -parent.cx * s + parent.cy * c;
  var uMin = double.infinity, uMax = -double.infinity;
  var vMin = double.infinity, vMax = -double.infinity;
  for (final p in child.corners()) {
    final u = p.$1 * c + p.$2 * s - pu;
    final v = -p.$1 * s + p.$2 * c - pv;
    if (u < uMin) uMin = u;
    if (u > uMax) uMax = u;
    if (v < vMin) vMin = v;
    if (v > vMax) vMax = v;
  }
  return _LocalExtent(uMin, uMax, vMin, vMax);
}

double _angDiff(double a, double b) {
  var d = (a - b).abs() % 180.0;
  if (d > 90) d = 180 - d;
  return d;
}

/// 闄愬埗鍙備笌缁勭煩褰㈢殑绾挎暟锛屾帶鍒?[candidateRects] 鐨?O(n鈦? 浠ｄ环銆?
///
/// 鍋氭硶锛氬厛鎸?support锛堣惤鍦ㄨ绾夸笂鐨勬搴﹀儚绱犳暟锛夊彇鍓?[maxLines] 鏉°€?
/// 杩?*涓嶆槸**"鎺掗櫎娉?鈥斺€斿畠涓嶆寜浠讳綍绫诲埆绛涙帀涓滆タ锛屽彧鏄檺鍒惰绠楅噺锛?
/// support 浣庢湰灏辨槸寮辫竟锛堜笉鏋勬垚"寮鸿竟鐣?锛屼笌鐢ㄦ埛鍒ゆ嵁涓€鑷达級銆?
List<LineSegment> selectLinesForRects(
  List<LineSegment> lines, {
  int maxLines = 40,
}) {
  if (lines.length <= maxLines) return lines;
  final sorted = [...lines]..sort((a, b) => b.support.compareTo(a.support));
  return sorted.take(maxLines).toList();
}

/// 鍥涙潯绾垮洿鎴愮殑鐭╁舰涓績锛氫袱缁勭殑浜ょ偣鍙栧钩鍧囥€?
(double, double)? _intersectCenter(
  LineSegment a1,
  LineSegment a2,
  LineSegment b1,
  LineSegment b2,
) {
  double sx = 0, sy = 0;
  var n = 0;
  for (final a in [a1, a2]) {
    for (final b in [b1, b2]) {
      final p = _intersect(a, b);
      if (p == null) continue;
      sx += p.$1;
      sy += p.$2;
      n++;
    }
  }
  if (n == 0) return null;
  return (sx / n, sy / n);
}

/// 涓ゆ潯娉曞紡鐩寸嚎鐨勪氦鐐癸細`x路cos(normalDeg) + y路sin(normalDeg) = rho`銆?
(double, double)? _intersect(LineSegment l1, LineSegment l2) {
  final t1 = l1.normalDeg * math.pi / 180.0;
  final t2 = l2.normalDeg * math.pi / 180.0;
  final det = math.cos(t1) * math.sin(t2) - math.sin(t1) * math.cos(t2);
  if (det.abs() < 1e-6) return null; // 骞宠
  final x = (l1.rho * math.sin(t2) - l2.rho * math.sin(t1)) / det;
  final y = (l2.rho * math.cos(t1) - l1.rho * math.cos(t2)) / det;
  return (x, y);
}

/// 鍥涙潯杈硅惤鍦?*寮鸿竟缂樹笖鏂瑰悜涓€鑷?*鐨勯噰鏍锋瘮渚?鈥斺€?鍗崇敤鎴疯鐨?寮鸿竟鐣?銆?
///
/// 娌挎瘡鏉¤竟绛夎窛閲囨牱锛涘湪姣忎釜閲囨牱鐐圭殑 **卤[searchRadius] 閭诲煙**鍐呭彇鏈€寮烘搴﹀儚绱狅紝
/// 鑻ュ叾 `mag >= magThreshold` 涓旂嚎娈垫柟鍚戜笌杩欐潯杈圭殑鏂瑰悜宸湪 [angleTolDeg] 鍐咃紝璁颁负鍛戒腑銆?
/// 杩斿洖鍥涜竟鍛戒腑鐨勬€绘瘮渚嬨€?
///
/// **涓轰粈涔堝繀椤诲仛閭诲煙鎼滅储锛堜笉鏄彲閫変紭鍖栵級**锛?
/// 涓婃父鐩寸嚎妫€娴嬫湁閲忓寲璇樊鈥斺€旀硶绾胯妗跺 5掳锛埪?.5掳锛夈€乺ho 妗?3px銆?
/// 瀵逛竴鏉￠暱 L 鐨勮竟锛屾硶绾胯璇樊浼氳妫€鍑虹殑绾跨浉瀵圭湡瀹炶竟缂樺亸绉绘渶澶?
/// `L路sin(2.5掳) 鈮?L/23`锛圠=60 鏃剁害 2.6px锛夈€傝嫢閲囨牱鐐瑰彧鎸?`round()` 鍙栧崟鍍忕礌锛?
/// 澶ч噺閲囨牱鐐逛細钀借繘妫嬪瓙**闈㈠唴**锛堟澶勬棤姊害锛夎€屼笉鏄惤鍦?1~3px 瀹界殑鐪熷疄杈圭紭涓婏紝
/// 瀵艰嚧鐪熸柟鍧楃殑鏀寔鐜囪涓ラ噸浣庝及锛堝疄娴嬩粎 0.275锛夈€?
/// 閭诲煙鎼滅储姝ｆ槸"杩欐潯杈归檮杩戞湁娌℃湁寮鸿竟缂?鐨勫繝瀹炲疄鐜般€?
double edgeSupport(
  RectCandidate r,
  Gradients g,
  int w,
  int h, {
  // 铏藉凡鍒囧埌棰滆壊姊害锛屼絾姝ら槇鍊煎湪 d98c1d8 涓婅皟涓?120 鍚?A/B 鍑€鍥炲綊
  // 锛圥ASS 21鈫?0銆佷粎棰滆壊閿?22鈫?4锛屼粎灏戝瓙 1鈫?锛夛紝鎸夎瘎瀹″垽鎹?*淇濇寔 48** 鍘熷€硷紱
  // 棰滆壊 mag 澶у彧浼氳鏈氨涓嶅彈闄愮殑鍛戒腑鏇寸ǔ锛岄槇鍊?48 宸茶 0.35 鍒嗘暟闂ㄧ害鏉熴€?
  double magThreshold = 48,
  double angleTolDeg = 20,
  int searchRadius = 3,
}) {
  final cs = r.corners();
  var hit = 0, total = 0;
  for (var e = 0; e < 4; e++) {
    final p0 = cs[e];
    final p1 = cs[(e + 1) % 4];
    final dx = p1.$1 - p0.$1;
    final dy = p1.$2 - p0.$2;
    final len = math.sqrt(dx * dx + dy * dy);
    final steps = math.max(8, len ~/ 3);
    // 璇ヨ竟鏂瑰悜锛堟ā 180锛?
    var edgeAng = math.atan2(dy, dx) * 180.0 / math.pi % 180.0;
    if (edgeAng < 0) edgeAng += 180.0;
    for (var s = 0; s < steps; s++) {
      final t = s / (steps - 1);
      final x0 = (p0.$1 + dx * t).round();
      final y0 = (p0.$2 + dy * t).round();
      total++;
      // 鍦?卤searchRadius 閭诲煙鍐呮壘鏈€寮轰笖鏂瑰悜涓€鑷磋€?
      var ok = false;
      for (var oy = -searchRadius; oy <= searchRadius && !ok; oy++) {
        for (var ox = -searchRadius; ox <= searchRadius; ox++) {
          final x = x0 + ox, y = y0 + oy;
          if (x < 0 || y < 0 || x >= w || y >= h) continue;
          final i = y * w + x;
          if (g.mag[i] < magThreshold) continue;
          if (_angDiff(g.lineAngleDeg[i], edgeAng) <= angleTolDeg) {
            ok = true;
            break;
          }
        }
      }
      if (ok) hit++;
    }
  }
  return total == 0 ? 0 : hit / total;
}

/// 缁欏€欓€夋墦鍒嗭紙褰撳墠 `score = edgeSupport`锛夈€?
RectCandidate scoreRect(RectCandidate r, Gradients g, int w, int h) {
  final s = edgeSupport(r, g, w, h);
  return r.copyWith(edgeSupport: s, score: s);
}

double _rectIou(RectCandidate a, RectCandidate b) {
  // 鐢ㄨ酱瀵归綈鍖呭洿鐩掕繎浼硷紙鍊欓€夊彲鏃嬭浆锛屼絾 IoU 鍙敤浜庡幓閲嶏紝杩戜技瓒冲锛?
  List<double> bbox(RectCandidate r) {
    final cs = r.corners();
    var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
    for (final c in cs) {
      if (c.$1 < x0) x0 = c.$1;
      if (c.$1 > x1) x1 = c.$1;
      if (c.$2 < y0) y0 = c.$2;
      if (c.$2 > y1) y1 = c.$2;
    }
    return [x0, y0, x1, y1];
  }

  final A = bbox(a), B = bbox(b);
  final l = math.max(A[0], B[0]);
  final t = math.max(A[1], B[1]);
  final r = math.min(A[2], B[2]);
  final bo = math.min(A[3], B[3]);
  if (r <= l || bo <= t) return 0;
  final inter = (r - l) * (bo - t);
  final ua = (A[2] - A[0]) * (A[3] - A[1]);
  final ub = (B[2] - B[0]) * (B[3] - B[1]);
  return inter / (ua + ub - inter);
}

/// 涓や釜鍥涜竟褰紙鍑搞€侀《鐐规湁搴忥級鐨勭湡瀹炰氦骞舵瘮锛圫utherland鈥揌odgman 瑁佸壀锛夈€?
///
/// `_rectIou` 鐢ㄨ酱瀵归綈鍖呭洿鐩掕繎浼硷紱鏃嬭浆妫嬪瓙鐩搁偦鏃?AABB 浼氶噸鍙犺繃澶氾紝鍙兘鎶?
/// 涓ら涓嶅悓鐨勬瀛愯鍒や负閲嶅彔銆傜揣鍥涜竟褰㈤€夋嫨涓庢渶缁堜袱棰椾簰鏂ユ鏌ョ敤鏈嚱鏁般€?
double _quadIou(RectCandidate a, RectCandidate b) =>
    _quadIouPts(a.corners(), b.corners());

double _quadIouPts(
  List<(double, double)> a,
  List<(double, double)> b,
) {
  final areaA = _polyArea(a).abs();
  final areaB = _polyArea(b).abs();
  if (areaA < 1e-9 || areaB < 1e-9) return 0;
  final inter = _polyIntersectArea(a, b);
  return inter / math.max(1e-9, areaA + areaB - inter);
}

double _polyArea(List<(double, double)> p) {
  var s = 0.0;
  for (var i = 0; i < p.length; i++) {
    final q = p[(i + 1) % p.length];
    s += p[i].$1 * q.$2 - q.$1 * p[i].$2;
  }
  return s / 2;
}

double _polyIntersectArea(
  List<(double, double)> a,
  List<(double, double)> b,
) {
  var clip = _ccw(a);
  final subject = _ccw(b);
  for (var i = 0; i < subject.length && clip.isNotEmpty; i++) {
    final p1 = subject[i], p2 = subject[(i + 1) % subject.length];
    final input = clip;
    clip = <(double, double)>[];
    double cross((double, double) p) =>
        (p2.$1 - p1.$1) * (p.$2 - p1.$2) -
        (p2.$2 - p1.$2) * (p.$1 - p1.$1);
    for (var j = 0; j < input.length; j++) {
      final cur = input[j], prev = input[(j + input.length - 1) % input.length];
      final curIn = cross(cur) >= -1e-9;
      final prevIn = cross(prev) >= -1e-9;
      if (curIn) {
        if (!prevIn) clip.add(_lineIntersect(prev, cur, p1, p2));
        clip.add(cur);
      } else if (prevIn) {
        clip.add(_lineIntersect(prev, cur, p1, p2));
      }
    }
  }
  return clip.isEmpty ? 0.0 : _polyArea(clip).abs();
}

List<(double, double)> _ccw(List<(double, double)> p) =>
    _polyArea(p) < 0 ? p.reversed.toList() : p;

(double, double) _lineIntersect(
  (double, double) a,
  (double, double) b,
  (double, double) c,
  (double, double) d,
) {
  final rX = b.$1 - a.$1, rY = b.$2 - a.$2;
  final sX = d.$1 - c.$1, sY = d.$2 - c.$2;
  final den = rX * sY - rY * sX;
  if (den.abs() < 1e-9) return b;
  final t = ((c.$1 - a.$1) * sY - (c.$2 - a.$2) * sX) / den;
  return (a.$1 + t * rX, a.$2 + t * rY);
}

/// 閲嶅彔鍊欓€夊幓閲嶏細IoU 瓒呴槇鑰呭彧鐣欏垎楂樿€咃紙鎵撳垎鐩稿悓鍒欑暀鍏堝嚭鐜扮殑锛夈€?
List<RectCandidate> suppressOverlaps(
  List<RectCandidate> rs, {
  double iouThreshold = 0.5,
}) {
  final sorted = [...rs]..sort((a, b) => b.score.compareTo(a.score));
  final kept = <RectCandidate>[];
  for (final r in sorted) {
    if (kept.any((k) => _rectIou(k, r) > iouThreshold)) continue;
    kept.add(r);
  }
  return kept;
}

class _TightPick {
  final RectCandidate rect;
  final PieceColor color;
  final double purity;
  final double quality;
  const _TightPick(this.rect, this.color, this.purity, this.quality);
}

/// Classify a pixel into one of the four piece-background colours.
/// Text/glare/table pixels return null.
PieceColor? _pieceBgColorOf(HSVColor c) {
  if (c.v > 0.70 && c.s < 0.25) return PieceColor.white;
  if (c.h >= 190 && c.h < 270 && c.b > c.g * 1.1) return PieceColor.blue;
  if (c.h >= 80 && c.h < 190) return PieceColor.green;
  if (c.h < 80 && c.r > c.g * 1.02) return PieceColor.yellow;
  return null;
}

/// Dominant piece-background colour inside [r] and its share of all sampled
/// quad pixels. A tight per-piece quad is dominated by one colour; a union of
/// two pieces (or a box that includes the table) is mixed and scores low.
///
/// When the whole-quad fill is low (edge/occluded piece), the 4鈥?4px-equivalent
/// inner ring is also measured: a single piece is still one clean face there,
/// while a union splits the ring between both pieces.
({PieceColor color, double purity, double bandPurity})? tightQuadFill(
  RectCandidate r,
  Uint8List rgba,
  int w,
  int h,
) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final p in cs) {
    if (p.$1 < x0) x0 = p.$1;
    if (p.$1 > x1) x1 = p.$1;
    if (p.$2 < y0) y0 = p.$2;
    if (p.$2 > y1) y1 = p.$2;
  }
  final counts = <PieceColor, int>{};
  var total = 0;
  for (var y = y0.round(); y <= y1.round(); y += 2) {
    for (var x = x0.round(); x <= x1.round(); x += 2) {
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      if (!_pointInQuadPts(x.toDouble(), y.toDouble(), cs)) continue;
      total++;
      final i = (y * w + x) * 4;
      final c = _pieceBgColorOf(
          HSVColor.fromRgb(rgba[i], rgba[i + 1], rgba[i + 2]));
      if (c != null) counts[c] = (counts[c] ?? 0) + 1;
    }
  }
  if (total < 80) return null;
  var best = PieceColor.unknown;
  var bestN = 0;
  for (final e in counts.entries) {
    if (e.value > bestN) {
      best = e.key;
      bestN = e.value;
    }
  }
  if (best == PieceColor.unknown) return null;
  // 绾害鍙湪**琚綊涓烘瀛愬簳鑹茬殑鍍忕礌**閲岀畻锛堜笌涓绘満鍘熷瀷 fmax/(fmax+other) 鍚屽彛寰勶級銆?
  // 鑻ュ垎姣嶇敤鍥涜竟褰㈠唴鍏ㄩ儴鍍忕礌锛屾枃瀛?鐪╁厜/妗岄潰绛?null 鍍忕礌浼氭妸涓€棰楁甯告瀛?
  // 鐨勭函搴﹀帇鍒?0.3鈥?.5锛圕AP1471 钃濆瓙锛夛紝鍙俊闂ㄥ氨浼氳鏉€鐪熺揣鍥涜竟褰€?
  final classified = counts.values.fold<int>(0, (a, b) => a + b);
  final purity = classified == 0 ? 0.0 : bestN / classified;

  var bandPurity = 1.0;
  var bandColor = best;
  if (purity < 0.55) {
    // Match the colour detector's 4鈥?4px original-resolution inner ring
    // (working resolution is ~1/3.5 of the original here).
    final shortSide = math.min(r.sideA, r.sideB);
    final lo = shortSide * 0.015;
    final hi = shortSide * 0.05;
    final bandCounts = <PieceColor, int>{};
    var bandTotal = 0;
    for (var y = y0.round(); y <= y1.round(); y += 2) {
      for (var x = x0.round(); x <= x1.round(); x += 2) {
        if (x < 0 || y < 0 || x >= w || y >= h) continue;
        final d = _distToQuadPts(x.toDouble(), y.toDouble(), cs);
        if (d < lo || d > hi) continue;
        bandTotal++;
        final i = (y * w + x) * 4;
        final c = _pieceBgColorOf(
            HSVColor.fromRgb(rgba[i], rgba[i + 1], rgba[i + 2]));
        if (c != null) bandCounts[c] = (bandCounts[c] ?? 0) + 1;
      }
    }
    if (bandTotal >= 8) {
      var bandBest = 0;
      for (final e in bandCounts.entries) {
        if (e.value > bandBest) {
          bandBest = e.value;
          bandColor = e.key;
        }
      }
      bandPurity = bandBest / bandTotal;
    }
  }
  return (
    color: bandPurity > purity ? bandColor : best,
    purity: purity,
    bandPurity: bandPurity,
  );
}

double _distToQuadPts(double x, double y, List<(double, double)> cs) {
  var best = double.infinity;
  for (var i = 0; i < cs.length; i++) {
    final a = cs[i];
    final b = cs[(i + 1) % cs.length];
    final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
    final l2 = dx * dx + dy * dy;
    var t = l2 < 1e-9 ? 0.0 : ((x - a.$1) * dx + (y - a.$2) * dy) / l2;
    t = t.clamp(0.0, 1.0);
    final qx = a.$1 + t * dx, qy = a.$2 + t * dy;
    final d = math.sqrt((x - qx) * (x - qx) + (y - qy) * (y - qy));
    if (d < best) best = d;
  }
  return best;
}

/// Purity/shape gate for the "trusted tight quad".
///
/// Only a quad that is a single, well-filled piece may be used for the direct
/// colour read and the direct OCR crop. A legacy fallback box, a union of two
/// pieces, a text-local crop or a mixed box fails here and uses the previous
/// path instead.
bool isTrustedTightQuad(
  RectCandidate r,
  Uint8List rgba,
  int w,
  int h, {
  double minPurity = 0.55,
  double minBandPurity = 0.60,
  double minScore = 0.55,
  double maxAspect = 3.2,
  double minAreaRatio = 0.45,
  double maxAreaRatio = 2.5,
  double? pairMaxArea,
}) {
  if (r.score < minScore) return false;
  final longSide = math.max(r.sideA, r.sideB);
  final shortSide = math.min(r.sideA, r.sideB);
  if (shortSide < 1 || longSide / shortSide > maxAspect) return false;
  if (pairMaxArea != null) {
    // [pairMaxArea] is the median selected-piece area (see locate): reject a
    // text-local crop (too small) and a two-piece union (too large).
    if (r.area < pairMaxArea * minAreaRatio ||
        r.area > pairMaxArea * maxAreaRatio) {
      return false;
    }
  }
  final fill = tightQuadFill(r, rgba, w, h);
  if (fill == null) return false;
  // A high whole-quad fill is enough; a low fill (occluded/edge piece) is
  // still trusted when its inner ring is a single piece face.
  if (fill.purity < minPurity && fill.bandPurity < minBandPurity) {
    return false;
  }
  return true;
}

/// Split a wide union quad (two pieces short-edge stacked) into two per-piece
/// quads along the seam perpendicular to its long axis.
///
/// The seam is found from the colour transition inside the union: thin strips
/// perpendicular to the long axis vote for the dominant piece-face colour, and
/// the boundary between two different dominant colours is the split. This
/// handles unequal piece sizes (the split is not assumed at the midpoint).
///
/// Fallbacks when both sides share the same colour:
/// 1. strongest internal colour edge parallel to the short sides;
/// 2. the midpoint.
///
/// Returns `[r]` unchanged when the aspect is not that of a two-piece union,
/// otherwise exactly two sub-quads.
List<RectCandidate> splitUnionQuadBySeam(
  RectCandidate r,
  Uint8List rgba,
  int w,
  int h, {
  double minAspect = 2.0,
}) {
  final longSide = math.max(r.sideA, r.sideB);
  final shortSide = math.min(r.sideA, r.sideB);
  if (shortSide < 1 || longSide / shortSide <= minAspect) return [r];

  final t = r.angleDeg * math.pi / 180.0;
  final ux = math.cos(t), uy = math.sin(t); // sideA direction
  final vx = -uy, vy = ux; // sideB direction
  final longIsA = r.sideA >= r.sideB;
  final lx = longIsA ? ux : vx;
  final ly = longIsA ? uy : vy;
  final sx = longIsA ? vx : ux;
  final sy = longIsA ? vy : uy;
  final int lenL = longSide.round();

  final n = math.max(12, math.min(48, lenL ~/ 3));
  final colors = List<PieceColor?>.filled(n, null);
  final frac = List<double>.filled(n, 0.0);
  final meanR = List<double>.filled(n, 0.0);
  final meanG = List<double>.filled(n, 0.0);
  final meanB = List<double>.filled(n, 0.0);
  final pos = List<double>.filled(n, 0.0);
  final stripHalfLen = math.max(1.0, longSide / n * 0.20);

  for (var i = 0; i < n; i++) {
    final f = n == 1 ? 0.5 : i / (n - 1);
    final d = (f - 0.5) * 0.84 * longSide;
    pos[i] = d;
    final counts = <PieceColor, int>{};
    var sr = 0.0, sg = 0.0, sb = 0.0, np = 0;
    final across = math.max(3, (shortSide * 0.30).round());
    for (var a = -across; a <= across; a++) {
      final offS = a / across * (shortSide * 0.40);
      for (var e = -1; e <= 1; e++) {
        final offL = d + e * stripHalfLen;
        final x = (r.cx + lx * offL + sx * offS).round();
        final y = (r.cy + ly * offL + sy * offS).round();
        if (x < 0 || y < 0 || x >= w || y >= h) continue;
        final o = (y * w + x) * 4;
        final rr = rgba[o], gg = rgba[o + 1], bb = rgba[o + 2];
        sr += rr;
        sg += gg;
        sb += bb;
        np++;
        final c = _pieceBgColorOf(HSVColor.fromRgb(rr, gg, bb));
        if (c != null) counts[c] = (counts[c] ?? 0) + 1;
      }
    }
    if (np > 0) {
      meanR[i] = sr / np;
      meanG[i] = sg / np;
      meanB[i] = sb / np;
    }
    if (counts.isEmpty) continue;
    var best = PieceColor.unknown;
    var bestN = 0;
    var classified = 0;
    for (final e in counts.entries) {
      classified += e.value;
      if (e.value > bestN) {
        bestN = e.value;
        best = e.key;
      }
    }
    if (classified > 0 && best != PieceColor.unknown) {
      colors[i] = best;
      frac[i] = bestN / classified;
    }
  }

  double? splitT;
  // Colour transition: score each internal boundary by the purity of the two
  // sides, requiring both sides to be single-coloured and different.
  var bestScore = 0.0;
  for (var k = 2; k < n - 1; k++) {
    final leftCounts = <PieceColor, int>{};
    var leftTotal = 0;
    var leftClassified = 0;
    for (var i = 0; i < k; i++) {
      leftTotal++;
      final c = colors[i];
      if (c == null) continue;
      leftClassified++;
      leftCounts[c] = (leftCounts[c] ?? 0) + 1;
    }
    final rightCounts = <PieceColor, int>{};
    var rightTotal = 0;
    var rightClassified = 0;
    for (var i = k; i < n; i++) {
      rightTotal++;
      final c = colors[i];
      if (c == null) continue;
      rightClassified++;
      rightCounts[c] = (rightCounts[c] ?? 0) + 1;
    }
    if (leftTotal < 2 || rightTotal < 2) continue;
    var leftN = 0, rightN = 0;
    var leftDom = PieceColor.unknown, rightDom = PieceColor.unknown;
    for (final e in leftCounts.entries) {
      if (e.value > leftN) {
        leftN = e.value;
        leftDom = e.key;
      }
    }
    for (final e in rightCounts.entries) {
      if (e.value > rightN) {
        rightN = e.value;
        rightDom = e.key;
      }
    }
    if (leftDom == PieceColor.unknown ||
        rightDom == PieceColor.unknown ||
        leftDom == rightDom) {
      continue;
    }
    if (leftClassified * 2 < leftTotal ||
        rightClassified * 2 < rightTotal) {
      continue;
    }
    final lf = leftN / leftTotal, rf = rightN / rightTotal;
    final spanL = pos[k - 1] - pos[0];
    final spanR = pos[n - 1] - pos[k];
    if (spanL < longSide * 0.12 || spanR < longSide * 0.12) continue;
    final score = lf * rf;
    if (score > bestScore) {
      bestScore = score;
      splitT = (pos[k - 1] + pos[k]) / 2;
    }
  }

  // Fallback: strongest internal colour edge (same-bg pieces).
  if (splitT == null) {
    var bestDiff = 0.0;
    var bestI = -1;
    for (var i = 1; i < n - 1; i++) {
      final d = ((meanR[i] - meanR[i - 1]).abs() +
              (meanG[i] - meanG[i - 1]).abs() +
              (meanB[i] - meanB[i - 1]).abs()) /
          3.0;
      final at = (pos[i - 1] + pos[i]) / 2;
      if (at.abs() > longSide * 0.40) continue;
      if (d > bestDiff) {
        bestDiff = d;
        bestI = i;
      }
    }
    if (bestI >= 0 && bestDiff >= 10.0) {
      splitT = (pos[bestI - 1] + pos[bestI]) / 2;
    }
  }

  // Final fallback: the midpoint.
  final margin = longSide * 0.12;
  final split = (splitT ?? 0.0)
      .clamp(-(longSide / 2 - margin), longSide / 2 - margin)
      .toDouble();

  final len1 = longSide / 2 + split;
  final len2 = longSide / 2 - split;
  if (len1 < 8 || len2 < 8) return [r];

  RectCandidate part(double len, double off) => RectCandidate(
    cx: r.cx + lx * off,
    cy: r.cy + ly * off,
    sideA: longIsA ? len : r.sideA,
    sideB: longIsA ? r.sideB : len,
    angleDeg: r.angleDeg,
    score: r.score,
    edgeSupport: r.edgeSupport,
    minX: r.minX,
    minY: r.minY,
    maxX: r.maxX,
    maxY: r.maxY,
  );

  return [
    part(len1, (split - longSide / 2) / 2),
    part(len2, (split + longSide / 2) / 2),
  ];
}

bool _pointInQuadPts(double x, double y, List<(double, double)> cs) {
  var inside = false;
  for (var i = 0, j = cs.length - 1; i < cs.length; j = i++) {
    final xi = cs[i].$1, yi = cs[i].$2;
    final xj = cs[j].$1, yj = cs[j].$2;
    if ((yi > y) != (yj > y) &&
        x < (xj - xi) * (y - yi) / (yj - yi) + xi) {
      inside = !inside;
    }
  }
  return inside;
}

/// 妫嬪瓙搴曡壊鍒嗙被锛?=闈炲簳鑹? 1=blue, 2=green, 3=yellow, 4=white锛夈€?
class _ColorBodies {
  final Uint8List labels;

  /// 姣忎釜鍍忕礌鎵€灞炶繛閫氬煙 id锛?=涓嶅湪浠讳綍杩為€氬煙锛夛紱id 浠?1 寮€濮嬶紝鍏ㄥ眬鍞竴銆?
  final Int32List compId;
  final List<int> compLabel = <int>[0];
  final List<int> compSize = <int>[0];
  final List<int> compEvenSize = <int>[0];

  _ColorBodies(this.labels, int n) : compId = Int32List(n);
}

PieceColor _colorOfLabel(int l) {
  switch (l) {
    case 1:
      return PieceColor.blue;
    case 2:
      return PieceColor.green;
    case 3:
      return PieceColor.yellow;
    default:
      return PieceColor.white;
  }
}

/// 绱у洓杈瑰舰閫夋嫨涓撶敤鐨勫簳鑹叉帺鐮侊紙瀵归綈涓绘満鍘熷瀷鐨?cv2 HSV 鑼冨洿锛夈€?
///
/// 涓嶈兘鐢?[_pieceBgColorOf] 鐨勫叏閲忓垎绫伙細瀹冩妸鏆栬壊鏈ㄦ/鑳屾櫙涔熺畻鎴?yellow
/// 锛坔<80 涓?r>g锛夛紝瀵艰嚧鑳屾櫙杩為€氬煙宸ㄥぇ锛屾瀛愮殑 recall 琚帇鍒?0.05銆?
/// 杩欓噷鐨勮寖鍥存洿涓ワ紙榛?36鈥?0掳銆丼鈮?.39銆乂鈮?.35锛涚豢 70鈥?70掳锛涜摑 170鈥?30掳锛?
/// 鐧?= 浣庨ケ鍜岄珮浜級锛屽彧鐢ㄤ簬"鍝潡鍖哄煙鏄瀛愬疄浣?鐨勫弬鐓э紝涓嶅弬涓庢渶缁堝彇鑹层€?
int _maskLabel(HSVColor c) {
  if (c.s <= 0.20 && c.v >= 0.75) return 4; // white
  if (c.h >= 170 && c.h < 230 && c.s >= 0.31 && c.v >= 0.27) return 1;
  if (c.h >= 70 && c.h < 170 && c.s >= 0.31 && c.v >= 0.16 && c.v <= 0.92) {
    return 2;
  }
  if (c.h >= 36 && c.h < 80 && c.s >= 0.39 && c.v >= 0.35) return 3;
  return 0;
}

/// 鍏ㄥ浘搴曡壊鍒嗙被 + 姣忕搴曡壊鐨?*鎵€鏈?*杩為€氬煙锛堝搴斾富鏈哄師鍨嬬殑 color component锛夈€?
///
/// 鐢ㄨ繛閫氬煙鑰屼笉鏄?姣忕搴曡壊鍙暀鏈€澶у煙"锛氬悓涓€寮犵収鐗囬噷鍙兘鏈変袱棰楀悓鑹叉瀛?
/// 锛堜緥濡備袱涓櫧瀛愶級锛屽彧鐣欐渶澶у煙浼氳绗簩棰楃殑 recall 鎭掍负 0銆?
/// recall 鍙?涓庤鍥涜竟褰㈤噸鍙犳渶澶氱殑鍚岃壊杩為€氬煙"鐨勮鐩栫巼銆?
_ColorBodies _buildColorBodies(Uint8List rgba, int w, int h) {
  final n = w * h;
  final labels = Uint8List(n);
  for (var i = 0; i < n; i++) {
    final o = i * 4;
    labels[i] = _maskLabel(
      HSVColor.fromRgb(rgba[o], rgba[o + 1], rgba[o + 2]),
    );
  }
  final bodies = _ColorBodies(labels, n);
  final queue = Int32List(n);
  var nextId = 1;
  for (var start = 0; start < n; start++) {
    final label = labels[start];
    if (label == 0 || bodies.compId[start] != 0) continue;
    final id = nextId++;
    bodies.compId[start] = id;
    var qh = 0, qt = 0;
    queue[qt++] = start;
    var compSize = 0, compEven = 0;
    while (qh < qt) {
      final idx = queue[qh++];
      compSize++;
      final x = idx % w, y = idx ~/ w;
      if ((x & 1) == 0 && (y & 1) == 0) compEven++;
      for (var dy = -1; dy <= 1; dy++) {
        final yy = y + dy;
        if (yy < 0 || yy >= h) continue;
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final xx = x + dx;
          if (xx < 0 || xx >= w) continue;
          final ni = yy * w + xx;
          if (labels[ni] != label || bodies.compId[ni] != 0) continue;
          bodies.compId[ni] = id;
          queue[qt++] = ni;
        }
      }
    }
    bodies.compLabel.add(label);
    bodies.compSize.add(compSize);
    bodies.compEvenSize.add(compEven);
  }
  return bodies;
}

class _TightMetrics {
  final PieceColor color;
  final double fmax, recall, purity, score;
  const _TightMetrics(this.color, this.fmax, this.recall, this.purity, this.score);
}

/// 涓绘満鍘熷瀷鍚屽彛寰勭殑绱у洓杈瑰舰鎵撳垎锛氬～鍏呭垎鏁?+ 棰滆壊瀹炰綋 recall + 杈规敮鎸?+
/// 褰㈢姸/灏哄鍏堥獙銆俽ecall 鏄叧閿」锛氬畠璁?瑕嗙洊鏁撮妫嬪瓙瀹炰綋"鐨勬鑳滆繃
///  inscribed锛堝彧鐩栦綇涓€閮ㄥ垎锛夋垨 loose锛堢洊鍒伴偦瀛?妗岄潰锛夌殑妗嗐€?
_TightMetrics? _tightQuadMetrics(
  RectCandidate r,
  _ColorBodies bodies,
  int w,
  int h,
) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final p in cs) {
    if (p.$1 < x0) x0 = p.$1;
    if (p.$1 > x1) x1 = p.$1;
    if (p.$2 < y0) y0 = p.$2;
    if (p.$2 > y1) y1 = p.$2;
  }
  final counts = List<int>.filled(5, 0);
  final compHits = <int, int>{};
  var total = 0;
  // 閲囨牱缃戞牸涓?_buildColorBodies 鐨?evenSize 鍚屽鍋讹紙x/y 鍧囦负鍋舵暟锛夛紝
  // 鍚﹀垯 recall 鐨勫垎姣嶏紙鍋舵暟缃戞牸鍍忕礌锛変笌鍒嗗瓙锛堝亸绉?1px 鐨勭綉鏍硷級涓嶄竴鑷达紝
  // 浼氬嚭鐜?recall>1 鐨勫亣楂樺垎銆?
  final yStart = (y0.round() + 1) ~/ 2 * 2;
  final xStart = (x0.round() + 1) ~/ 2 * 2;
  for (var y = yStart; y <= y1.round(); y += 2) {
    for (var x = xStart; x <= x1.round(); x += 2) {
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      if (!_pointInQuadPts(x.toDouble(), y.toDouble(), cs)) continue;
      total++;
      final i = y * w + x;
      final label = bodies.labels[i];
      if (label == 0) continue;
      counts[label]++;
      final id = bodies.compId[i];
      if (id != 0) compHits[id] = (compHits[id] ?? 0) + 1;
    }
  }
  if (total < 80) return null;
  var dom = 0, domN = 0;
  for (var l = 1; l <= 4; l++) {
    if (counts[l] > domN) {
      dom = l;
      domN = counts[l];
    }
  }
  if (dom == 0) return null;
  var secondN = 0;
  for (var l = 1; l <= 4; l++) {
    if (l != dom && counts[l] > secondN) secondN = counts[l];
  }
  final fmax = domN / total;
  final second = secondN / total;
  // 涓庤鍥涜竟褰㈤噸鍙犳渶澶氱殑鍚屽簳鑹茶繛閫氬煙锛堟寜缁濆鍛戒腑鏁伴€夛紝閬垮厤灏忚€屽櫔鐨?
  // 杩為€氬煙鐢ㄦ瀬灏忓垎姣嶅埛鍑?recall>1锛夈€傚悓鑹插弻瀛愬悇鑷垚鍩燂紝涓嶈兘鍙彇鏈€澶у煙銆?
  var recall = 0.0;
  var bestHits = 0, bestEven = 0;
  for (final e in compHits.entries) {
    final id = e.key;
    if (bodies.compLabel[id] != dom) continue;
    if (e.value > bestHits) {
      bestHits = e.value;
      bestEven = bodies.compEvenSize[id];
    }
  }
  if (bestEven > 0) recall = bestHits / bestEven;
  recall = recall.clamp(0.0, 1.0);
  final purity = second <= 0 ? 1.0 : fmax / (fmax + second);

  final longSide = math.max(r.sideA, r.sideB);
  final shortSide = math.min(r.sideA, r.sideB);
  final scale = math.max(w, h) / 480.0;
  var sizeScore = 1.0;
  if (shortSide < 55 * scale) {
    sizeScore *= math.max(0, (shortSide - 45 * scale) / (10 * scale));
  }
  if (longSide > 130 * scale) {
    sizeScore *= math.max(0, 1 - (longSide - 130 * scale) / (45 * scale));
  }
  final aspect = longSide / math.max(1e-6, shortSide);
  final aspectScore = math.max(0, 1 - (aspect - 1) / 0.95);
  final score = 0.20 * math.min(fmax / 0.65, 1.0) +
      0.28 * math.min(recall / 0.95, 1.0) +
      0.22 * r.edgeSupport +
      0.10 * 1.0 + // 鍊欓€夊凡閫氳繃 70掳鈥?10掳 瑙掓鏌?
      0.06 * aspectScore +
      0.06 * sizeScore +
      0.08 * purity;
  return _TightMetrics(_colorOfLabel(dom), fmax, recall, purity, score);
}

/// 閫夌揣 per-piece 鍥涜竟褰紙涓绘満鍘熷瀷鍚屽彛寰勶級銆?
///
/// 涓嶅啀鎸?`edgeScore * purity虏 * area` 鎺掞紙閭ｄ細鍋忓悜"澶ц€岀函"鐨勬闈?骞堕泦妗嗭級锛?
/// 鑰屾槸鎸?瑕嗙洊棰滆壊瀹炰綋 recall + 濉厖 fmax + 杈规敮鎸?+ 灏哄/褰㈢姸"鎵撳垎锛?
/// 杩囨护 `fmax < 0.25 || recall < 0.55`锛屽啀鎸夐鑹插仛 IoU 鍘婚噸锛堝悓涓€鐗╃悊妫嬪瓙鍙暀
/// 鍒嗘暟鏈€楂樼殑涓€涓級銆傝繑鍥炵殑 `RectCandidate.score` 鏄患鍚堝垎锛屼緵涓嬫父鍙俊闂ㄤ娇鐢ㄣ€?
List<RectCandidate> selectTightPieceCandidates(
  List<RectCandidate> rs,
  Uint8List rgba,
  int w,
  int h, {
  double minPurity = 0.55,
  double minBandPurity = 0.50,
  int maxPerColor = 3,
  int maxTotal = 12,
}) {
  if (rs.isEmpty) return const [];
  final bodies = _buildColorBodies(rgba, w, h);
  final picks = <_TightPick>[];
  for (final r in rs) {
    if (r.edgeSupport < 0.35) continue;
    final m = _tightQuadMetrics(r, bodies, w, h);
    if (m == null) continue;
    if (m.fmax < 0.25 || m.recall < 0.55) continue;
    picks.add(_TightPick(
      r.copyWith(score: m.score),
      m.color,
      m.purity,
      m.score,
    ));
  }
  if (picks.isEmpty) return const [];
  picks.sort((a, b) => b.quality.compareTo(a.quality));

  final uniq = <_TightPick>[];
  for (final p in picks) {
    final dup = uniq.any(
      (u) => u.color == p.color && _quadIou(u.rect, p.rect) > 0.55,
    );
    if (!dup) uniq.add(p);
    if (uniq.length >= maxTotal) break;
  }
  if (uniq.isEmpty) return const [];
  if (uniq.length == 1) return [uniq.single.rect];

  // 閫?涓€瀵?锛氫笉閲嶅彔銆佷腑蹇冭窛涓庡昂瀵稿彲姣旓紙鍚岃壊鍙屽瓙涔熷彲閰嶅锛夈€?
  // 杩斿洖涓ら鑰屼笉鏄叏閮ㄥ€欓€夛紝閬垮厤涓嬫父瀵瑰悓涓€棰楁瀛愮殑灞€閮ㄦ閲嶅 OCR銆?
  final long = math.max(w, h).toDouble();
  final minDist = 0.07 * long, maxDist = 0.55 * long;
  _TightPick? bestA, bestB;
  var bestScore = double.negativeInfinity;
  for (var i = 0; i < uniq.length; i++) {
    for (var j = i + 1; j < uniq.length; j++) {
      final a = uniq[i], b = uniq[j];
      if (a.color == b.color &&
          (a.rect.cx - b.rect.cx).abs() < 1 &&
          (a.rect.cy - b.rect.cy).abs() < 1) {
        continue;
      }
      final iou = _quadIou(a.rect, b.rect);
      if (iou > 0.20) continue;
      final d = math.sqrt(
        math.pow(a.rect.cx - b.rect.cx, 2) +
            math.pow(a.rect.cy - b.rect.cy, 2),
      );
      if (d < minDist || d > maxDist) continue;
      final la = math.max(a.rect.sideA, a.rect.sideB);
      final lb = math.max(b.rect.sideA, b.rect.sideB);
      if ((math.log(la / math.max(1e-6, lb))).abs() > 0.35) continue;
      final s = a.quality + b.quality - 0.35 * iou;
      if (s > bestScore) {
        bestScore = s;
        bestA = a;
        bestB = b;
      }
    }
  }
  if (bestA == null || bestB == null) return [uniq.first.rect];
  return [bestA.rect, bestB.rect];
}

/// 浠庡€欓€夐噷閫変竴瀵癸細闈㈢Н鐩歌繎 + 涓績璺濅笉杩囪繙 + 涓嶉噸鍙狅紝鍙栧垎鏁板拰鏈€澶ц€呫€?
///
/// 闈㈢Н姣斾互涓ゅ€欓€夎嚜韬竟闀夸负灏哄害锛坄max(A,B)/min(A,B)`锛夛紝
/// 涓績璺濅互杈冨ぇ鑰呯殑瀵硅绾夸负灏哄害锛圼maxCenterDistFactor] 鍊嶏級锛?
/// **涓よ€呴兘涓庣粷瀵瑰儚绱犲昂瀵告棤鍏?* 鈥斺€?瀵瑰簲"妫嬪瓙灏哄鏃犺鑼?杩欎竴绾︽潫銆?
///
/// **榛樿闃堝€肩殑鍙栧€间緷鎹?*锛圱ask 8 璇婃柇锛氬 12 寮?rank 涓嶅悓鐨勫疄鎷嶇収鎸夌湡鍊煎璐︼級锛?
/// - `maxAreaRatio = 2.5`锛氭纭 `CAP5044` 瀹炴祴闈㈢Н姣?**2.03**锛屽師 2.0 浼氳鏉€锛堝樊 1.5%锛夈€?
/// - IoU 闂?**0.35**锛氭纭 `CAP3588` 瀹炴祴 IoU **0.212**锛屽師 0.2 浼氳鏉€鈥斺€斾袱棰?*鐩搁偦**妫嬪瓙
///   鐨勬娴嬫鏈氨浼氳嚜鐒堕噸鍙狅紝"閲嶅彔鐨勪笉绠椾袱棰?鐢?0.2 杩囦弗銆?
/// - `maxCenterDistFactor = 3.0` **淇濇寔涓嶅彉**锛氳瘖鏂樉绀鸿鏉′欢鍦?609 瀵归噷涓€娆￠兘娌¤Е鍙戙€?
(RectCandidate, RectCandidate)? bestPair(
  List<RectCandidate> rs, {
  double maxAreaRatio = 2.5,
  double maxCenterDistFactor = 3.0,
}) {
  (RectCandidate, RectCandidate)? best;
  var bestScore = -1.0;
  for (var i = 0; i < rs.length; i++) {
    for (var j = i + 1; j < rs.length; j++) {
      final a = rs[i], b = rs[j];
      final areaA = a.area, areaB = b.area;
      if (areaA <= 0 || areaB <= 0) {
        continue;
      }
      final ratio = math.max(areaA, areaB) / math.min(areaA, areaB);
      if (ratio > maxAreaRatio) {
        continue;
      }

      final dist = math.sqrt(
        math.pow(a.cx - b.cx, 2) + math.pow(a.cy - b.cy, 2),
      );
      final diagA = math.sqrt(a.sideA * a.sideA + a.sideB * a.sideB);
      final diagB = math.sqrt(b.sideA * b.sideA + b.sideB * b.sideB);
      if (dist > maxCenterDistFactor * math.max(diagA, diagB)) {
        continue;
      }

      if (_rectIou(a, b) > 0.35) {
        continue; // 閲嶅彔鐨勪笉绠椾袱棰楋紙0.35锛氬疄娴?0.212 鐨勭浉閭荤湡瀵逛笉璇ヨ鎷掞級
      }

      final s = a.score + b.score;
      if (s > bestScore) {
        bestScore = s;
        best = (a, b);
      }
    }
  }
  return best;
}

/// 鍏滃簳閫夊彇锛氭寜鍒嗘暟闄嶅簭锛岃椽蹇冨彇涓や袱浜掍笉閲嶅彔锛圛oU 鈮?[iouThreshold]锛夎€咃紝鑷冲 [max] 棰椼€?
///
/// 鐢ㄤ簬 [PieceLocator.locate] 鍦?[bestPair] 閫変笉鍑哄鏃剁殑杩斿洖銆?
/// 搴旂敤鍙渶瑕佷袱棰楋紝**缁濅笉鑳芥妸 `confirmed` 鍏ㄩ噺锛堝疄娴嬪彲杈?9 棰楋級鍚愮粰涓嬫父**鈥斺€旈偅蹇呯劧杩囨銆?
/// 鑻ヨ繛涓€棰楅兘鍙栦笉鍒帮紙`confirmed` 涓虹┖锛夎繑鍥?`[]`銆?
///
/// 娉ㄦ剰锛氳繖鏄?缁曞紑鍑犱綍闂?锛堥€変笉鍑烘椂涔熶笉瓒呭彂锛夛紝涓?鏀惧 [bestPair] 鍑犱綍闂?
/// 锛堣鐪熷鑳借閫変笂锛変簰琛ワ紝涓よ€呴兘瑕併€?
List<LocatedPiece> _topNonOverlapping(
  List<LocatedPiece> items, {
  int max = 2,
  double iouThreshold = 0.5,
}) {
  final sorted = [...items]
    ..sort((a, b) => b.rect.score.compareTo(a.rect.score));
  final kept = <LocatedPiece>[];
  for (final e in sorted) {
    if (kept.any((k) => _quadIou(k.rect, e.rect) > iouThreshold)) continue;
    kept.add(e);
    if (kept.length >= max) break;
  }
  return kept;
}

/// 涓€棰楄瀹氫綅骞剁‘璁や簡鍐涜鐨勬瀛愩€?
class LocatedPiece {
  final RectCandidate rect;
  final String rawText;
  final Rank rank;

  /// Wall-enclosed boundary. This is the region truth used by colour and OCR;
  /// [rect] is only a legacy selection/bbox carrier.
  final List<(double, double)>? polygon;

  /// True only for a piece verified by the locator. Downstream may direct-read
  /// colour and crop OCR straight from [polygon] only when this is true.
  final bool tightTrusted;
  const LocatedPiece({
    required this.rect,
    required this.rawText,
    required this.rank,
    this.polygon,
    this.tightTrusted = false,
  });
}

/// 宸ヤ綔鍒嗚鲸鐜囬暱杈癸紙鍍忕礌锛夈€傛墍鏈夊嚑浣曢槇鍊肩浉瀵瑰畠锛屾晠涓庢瀛愮粷瀵瑰昂瀵告棤鍏炽€?
///
/// 鍙栧€间緷鎹細`integration_test/experiments/probe_locator_test.dart` 鍦?51 寮犲疄鎷?
/// 涓婇亶鍘?`[0,480,640,720,960,1280,1600]` 鐨勫疄娴嬬粨鏋滐紙`pieces==2` 鐓х墖鏁?/ 51锛夛細
/// `0鈫?5, 480鈫?0, 640鈫?8, 720鈫?8, 960鈫?8, 1280鈫?7, 1600鈫?8`锛岄敊璇潎涓?0銆?
/// 480 妗ｆ渶楂橈紙50/51锛夛紝鏁呭彇涔嬨€?*涓嶅緱鍑洿瑙夋敼杩欎釜鍊笺€?*
const int kWorkingLongSide = 480;

/// 銆愪富璺緞銆戠敤"杈圭紭鍖哄煙 鈫?鐩镐技鐩搁偦鍖哄煙閰嶅 鈫?鍥涜竟褰?瀹氫綅妫嬪瓙銆?
/// 鎵句笉鍒颁竴瀵瑰彲鐢ㄦ瀛愭椂鐩存帴璺宠繃鏈紶锛堜笉鍐嶅洖閫€鏃ц矾寰勶級锛涜涓?`false` 鍒欐暣鏉?
/// 鍖哄煙鍥涜竟褰富璺緞鍏抽棴锛孾PieceLocator.locate] 涓嶅啀浜у嚭浠讳綍妫嬪瓙銆?
const bool kUseRegionQuads = true;

/// 鑹插潡鍑稿寘瀹為獙寮€鍏筹細缂栬瘧鏈熼粯璁ゅ叧闂紝涓荤嚎浠嶈蛋 [edgeRegions] 杈圭紭璺緞銆?
/// 閫氳繃 `--dart-define=USE_COLOR_BLOB_HULL=true` 鍚敤锛涙祴璇曞彲鏀?
/// [debugUseColorBlobHull] 鍗曠嫭楠岃瘉銆?
const bool kUseColorBlobHull = bool.fromEnvironment('USE_COLOR_BLOB_HULL');

/// 杩愯鏈熷彲鍙樺紑鍏筹紝鍒濆€煎彇鑷?[kUseColorBlobHull]銆?
bool debugUseColorBlobHull = kUseColorBlobHull;

/// Magenta NMS edge grid fitting (two adjacent cells sharing one seam).
const bool kUseEdgeGridFit =
    bool.fromEnvironment('USE_EDGE_GRID_FIT', defaultValue: true);
bool debugUseEdgeGridFit = kUseEdgeGridFit;

/// 鍝佺孩绾垮眬閮ㄨ繛閫氶摼鎷熷悎锛堟瘡鏉￠摼鐙珛 RANSAC 鍑鸿竟绾匡紝鍐嶇粍鍥涜竟褰級銆?
/// 榛樿寮€鍚紱璁?`USE_LOCAL_LINE_FIT=false` 鍙洖閫€鍒扮綉鏍?鏃ц竟缂樿矾寰勩€?
const bool kUseLocalLineFit =
    bool.fromEnvironment('USE_LOCAL_LINE_FIT', defaultValue: true);
bool debugUseLocalLineFit = kUseLocalLineFit;

class PieceLocator {
  PieceLocator({required OcrService ocr, required void Function(String) log})
    : _ocr = ocr,
      _log = log;

  final OcrService _ocr;
  final void Function(String) _log;

  /// 妫€娴嬫垚鍔熼棬锛氬畾浣嶇粨鏋滈噷鑷冲皯 2 涓彲淇＄揣鍥涜竟褰紝鎵嶇畻鐪熸"鐪嬪埌涓ら妫嬪瓙"銆?
  ///
  /// 涓績鍖哄彉鍖?>20% 鐨勯棬澶鏉撅紙澧欒/闃村奖/鎵嬮兘浼氳Е鍙戯級锛岀敓浜у湪寮€闂厜鐏墠
  /// 鐢ㄦ湰鍒ゆ嵁鎶婂叧锛岄伩鍏嶈瑙﹀彂涓庣┖璺戙€?
  static bool hasTwoTrustedPieces(List<LocatedPiece> pieces) =>
      pieces.where((p) => p.tightTrusted).length >= 2;

  /// 鍐涜鍒ゅ畾锛氫笌鐢熶骇鍚屽彛寰勶紙`ocr_processor.dart` 鐨?`blockRanks` 鏀堕泦锛夛紝
  /// 瑕嗙洊鍏ㄩ儴鍚堟硶鍐涜锛屼笉鍋氫换浣曠壒娈婂寲銆?
  ///
  /// 鐢熶骇鏄?*涓夐噸闂?*锛歚filterToKnownChars` 娓呮礂 鈫?`isValidTextForAnyRank`
  /// 锛堥暱搴?鈮?銆佸瓧灞炴煇鍐涜鏍囩锛夆啋 `fromText != unknown`銆備笁鑰呯己涓€涓嶅彲锛?
  /// 鍚﹀垯 `fromText` 鐨勫瓙涓插尮閰嶄細鎶?`'鍙镐护闀?` 杩欑被璺ㄥ瓙鍣０閿欒鏁戞垚 commander銆?
  static bool hasValidRank(String raw) {
    final cleaned = CharDeduction.filterToKnownChars(raw);
    if (cleaned.isEmpty) return false;
    if (!CharDeduction.isValidTextForAnyRank(cleaned)) return false;
    return RankMapping.fromText(cleaned) != Rank.unknown;
  }

  /// 瀹氫綅涓ら妫嬪瓙銆?
  ///
  /// **鍧愭爣绌洪棿锛堝叧閿級**锛氱嚎娈?鐭╁舰妫€娴嬪湪**缂╂斁鍚?*鐨勫伐浣滃垎杈ㄧ巼涓嬭繘琛岋紙蹇級锛?
  /// 浣?*杩斿洖鍊肩粺涓€鎹㈢畻鍥炲師鍥惧儚绱犲潗鏍?*銆傝繖鏍蜂笅娓哥殑 `processImageRegion`
  /// 涓?`processPhoto(imagePath: 鍘熷浘)` 濮嬬粓鍦ㄥ悓涓€涓潗鏍囩郴閲岋紝涓嶄細閿欎綅銆?
  ///
  /// [workingLongSide]锛氭墍鏈夊嚑浣曢槇鍊奸兘鐩稿瀹冿紝鏁呬笌妫嬪瓙缁濆灏哄鏃犲叧銆?
  /// 浼?`<= 0` 琛ㄧず"鐢ㄥ師鍥鹃暱杈?锛堜笉缂╂斁锛夈€?
  Future<List<LocatedPiece>> locate(
    String imagePath, {
    int workingLongSide = kWorkingLongSide,
  }) async {
    final file = File(imagePath);
    if (!await file.exists()) return [];

    late final int origW, origH;
    late int w, h;
    late final double back;
    late final Uint8List rgba;
    try {
      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame0 = await codec.getNextFrame();
      origW = frame0.image.width;
      origH = frame0.image.height;
      final origLong = origW > origH ? origW : origH;

      // 宸ヤ綔鍒嗚鲸鐜?
      final target = workingLongSide <= 0 ? origLong : workingLongSide;
      var frame = frame0;
      if (origLong != target) {
        final k = target / origLong;
        w = (origW * k).round();
        h = (origH * k).round();
        frame = await (await instantiateImageCodec(
          bytes,
          targetWidth: w,
          targetHeight: h,
        )).getNextFrame();
      } else {
        w = origW;
        h = origH;
      }
      // 宸ヤ綔鍧愭爣 -> 鍘熷浘鍧愭爣鐨勫€嶇巼锛堢敤浜庢妸缁撴灉鎹㈢畻鍥炲幓锛?
      back = origW / w;

      final bd = await frame.image.toByteData(format: ImageByteFormat.rawRgba);
      if (bd == null) {
        _log('PieceLocator: decode produced no pixels for $imagePath');
        return [];
      }
      rgba = bd.buffer.asUint8List();
    } catch (e) {
      _log('PieceLocator: decode failed for $imagePath: $e');
      return [];
    }

    // 銆愪富璺緞銆戣竟缂樺尯鍩熷洓杈瑰舰锛氬厛鑱氬嚭鍧楃姸鍖哄煙锛屽啀鎸戞渶鍍忓悓涓€棰楁瀛愮殑涓€瀵广€?
    if (kUseRegionQuads) {
      // 瀹為獙鍒嗘敮锛氳壊鍧楀嚫鍖呮渶灏忓鎺ョ煩褰紱榛樿鍏抽棴锛屼粛璧拌竟缂樺尯鍩熴€?
      // 浼樺厛鐢ㄥ凡楠岃瘉鐨勫鍍忕礌瀹氫綅鍣紙CAP51 51/51銆乺EAL18 18/18锛夈€?
      // WallPieceLocator 作主路径：设备端已验证恰好两枚（CAP51 51/51、
      // REAL18 18/18，且配对框经人工确认正确）。它给出 2 枚就直接采用，
      // 否则回落到下方 debug/边缘区域路径。
      final wallBoxes = WallPieceLocator.locate(rgba, w, h);
      final usedWallLocator = wallBoxes.length == 2;
      final List<RegionQuad> regions;
      if (usedWallLocator) {
        regions = [
          for (final bx in wallBoxes)
            RegionQuad(
              bx.rect,
              (bx.longSide * bx.shortSide).round(),
              bx.aspect,
              bx.rect.map((p) => p.$1.round()).reduce(math.min),
              bx.rect.map((p) => p.$2.round()).reduce(math.min),
              bx.rect.map((p) => p.$1.round()).reduce(math.max),
              bx.rect.map((p) => p.$2.round()).reduce(math.max),
            ),
        ];
      } else {
        regions = debugUseColorBlobHull
            ? colorBlobRegions(rgba, w, h)
                // 閰嶅鏂归潰绉敤 matchArea锛堝杈瑰舰/琛ュ叏闈㈢Н锛夛紝涓嶈兘鐢ㄨ繛閫氬煙鍍忕礌鏁般€?
                .map((b) => RegionQuad(b.minAreaRect, b.matchArea.round(),
                    b.aspect, b.minX, b.minY, b.maxX, b.maxY))
                .toList()
            : debugUseLocalLineFit
                ? _wallRegionsOrFallback(rgba, w, h)
                : debugUseEdgeGridFit
                    ? fitEdgeGridQuads(rgba, w, h)
                    : edgeRegions(rgba, w, h);
      }
      final polygonOf = <RegionQuad, List<(double, double)>>{};
      if (usedWallLocator) {
        // Wall-piece 矩形已是准确紧框，直接用作 OCR 裁切多边形，避免精修改歪。
        for (final r in regions) {
          polygonOf[r] = r.quad;
        }
      } else {
        final polygons = fitEdgePolygonsForSeeds(
          rgba,
          w,
          h,
          [for (final r in regions) r.quad],
        );
        for (var i = 0; i < regions.length && i < polygons.length; i++) {
          polygonOf[regions[i]] = polygons[i].points;
        }
      }
      // 鎸?RegionQuad 瀹炰緥缂撳瓨纭缁撴灉锛堝惈 null锛夛細閰嶅鏍￠獙涓庢渶缁堝彇鍊煎叡鐢?
      // 鍚屼竴娆?OCR锛岄伩鍏嶈儨鍑虹殑涓€瀵硅閲嶅璇嗗埆涓ら亶锛涗篃閬垮厤鍚屼竴鍖哄煙琚弽澶嶆壂鎻忋€?
      final confirmedCache = <RegionQuad, LocatedPiece?>{};
      Future<LocatedPiece?> confirm(RegionQuad r) async {
        if (confirmedCache.containsKey(r)) return confirmedCache[r];
        final p = await _confirmRect(
          imagePath,
          _rectFromQuad(r.quad),
          back,
          origW,
          origH,
          trusted: true,
          polygon: polygonOf[r],
        );
        confirmedCache[r] = p;
        return p;
      }

      // 閰嶅鏃跺厛鐢?OCR 缁撴灉鍋氭牎楠岋紝绛涙帀璇讳笉鍑哄啗琛旂殑鍖哄煙銆?
      if (usedWallLocator && regions.length == 2) {
        // WallPieceLocator 已给出恰好两枚且均已校验；直接各自 OCR 确认，
        // 避开 selectRegionPair 的 gap>=10 / 长宽差>0.4 等几何约束误杀有效对
        // （定位器允许平移配对 gap<=45，与此处阈值不一致）。
        final pa = await confirm(regions[0]);
        final pb = await confirm(regions[1]);
        if (pa != null && pb != null) {
          final top = _topNonOverlapping([pa, pb]);
          if (top.length >= 2) {
            _log('PieceLocator: wall-locator direct pair -> ${top.length}');
            return top;
          }
        }
      }
      final pair = await selectRegionPair(
        regions,
        (r) async => (await confirm(r))?.rawText,
        // 鑹插潡鍒嗘敮鐨勭幆褰㈠潡锛堝弽鍏夋媶闈級闈㈢Н宸彲鑳借緝澶э紝鏀惧閰嶅姣斻€?
        minAreaRatio: usedWallLocator
            ? 1 / 3
            : debugUseColorBlobHull
                ? 1 / 2.5
                : 1 / 1.3,
      );
      if (pair != null) {
        // 閰嶅鏍￠獙宸茬‘璁よ繖瀵瑰尯鍩熷彲璇伙紝鐩存帴澶嶇敤缂撳瓨閲岀殑 LocatedPiece銆?
        // selectRegionPair 鍙湪涓よ€?rawText 閮介潪绌烘椂杩斿洖锛屾晠缂撳瓨鍊煎繀鐒堕潪绌恒€?
        final confirmed = <LocatedPiece>[
          confirmedCache[pair.a]!,
          confirmedCache[pair.b]!,
        ];
        if (confirmed.length >= 2) {
          final top = _topNonOverlapping(confirmed);
          // locate 鐨勪袱棰楁瀛愬绾︼細涓嶈冻涓ら涓€寰嬭繑鍥炵┖锛屼氦鐢变笂娓稿喅瀹氭槸鍚﹂噸璇曘€?
          if (top.length < 2) {
            _log('PieceLocator: region-quad top insufficient '
                '(n=${top.length}), skip');
            return const [];
          }
          _log('PieceLocator: region-quad path -> ${top.length}');
          return top;
        }
        _log('PieceLocator: region-quad confirm insufficient '
            '(n=${confirmed.length}), skip');
      } else {
        _log('PieceLocator: region-quad no pair '
            '(regions=${regions.length}), skip');
      }
    }

    // 鍗曞紶鎵句笉鍒颁竴瀵瑰彲鐢ㄦ瀛愬垯璺宠繃寰€涓嬶紙<2 寮犳垚鍔熸墠鐢变笂灞傞噸璇曪級銆?
    return const [];
  }

  /// 瀵逛竴涓€欓€夋鍋?OCR 鍐涜纭锛屾垚鍔熻繑鍥?[LocatedPiece]锛屽け璐ヨ繑鍥?null銆?
  ///
  /// 澶氶噸璇曟锛氬熀纭€ 3 璇曟锛坰hrinkRatio 0/0.15/0.25锛夆€斺€旀瘡璇曟鐨勫€欓€夋枃鏈叏閮?
  /// 丢给按 confidence/收缩比加权的 [voteRankFromCandidates] 投票，[hasValidRank] 过滤噪音（与生产三重门一致）。
  /// 鑻ュ熀纭€ 3 璇曟涓€涓湁鏁堝啗琛旈兘娌¤鍑猴紙妫嬪瓙鏂囧瓧鍙兘澶ц搴﹀€炬枩锛屽疄娴嬫枩鎺?
  /// ~45掳锛夛紝杩藉姞鏃嬭浆璇曟锛堟妸瑁佸壀鏃嬪埌姘村钩鍐?OCR锛夛紱浠呭湪鍓?3 璇曟鍏ㄧ┖鏃惰Е鍙戯紝
  /// 姝ｅ父鍊欓€夐浂棰濆寮€閿€銆?
  ///
  Future<LocatedPiece?> _confirmRect(
    String imagePath,
    RectCandidate r,
    double back,
    int origW,
    int origH, {
    required bool trusted,
    List<(double, double)>? polygon,
  }) async {
    // OCR the wall polygon with everything outside it masked. A rotated piece's
    // bbox reaches into the adjacent piece, so ML Kit would merge two ranks.
    final poly = polygon == null
        ? null
        : [
            for (final p in polygon) Offset(p.$1 * back, p.$2 * back),
          ];
    final quad = poly ?? _quadScaled(r, back);
    final scan = _bboxOfQuad(quad, origW, origH);
    if (scan.width < 8 || scan.height < 8) return null;
    final rawTexts = <String>[];
    final allTexts = <String>[];
    final votes = <RankVote>[];
    // 每枚棋子 OCR 确认的时间预算：多边形内部已限 2s；这里再对后续
    // "收缩/旋转/四边形"兜底梯子封顶，避免读不出的帧把整轮拖到几十秒。
    final swPiece = Stopwatch()..start();
    const pieceBudgetMs = 3000;
    void collect(List<RecognizedText> out, double shrink) {
      for (final o in out) {
        final t = o.text.trim();
        if (t.isEmpty) continue;
        allTexts.add(t);
        if (hasValidRank(t)) {
          rawTexts.add(t);
          votes.add(
              RankVote(t, confidence: o.confidence, shrinkRatio: shrink));
        }
      }
    }

    // Only a trusted tight quad is the physical piece boundary, so only it may
    // be used directly as the rank crop. A bad/legacy box must not guide OCR.
    if (trusted) {
      if (poly != null) {
        for (final scale in const [360.0, 560.0]) {
          // 第一趟已吃掉大半预算时，不再跑第二趟(560)，把余量留给收缩/四边形梯子。
          if (swPiece.elapsedMilliseconds > pieceBudgetMs / 2) break;
          try {
            collect(await _ocr.processPolygonRegion(
              imagePath,
              poly,
              minShortSide: scale,
              fast: true,
            ), 0);
          } catch (_) {}
          if (rawTexts.isNotEmpty) break;
          if (swPiece.elapsedMilliseconds > pieceBudgetMs) break;
        }
        if (rawTexts.isEmpty && swPiece.elapsedMilliseconds <= pieceBudgetMs) {
          for (final sh in const [0.0, 0.15, 0.25]) {
            if (swPiece.elapsedMilliseconds > pieceBudgetMs) break;
            try {
              collect(await _ocr.processImageRegion(
                imagePath,
                scan,
                shrinkRatio: sh,
                rotations: const [90.0, 180.0, 270.0, 45.0, 135.0],
              ), sh);
          } catch (_) {}
          if (rawTexts.isNotEmpty) break;
          if (swPiece.elapsedMilliseconds > pieceBudgetMs) break;
        }
        }
      }
      // 多边形精确裁切读不到字时（如紧贴墙的窄边棋子、字贴边/反光），
      // 追加带外扩与多角度旋转的四边形裁切兜底，避免 WALL 紧框使 OCR 失败。
      if (poly == null ||
          (rawTexts.isEmpty && swPiece.elapsedMilliseconds <= pieceBudgetMs)) {
        final base = _expandQuad(quad, 1.04);
        // Oriented crop only. Try the exact quad, a small pad, and a higher
        // rectification scale. No axis-aligned fallback: a rotated piece's AABB
        // includes its neighbour and can assign the neighbour's rank.
        final attempts = <({List<Offset> q, double pad, double scale})>[
          (q: base, pad: 0.0, scale: 360),
          (q: base, pad: 0.05, scale: 360),
          (q: base, pad: 0.10, scale: 360),
          (q: quad, pad: 0.05, scale: 360),
          (q: quad, pad: 0.10, scale: 360),
          (q: quad, pad: 0.16, scale: 360),
          (q: base, pad: 0.10, scale: 560),
          (q: base, pad: 0.16, scale: 560),
        ];
        for (final a in attempts) {
          try {
            collect(await _ocr.processQuadRegion(
              imagePath,
              a.q,
              padRatio: a.pad,
              minShortSide: a.scale,
            ), 0);
          } catch (_) {}
          if (rawTexts.isNotEmpty) break;
        }
      }
    }
    if (!trusted && rawTexts.isEmpty) {
      final pad = 0.12 * math.max(r.sideA, r.sideB) * back;
      final legacy = Rect.fromLTRB(
        (scan.left - pad).clamp(0, origW.toDouble()),
        (scan.top - pad).clamp(0, origH.toDouble()),
        (scan.right + pad).clamp(0, origW.toDouble()),
        (scan.bottom + pad).clamp(0, origH.toDouble()),
      );
      for (final sh in const [0.0, 0.15, 0.25]) {
        List<RecognizedText> out;
        try {
          out =
              await _ocr.processImageRegion(imagePath, legacy, shrinkRatio: sh);
        } catch (_) {
          continue;
        }
        collect(out, sh);
      }
      if (rawTexts.isEmpty) {
        for (final angle in const [225.0, 45.0, 135.0, 90.0, 180.0, 270.0]) {
          List<RecognizedText> out;
          try {
            out = await _ocr.processImageRegion(
              imagePath,
              legacy,
              shrinkRatio: 0.15,
              rotations: [angle],
            );
          } catch (_) {
            continue;
          }
          collect(out, 0.15);
          if (rawTexts.isNotEmpty) break;
        }
      }
    }
    if (rawTexts.isEmpty && allTexts.isNotEmpty) {
      // Vertical ranks are often split by ML Kit into one character per line
      // ("鎺? + "闀?). Try every ordered pair and the full concatenation.
      for (var i = 0; i < allTexts.length; i++) {
        for (var j = 0; j < allTexts.length; j++) {
          if (i == j) continue;
          final joined = allTexts[i] + allTexts[j];
          if (hasValidRank(joined)) {
            rawTexts.add(joined);
            // 拼接候选无 ML Kit 置信度，用中性 conf=1/shrink=0（与旧计分等价）。
            votes.add(RankVote(joined));
          }
        }
      }
      final joinedAll = allTexts.join();
      if (hasValidRank(joinedAll)) {
        rawTexts.add(joinedAll);
        votes.add(RankVote(joinedAll));
      }
    }
    _log('confirm center=(${r.cx.toStringAsFixed(0)},'
        '${r.cy.toStringAsFixed(0)}) '
        'sides=${r.sideA.toStringAsFixed(0)}x${r.sideB.toStringAsFixed(0)} '
        'texts=$allTexts valid=$rawTexts');
    final rk = voteRankFromCandidates(votes);
    if (rk == Rank.unknown) return null;
    // 涓嶅湪杩欓噷閽冲埗杩斿洖鐭╁舰锛氶挸鍒跺彧搴斾綔鐢ㄤ簬"鏈瀛愰噰鏍?锛堝湪 analyzeColor
    // 鍐呭瑙掔偣鍋氾級锛屼笉鑳芥敼鍙樺畾浣嶆鐨勫師濮嬪嚑浣曗€斺€斿惁鍒欎竴棰楁帰鍑虹敾闈㈢殑妫嬪瓙鐨?
    // 閽冲埗浼氭敼鍔ㄥ畠鐩搁偦閭ｉ妫嬪瓙鐨勬帴缂?閭诲煙鍑犱綍锛屾妸閭诲眳缁撴灉涔熷甫缈伙紙瑙ｈ€︼級銆?
    return LocatedPiece(
      rect: _rectScaled(r, back),
      rawText: bestRawFromTexts(rawTexts, rk),
      rank: rk,
      polygon: polygon == null
          ? null
          : [
              for (final p in polygon) (p.$1 * back, p.$2 * back),
            ],
      tightTrusted: trusted,
    );
  }
}

/// 鎶婂€欓€夌殑鍖呭洿鐩掓寜 [k] 缂╂斁鍒扮洰鏍囧潗鏍囩┖闂淬€?
List<Offset> _quadScaled(RectCandidate r, double k) => [
  for (final c in r.corners()) Offset(c.$1 * k, c.$2 * k),
];

List<Offset> _expandQuad(List<Offset> quad, double scale) {
  var cx = 0.0, cy = 0.0;
  for (final p in quad) {
    cx += p.dx;
    cy += p.dy;
  }
  cx /= quad.length;
  cy /= quad.length;
  return [
    for (final p in quad)
      Offset(cx + (p.dx - cx) * scale, cy + (p.dy - cy) * scale),
  ];
}

Rect _bboxOfQuad(List<Offset> quad, int w, int h) {
  var x0 = double.infinity, y0 = double.infinity;
  var x1 = double.negativeInfinity, y1 = double.negativeInfinity;
  for (final p in quad) {
    if (p.dx < x0) x0 = p.dx;
    if (p.dx > x1) x1 = p.dx;
    if (p.dy < y0) y0 = p.dy;
    if (p.dy > y1) y1 = p.dy;
  }
  return Rect.fromLTRB(
    x0.clamp(0, w.toDouble()),
    y0.clamp(0, h.toDouble()),
    x1.clamp(0, w.toDouble()),
    y1.clamp(0, h.toDouble()),
  );
}

/// 鎶婂€欓€夛紙涓績/杈归暱/鏈濆悜锛夋寜 [k] 缂╂斁鍒扮洰鏍囧潗鏍囩┖闂淬€?
RectCandidate _rectScaled(RectCandidate r, double k) => RectCandidate(
  cx: r.cx * k,
  cy: r.cy * k,
  sideA: r.sideA * k,
  sideB: r.sideB * k,
  angleDeg: r.angleDeg,
  score: r.score,
  edgeSupport: r.edgeSupport,
);
