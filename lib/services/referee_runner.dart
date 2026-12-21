import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import '../models/app_state.dart';
import '../models/battle_result.dart';
import '../models/debug_overlay.dart';
import '../models/recognized_piece.dart';
import '../services/camera_service.dart';
import '../services/center_detector.dart';
import '../services/color_detector.dart';
import '../services/detection_controller.dart';
import '../services/flip_detector.dart';
import '../services/history_service.dart';
import '../services/ocr_service.dart';
import '../services/ocr_processor.dart';
import '../services/piece_assembler.dart';
import '../services/piece_locator.dart';
import '../services/referee_service.dart';
import '../utils/image_sharpness.dart';
import '../services/tts_service.dart';

/// 裁判流程执行结果，告知调用方下一步动作。
enum RunnerAction { retry, restartDetection, showResult, abort }

class RefereeRunResult {
  final RunnerAction action;
  final BattleResult? result;
  final Duration? delay;
  final String? errorMessage;

  RefereeRunResult({
    required this.action,
    this.result,
    this.delay,
    this.errorMessage,
  });
}

/// 裁判流程执行器：封装拍照、OCR、装配、裁决、播报的完整流程。
///
/// 通过 callbacks 通知主界面更新状态，[call] 返回后调用方检查
/// [RefereeRunResult.action] 决定后续（重试、显示结果、重新检测等）。
///
/// UI 显示状态通过 public getter 暴露，home_screen 读取后在 build 中渲染。
class RefereeRunner {
  RefereeRunner({
    required this.camera,
    required this.centerDetector,
    required this.ocrService,
    required this.ocrProcessor,
    required this.colorDetector,
    required this.refereeService,
    required this.tts,
    required this.history,
    required this.flipDetector,
    required this.detectionController,
    required this.debugMode,
    required void Function(void Function() fn) setState,
    required void Function(String msg) log,
    required bool Function() isMounted,
    required Future<String> Function(BattleResult, {String? announcementBase})
    checkGameOver,
    required void Function() continuePlaying,
    required void Function(List<String>, List<DebugOverlay>) showDebugDialog,
  }) : _setState = setState,
       _log = log,
       _isMounted = isMounted,
       _checkGameOver = checkGameOver,
       _continuePlaying = continuePlaying,
       _showDebugDialog = showDebugDialog;

  final CameraService camera;
  final CenterDetector centerDetector;
  final OcrService ocrService;
  final OcrProcessor ocrProcessor;
  final ColorDetector colorDetector;
  final RefereeService refereeService;
  final TtsService tts;
  final HistoryService history;
  final FlipDetector flipDetector;
  final DetectionController detectionController;
  final bool debugMode;

  final void Function(void Function() fn) _setState;
  final void Function(String msg) _log;
  final bool Function() _isMounted;
  final Future<String> Function(BattleResult, {String? announcementBase})
  _checkGameOver;
  final void Function() _continuePlaying;
  final void Function(List<String>, List<DebugOverlay>) _showDebugDialog;

  /// 连续识别失败次数（用于抑制频繁 TTS 提示）
  int consecutiveFailures = 0;

  /// 本次识别拍摄/生成的调试照片路径
  List<String> debugPhotos = [];

  /// 所有历史照片（跨轮次累积）
  List<String> allDebugPhotos = [];

  /// 实机联调时保存每轮裁判的原始帧与定位器输出，便于离线诊断。
  /// 只做文件复制/写入，不参与任何识别或裁决逻辑。
  static bool debugSaveFrames = true;

  /// Step0"验证帧"开关。默认关闭以省时：该帧只用于日志/10cm 提示，不拦截
  /// 识别流程，却要多拍一张并跑一次 locate。需要排查时置 true 打开。
  static bool debugVerifyFrame = false;

  /// 清晰度门（拉普拉斯方差）：低于此值判为糊帧，丢弃重拍。
  /// 实测标定：清晰帧 ~80–88，明显糊帧 ~34，取 50 分界。
  static const double _sharpnessMin = 50.0;

  /// 本轮裁判的调试文件名前缀（每次 [call] 重新生成）。
  String _debugRunId = '';

  static String _timestampId(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}_'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}_'
        '${t.millisecond.toString().padLeft(3, '0')}';
  }

  /// 把一帧原始照片和 [located] 的定位结果（军衔 + 四角）落盘。
  ///
  /// 失败只打日志，绝不影响裁判流程。
  Future<void> _saveDebugFrame({
    required String imagePath,
    required String tag,
    required List<LocatedPiece> located,
  }) async {
    if (!debugSaveFrames) return;
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory(
        '${docs.path}${Platform.pathSeparator}debug_shortedge',
      );
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final runId = _debugRunId.isEmpty
          ? _timestampId(DateTime.now())
          : _debugRunId;
      final ext = imagePath.toLowerCase().endsWith('.png') ? '.png' : '.jpg';
      final base = '${runId}_$tag';
      final savedImage = File('${dir.path}${Platform.pathSeparator}$base$ext');
      final src = File(imagePath);
      if (await src.exists()) {
        await src.copy(savedImage.path);
      }
      final sb = StringBuffer()
        ..writeln('run: $runId')
        ..writeln('tag: $tag')
        ..writeln('source: $imagePath')
        ..writeln('saved: ${savedImage.path}')
        ..writeln('pieces: ${located.length}');
      for (var i = 0; i < located.length; i++) {
        final p = located[i];
        final corners = p.rect.corners();
        sb.writeln(
          'piece[$i]: rank=${p.rank.label} raw=${p.rawText} '
          'tightTrusted=${p.tightTrusted} '
          'score=${p.rect.score.toStringAsFixed(3)} '
          'center=(${p.rect.cx.toStringAsFixed(1)},'
          '${p.rect.cy.toStringAsFixed(1)}) '
          'sides=${p.rect.sideA.toStringAsFixed(1)}x'
          '${p.rect.sideB.toStringAsFixed(1)} '
          'angle=${p.rect.angleDeg.toStringAsFixed(1)}',
        );
        for (var j = 0; j < corners.length; j++) {
          sb.writeln(
            '  corner[$j]: (${corners[j].$1.toStringAsFixed(1)},'
            '${corners[j].$2.toStringAsFixed(1)})',
          );
        }
      }
      await File(
        '${dir.path}${Platform.pathSeparator}$base.txt',
      ).writeAsString(sb.toString());
    } catch (e, st) {
      debugPrint('debugSaveFrame failed for $tag: $e\n$st');
    }
  }

  /// 结构化棋子定位器（复用 OCR 服务；仅在定位器模式启用时使用）。
  late final PieceLocator _pieceLocator = PieceLocator(
    ocr: ocrService,
    log: _log,
  );

  /// 把定位结果转换为 [OcrProcessor.processPhoto] 期望的 OCR 块：
  /// `boundingBox` = 定向四边形的轴对齐包围盒，
  /// `cornerPoints` = 定向角点（顺序与 [RectCandidate.corners] 一致），
  /// `text` = 定位器读到的原文。
  RecognizedText _locatedPieceToBlock(LocatedPiece p) {
    final corners = p.polygon ?? p.rect.corners();
    var minX = corners.first.$1;
    var maxX = corners.first.$1;
    var minY = corners.first.$2;
    var maxY = corners.first.$2;
    for (final c in corners) {
      if (c.$1 < minX) minX = c.$1;
      if (c.$1 > maxX) maxX = c.$1;
      if (c.$2 < minY) minY = c.$2;
      if (c.$2 > maxY) maxY = c.$2;
    }
    return RecognizedText(
      text: p.rawText,
      boundingBox: Rect.fromLTRB(minX, minY, maxX, maxY),
      cornerPoints: corners.map((c) => Offset(c.$1, c.$2)).toList(),
      confidence: 1.0,
      tightTrusted: p.tightTrusted,
    );
  }

  /// 调试标注图层
  List<DebugOverlay> debugOverlays = [];

  /// 当前处理步骤描述（UI 展示用）
  String processingStep = '';

  /// 错误信息（UI 展示用）
  String? errorMessage;

  /// 最近一次裁决结果
  BattleResult? lastResult;

  /// 战争是否已结束
  bool warEnded = false;

  /// 当前应用状态
  AppState state = AppState.welcome;

  /// 执行完整裁判流程。
  ///
  /// 返回 [RefereeRunResult] 供调用方决定后续操作。
  /// 流程中的 UI 状态更新通过 [setState] 回调同步。
  Future<RefereeRunResult> call() async {
    if (state != AppState.ready || warEnded) {
      return RefereeRunResult(action: RunnerAction.abort);
    }
    detectionController.stop();
    _setState(() {
      state = AppState.capturing;
      errorMessage = null;
      processingStep = '';
    });

    debugPhotos.clear();
    debugOverlays.clear();
    if (debugSaveFrames) _debugRunId = _timestampId(DateTime.now());

    try {
      // Step 0: 验证检测（默认关闭省时：仅日志/10cm 提示、不拦截识别。
      // 需要排查时置 debugVerifyFrame=true。）
      if (debugVerifyFrame) {
      _setState(() => processingStep = '0. 验证检测');
      final verifyPath = await camera.captureFrame();
      if (verifyPath != null && centerDetector.hasReference) {
        final verifyResult = await centerDetector.detectFromPath(verifyPath);
        _log(
          'VerifyDetection: changedRatio=${verifyResult?.changedRatio ?? "null"} '
          'objectDetected=${verifyResult?.objectDetected}',
        );
        if (verifyResult != null && !verifyResult.objectDetected) {
          // 验证帧与净空照相似：可能只是环境/棋子偏暗，中心区变化不足。
          // 不再因此拦截并播报"10cm"（会误伤正常检测、导致久久不亮灯）；
          // 交给后续"开闪光 + 3 张 + 2 可信棋子"门禁兜底，不足会自动重试。
          _log('验证帧与净空照相似，继续开闪光识别（由 2 可信门禁兜底）');
        }

        // 更强门禁：必须由定位器框出 2 个可信紧四边形，才允许开闪光灯
        // 进入正式识别。中心区变化 >20% 太宽松（墙角/阴影/手都会触发），
        // 这里以"能定位到两颗可信棋子"为准，避免误触发与空跑。
        if (OcrProcessor.debugUsePieceLocator) {
          List<LocatedPiece> verifyLocated = const [];
          try {
            verifyLocated = await _pieceLocator.locate(verifyPath);
            final trusted = verifyLocated.where((p) => p.tightTrusted).length;
            _log(
              'VerifyLocator: trusted=$trusted located=${verifyLocated.length}',
            );
          } catch (e) {
            _log('VerifyLocator error: $e');
          }
          await _saveDebugFrame(
            imagePath: verifyPath,
            tag: 'verify',
            located: verifyLocated,
          );
          // 注意：此帧是**开闪光之前**的验证帧，光照不足、定位器常框不出 2 颗，
          // 因此这里**只记录、不阻塞**（避免在验证帧上死循环）。真正的
          // "框出 2 个可信四边形"判定放到开闪光后的识别阶段做（并有次数上限）。
          if (!PieceLocator.hasTwoTrustedPieces(verifyLocated)) {
            _log('VerifyLocator: 可信紧四边形不足 2（${verifyLocated.length}），先继续开闪光识别');
          }
        }
      }
      }

      // Step 1: 闪光灯
      _setState(() => processingStep = '1. 打开闪光灯');
      try {
        final ok = await camera.turnOn();
        if (warEnded) return RefereeRunResult(action: RunnerAction.abort);
        debugPrint('turnOn result: $ok');
      } catch (e, st) {
        debugPrint('turnOn exception: $e\n$st');
        _setState(() => errorMessage = '闪光灯失败: $e');
        _setState(() => state = AppState.ready);
        return RefereeRunResult(
          action: RunnerAction.abort,
          errorMessage: '闪光灯失败: $e',
        );
      }

      await Future.delayed(const Duration(milliseconds: 50));
      if (warEnded) return RefereeRunResult(action: RunnerAction.abort);
      debugPrint('Torch stabilized, starting OCR photos');

      // Step 2: 拍照
      _setState(() => processingStep = '2. 拍照中');
      debugPrint('=== Step 2: Taking OCR picture ===');

      List<RecognizedPiece> allPieces = [];
      int photosWithResults = 0;
      // 定位器模式下，必须至少有一帧框出 2 颗可信紧四边形才允许裁决；
      // 否则同一颗棋子会在多帧里被重复计入（allPieces 全是同一颗），
      // 配成"同军衔"而误判为平。非定位器模式不受影响。
      bool anyTwoTrusted = !OcrProcessor.debugUsePieceLocator;

      int imageWidth = 0;
      int imageHeight = 0;

      if (warEnded) return RefereeRunResult(action: RunnerAction.abort);

      // 每张照片独立配对的结果（3 张用于投票/确认；某张分割或 OCR 失败时由其它张补）。
      final photoAsms = <PieceAssemblyResult>[];

      final swCall = Stopwatch()..start();
      debugPrint('LIVE call: photo loop start');
      for (int photoIdx = 0; photoIdx < 6; photoIdx++) {
        if (warEnded) return RefereeRunResult(action: RunnerAction.abort);

        if (photoIdx == 0) {
          try {
            await camera.triggerFocus();
          } catch (_) {}
        }

        String? imagePath;
        final swShot = Stopwatch()..start();
        try {
          imagePath = await camera.takePicture();
          debugPrint('LIVE call: photo$photoIdx takePicture='
              '${swShot.elapsedMilliseconds}ms ($imagePath)');
        } catch (e) {
          debugPrint('takePicture error: $e');
        }

        if (imagePath == null) continue;

        // 清晰度门：拍完立刻测清晰度；糊帧删除、不保存、直接重拍（直到拍到清晰）。
        final sharp = await imageSharpness(imagePath);
        debugPrint('LIVE call: photo$photoIdx sharp=${sharp.toStringAsFixed(1)}');
        if (sharp < _sharpnessMin) {
          debugPrint('LIVE call: photo$photoIdx BLURRY -> discard & retake');
          try {
            await File(imagePath).delete();
          } catch (_) {}
          continue;
        }

        debugPhotos.add(imagePath);
        allDebugPhotos.add(imagePath);

        if (imageWidth == 0) {
          try {
            final file = File(imagePath);
            final bytes = await file.readAsBytes();
            final codec = await instantiateImageCodec(bytes);
            final frame = await codec.getNextFrame();
            imageWidth = frame.image.width;
            imageHeight = frame.image.height;
            debugPrint('Image size: $imageWidth x $imageHeight');
          } catch (_) {}
        }

        List<dynamic> ocrResults = [];
        if (OcrProcessor.debugUsePieceLocator) {
          // 生产定位器路径：直线/颜色边 → 紧四边形 → 直接取色 + 定向 OCR。
          // 定位器已给出每颗棋子的定向四边形与原文，无需整图 OCR 分块。
          List<LocatedPiece> located = const [];
          final swLoc = Stopwatch()..start();
          try {
            located = await _pieceLocator.locate(imagePath);
            ocrResults = located.map(_locatedPieceToBlock).toList();
            debugPrint('LIVE call: photo$photoIdx locate='
                '${swLoc.elapsedMilliseconds}ms pieces=${located.length} '
                'trusted=${located.where((p) => p.tightTrusted).length}');
            _log('Locator[$photoIdx]: found ${ocrResults.length} pieces');
          } catch (e) {
            debugPrint('Locator error: $e');
          }
          await _saveDebugFrame(
            imagePath: imagePath,
            tag: 'photo$photoIdx',
            located: located,
          );
          if (!PieceLocator.hasTwoTrustedPieces(located)) {
            _log(
              'Locator[$photoIdx]: 可信紧四边形不足 2'
              '（located=${located.length}），跳过本帧',
            );
            // D 共识放宽：已有一张有效装配、而本帧定位失败（场景在变差/遮挡/糊），
            // 不再白拍后续帧，直接用已有结果裁决（例：photo0 已识别连长+军旗，
            // photo1 失败即应据此出"全军覆没"，而非死等凑不齐的第二张一致）。
            if (photoAsms.isNotEmpty) {
              _log('Locator[$photoIdx]: 已有 ${photoAsms.length} 张有效装配且本帧失败 '
                  '-> 提前结束，用现有结果裁决');
              break;
            }
            continue;
          }
          anyTwoTrusted = true;
        } else {
          try {
            ocrResults = await ocrService.processImage(imagePath);
            _log('OCR[$photoIdx]: found ${ocrResults.length} blocks');
          } catch (e) {
            debugPrint('OCR error: $e');
          }
        }

        if (ocrResults.isNotEmpty) {
          final merged = OcrProcessor.debugUsePieceLocator
              ? ocrResults
              : ocrProcessor.mergeSpatial(ocrResults);
          final photoResult = await ocrProcessor.processPhoto(
            imagePath: imagePath,
            photoIdx: photoIdx,
            ocrResults: merged,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
          );
          allPieces.addAll(photoResult.pieces);
          // 逐张独立配对：一张照片里的两颗直接配，不跨照片合并（跨照片合并会把同一颗
          // 棋子在多张里的框误当成两颗同军衔棋子，截断时挤掉另一颗 → 判平）。
          if (photoResult.pieces.length >= 2) {
            final asm = await PieceAssembler.assemble(
              allPieces: photoResult.pieces,
              colorDetector: colorDetector,
              debugMode: debugMode,
              log: _log,
            );
            if (asm != null) photoAsms.add(asm);
          }
          debugOverlays.addAll(photoResult.overlays);
          for (final p in photoResult.debugPhotoPaths) {
            debugPhotos.add(p);
            allDebugPhotos.add(p);
          }
          photosWithResults++;
          debugPrint('LIVE call: photo$photoIdx complete total+'
              '${swCall.elapsedMilliseconds}ms');
        }
        // 自适应提前停：已拍≥2张且其中两张独立结论一致（顺序无关）→ 多数已定，
        // 不再拍第3张（干净场景提速；两张不一致才继续拍第3张做多数票）。
        if (photoAsms.length >= 2) {
          final cnt = <String, int>{};
          for (final a in photoAsms) {
            final k1 = '${a.piece1.rank.name}/${a.piece1.color.name}';
            final k2 = '${a.piece2.rank.name}/${a.piece2.color.name}';
            final k = (k1.compareTo(k2) <= 0) ? '$k1|$k2' : '$k2|$k1';
            cnt[k] = (cnt[k] ?? 0) + 1;
          }
          if (cnt.values.any((v) => v >= 2)) {
            _log('Photo consensus after ${photoAsms.length} shots -> stop early');
            break;
          }
        }
      }

      if (warEnded) return RefereeRunResult(action: RunnerAction.abort);

      // 整轮都没有一帧框出 2 颗可信棋子：不裁决（避免把同一颗配成"平"），
      // 直接重试并提示调整位置。
      if (!anyTwoTrusted) {
        consecutiveFailures++;
        _log('Locator: 所有帧均未定位到 2 颗可信棋子，放弃本轮');
        _setState(() => errorMessage = '未能定位到两颗棋子，自动重试...');
        _setState(() => state = AppState.ready);
        if (!warEnded) {
          return RefereeRunResult(
            action: RunnerAction.retry,
            delay: const Duration(seconds: 2),
          );
        }
        return RefereeRunResult(action: RunnerAction.abort);
      }

      _log(
        'Total pieces found: ${allPieces.length} from $photosWithResults photos',
      );

      for (final p in allPieces) {
        _log(
          '  - ${p.colorAnalysis.bgColor.label}底+${p.colorAnalysis.textColor}字 ${p.rank.label} (${p.text}) ${p.colorAnalysis.debugString}',
        );
      }

      if (allPieces.isEmpty) {
        consecutiveFailures++;
        _log('No pieces found (consecutive=$consecutiveFailures)');

        if (debugPhotos.isNotEmpty &&
            _isMounted() &&
            !flipDetector.isFaceDown) {
          _showDebugDialog(debugPhotos, debugOverlays);
        }

        _setState(() => errorMessage = '未能识别，自动重试...');
        _setState(() => state = AppState.ready);

        if (!warEnded) {
          return RefereeRunResult(
            action: RunnerAction.retry,
            delay: const Duration(seconds: 3),
          );
        }
        return RefereeRunResult(action: RunnerAction.abort);
      }

      // Step 3-4: 装配（逐张独立配对 → 多数投票确认）
      PieceAssemblyResult? assembly;
      if (photoAsms.isNotEmpty) {
        final counts = <String, int>{};
        final byKey = <String, PieceAssemblyResult>{};
        for (final a in photoAsms) {
          final k = '${a.piece1.rank.name}/${a.piece1.color.name}'
              '|${a.piece2.rank.name}/${a.piece2.color.name}';
          counts[k] = (counts[k] ?? 0) + 1;
          byKey.putIfAbsent(k, () => a);
        }
        var bestKey = byKey.keys.first;
        var bestN = 0;
        counts.forEach((k, v) {
          if (v > bestN) {
            bestN = v;
            bestKey = k;
          }
        });
        assembly = byKey[bestKey];
        _log(
          'Per-photo vote: '
          '${counts.entries.map((e) => '${e.key}=${e.value}').join(', ')}'
          ' => $bestKey',
        );
      }
      if (assembly != null) {
        consecutiveFailures = 0;
        for (final p in assembly.debugPhotoPaths) {
          debugPhotos.add(p);
          allDebugPhotos.add(p);
        }
        debugOverlays.addAll(assembly.overlays);

        _log('=== About to turn off flash ===');
        try {
          await camera.turnOff();
          debugPrint('Flash turned off successfully');
        } catch (e, st) {
          debugPrint('turnOff EXCEPTION: $e\n$st');
        }

        _setState(() {
          state = AppState.processing;
          processingStep = '4. 分析结果';
        });

        debugPrint('=== Step 4: Pieces assembled from multiple photos ===');

        _setState(() => processingStep = '5. 裁决胜负');
        debugPrint('LIVE call: reaching judge after '
            '${swCall.elapsedMilliseconds}ms (photosWithResults=$photosWithResults)');
        final result = refereeService.judge(assembly.piece1, assembly.piece2);

        _setState(() => processingStep = '8. 保存记录');
        // 对外记录/播报一律用阵营级口径（不泄露军衔）。
        // colorSource 仅用于复盘界面标记阵营色来源，不影响记录文本。
        final colorSource =
            result.attacker.bgColor == result.defender.bgColor &&
                result.attacker.textColor != result.defender.textColor
            ? 'text'
            : 'bg';
        await history.addRecord(result, colorSource: colorSource);
        if (warEnded) return RefereeRunResult(action: RunnerAction.abort);

        _setState(() => processingStep = '9. 语音播报');

        // 播报只用阵营级结果文本（如"红色方胜"/"同归于尽"/"蓝色方全军覆没"），
        // 不再播报军衔或识别到的具体棋子。若阵营色来自文字色，用"X字方"。
        final resultAnnouncement = await _checkGameOver(
          result,
          announcementBase:
              result.announcementWith(textSource: colorSource == 'text'),
        );
        if (warEnded) return RefereeRunResult(action: RunnerAction.abort);

        try {
          await tts.speak(resultAnnouncement);
        } catch (e, st) {
          debugPrint('TTS error: $e\n$st');
        }
        debugPrint('After TTS, showing result...');
        if (warEnded) return RefereeRunResult(action: RunnerAction.abort);

        if (!_isMounted()) return RefereeRunResult(action: RunnerAction.abort);
        _setState(() {
          lastResult = result;
          processingStep = '';
          // 军旗被拔只有确认二人游戏（warEnded）才进入 gameOver；
          // 多人/多阵营场景下仅播报"全军覆没"，继续下一轮。
          if (warEnded) {
            state = AppState.gameOver;
          } else {
            state = AppState.resultDisplay;
          }
        });

        // 结果展示后自动继续下一轮检测（否则当然继续）。
        // 军旗被拔不再自动结束战争（只播报"全军覆没"），
        // 是否结束由用户决定（拿起手机触发 _onPickUpDetected 询问）。
        // 只有 warEnded（被消灭/手动结束）才停止。
        if (!warEnded) {
          Future.delayed(const Duration(seconds: 1), () {
            if (_isMounted() && state == AppState.resultDisplay && !warEnded) {
              _continuePlaying();
            }
          });
        }

        return RefereeRunResult(
          action: RunnerAction.showResult,
          result: result,
        );
      } else {
        consecutiveFailures++;
        _log(
          '拼凑失败: assembly returned null from ${allPieces.length} total '
          '(consecutive=$consecutiveFailures)',
        );

        if (consecutiveFailures >= 3) {
          try {
            await tts.speak('请调整到镜头正上方10cm左右哟');
          } catch (_) {}
        }

        _setState(() => errorMessage = '未能识别双方，自动重试...');
        _setState(() => state = AppState.ready);

        if (!warEnded) {
          return RefereeRunResult(
            action: RunnerAction.retry,
            delay: const Duration(seconds: 2),
          );
        }
        return RefereeRunResult(action: RunnerAction.abort);
      }
    } catch (e, stack) {
      debugPrint('_callReferee error: $e\n$stack');
      if (!_isMounted()) return RefereeRunResult(action: RunnerAction.abort);
      final failedStep = processingStep.isNotEmpty
          ? '失败于: $processingStep'
          : '';
      _setState(() {
        errorMessage = '处理出错\n$failedStep\n$e';
        state = AppState.ready;
        processingStep = '';
      });
      return RefereeRunResult(action: RunnerAction.abort, errorMessage: '$e');
    } finally {
      try {
        await camera.turnOff();
      } catch (_) {}
    }
  }
}
