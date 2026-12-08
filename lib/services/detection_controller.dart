import 'dart:async';
import 'package:flutter/foundation.dart';
import '../services/camera_service.dart';
import '../services/center_detector.dart';
import '../services/tts_service.dart';
import '../utils/constants.dart';

/// 自动检测控制器：管理参考帧拍摄、检测帧捕获、触发拍照流程。
///
/// 职责：
/// 1. 拍净空照（参考帧）
/// 2. 循环拍检测帧并与参考帧对比
/// 3. 检测到变化时触发回调 [onCapture]
///
/// UI 显示状态通过 public getter 暴露，home_screen 读取后在 build 中渲染。
/// 状态刷新通过 [onRefresh] 回调通知 home_screen 调用 setState。
class DetectionController {
  DetectionController({
    required this.camera,
    required this.detector,
    required this.tts,
    this.onCapture,
    this.onRefresh,
    this.onReferenceFrame,
    this.isReferenceEmpty,
  });

  final CameraService camera;
  final CenterDetector detector;
  final TtsService tts;

  /// 检测到棋子时触发（home_screen 应在此回调中调用 _callReferee）
  final Future<void> Function()? onCapture;

  /// 要求 home_screen 刷新 UI（setState）
  final void Function()? onRefresh;

  /// 参考帧拍完后通知 home_screen（用于 _allDebugPhotos 管理）
  final void Function(String path)? onReferenceFrame;

  /// 参考帧是否为净空（无棋子）。为 null 时跳过校验（兼容旧调用）。
  ///
  /// 参考帧必须是“倒扣后、放棋子前”的净空照；若校验失败，会重拍，
  /// 避免把棋子拍进参考帧后每轮都看不见静止棋子。
  final Future<bool> Function(String path)? isReferenceEmpty;

  // ===== 战争结束标记（由 home_screen 设置） =====
  bool warEnded = false;

  // ===== UI 显示状态（由 home_screen 读取） =====
  int detectionCount = 0;
  String? lastDetectionFrame;
  String? referenceFramePath;
  double? lastDarkPixelRatio;
  double? lastChangeAmount;
  String? detectionTiming;

  // ===== 内部状态 =====
  Timer? _timer;
  DateTime? _startTime;
  bool _capturing = false;
  bool _cooldown = false;
  bool _stopped = false;

  bool get isCapturing => _capturing;
  bool get inCooldown => _cooldown;

  /// 开始自动检测。
  ///
  /// [takeReference] = true：新倒扣会话，拍一张净空参考帧；
  /// [takeReference] = false：同一倒扣姿势下的续局，复用已有净空参考帧。
  /// 只有参考帧不存在时才回退到重拍。
  void start({bool takeReference = true}) {
    if (warEnded) return;
    _stopped = false;
    _startTime = DateTime.now();
    detectionCount = 0;
    if (takeReference || !detector.hasReference) {
      detector.clearReference();
      debugPrint('DetectionController: started (new reference)');
      _takeReferenceFrame();
      return;
    }
    debugPrint('DetectionController: resumed (reuse reference)');
    _resumeWithReference();
  }

  /// 续局复用净空参考帧。
  ///
  /// 先播报提示，再等画面回到净空（上一轮棋子被拿开），避免刚续局就把
  /// 上一轮残留棋子当成新目标立刻误触发。最多等约 4 秒；超时则照常开始。
  Future<void> _resumeWithReference() async {
    try {
      await tts.speak(AppConstants.ttsCharge);
    } catch (_) {}
    if (warEnded) return;
    var emptied = false;
    for (var i = 0; i < 8; i++) {
      final imagePath = await camera.captureFrame();
      if (imagePath == null) break;
      lastDetectionFrame = imagePath;
      final result = await detector.detectFromPath(imagePath);
      onRefresh?.call();
      if (result != null && !result.objectDetected) {
        emptied = true;
        break;
      }
      await Future.delayed(const Duration(milliseconds: 300));
      if (warEnded) return;
    }
    if (warEnded) return;
    if (!emptied) {
      debugPrint('DetectionController: resume empty-scene wait timeout');
    }
    _scheduleNext();
  }

  /// 停止检测循环
  void stop() {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    debugPrint('DetectionController: stopped');
  }

  /// 清除冷却状态（触发 2s 后调用）
  void clearCooldown() {
    _cooldown = false;
  }

  /// 复位显示状态（新战争开始时）
  void reset() {
    detectionCount = 0;
    lastDetectionFrame = null;
    referenceFramePath = null;
    lastDarkPixelRatio = null;
    lastChangeAmount = null;
    detectionTiming = null;
    _startTime = null;
  }

  void dispose() {
    stop();
  }

  // ==================== 内部 ====================

  Future<void> _takeReferenceFrame() async {
    final swRef = Stopwatch()..start();
    debugPrint('LIVE ref: start');
    try {
      try { await camera.turnOff(); } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 100));

      String? imagePath;
      String? lastImage;
      var accepted = false;
      // 净空校验最多试 2 帧：桌面纹理常被几何误判为"有子"，重试多了纯属拖时
      // （旧版试 5 帧 ≈6.5s）。试不到就用最后一帧（本就是空桌），不阻塞。
      for (var attempt = 0; attempt < 2; attempt++) {
        final swCap = Stopwatch()..start();
        final captured = await camera.captureFrame();
        final capMs = swCap.elapsedMilliseconds;
        if (captured == null) {
          debugPrint('LIVE ref: attempt ${attempt + 1} captureFrame=NULL '
              'cap=${capMs}ms total+${swRef.elapsedMilliseconds}ms');
          break;
        }
        lastImage = captured;
        final swEmp = Stopwatch()..start();
        final empty = isReferenceEmpty == null
            ? true
            : await isReferenceEmpty!(captured);
        debugPrint('LIVE ref: attempt ${attempt + 1} cap=${capMs}ms '
            'emptyCheck=${swEmp.elapsedMilliseconds}ms empty=$empty '
            'total+${swRef.elapsedMilliseconds}ms');
        if (empty) {
          imagePath = captured;
          accepted = true;
          break;
        }
        await Future.delayed(const Duration(milliseconds: 300));
        if (warEnded) return;
      }
      // 校验器连续失败时退回最后一帧，避免永久卡在拍参考帧；至少保证可继续使用。
      imagePath ??= lastImage;
      if (imagePath == null) {
        _scheduleNext(phase: 'retry_reference');
        return;
      }
      if (!accepted) {
        debugPrint('DetectionController: reference still not empty, '
            'using last frame');
      }
      referenceFramePath = imagePath;
      onReferenceFrame?.call(imagePath);
      final swSet = Stopwatch()..start();
      final ok = await detector.setReferenceFromPath(imagePath);
      debugPrint('LIVE ref: setReference ok=$ok '
          'setMs=${swSet.elapsedMilliseconds} total+${swRef.elapsedMilliseconds}ms');
      if (ok) {
        await Future.delayed(const Duration(milliseconds: 400));
        debugPrint('LIVE ref: ttsCharge @+${swRef.elapsedMilliseconds}ms');
        await tts.speak(AppConstants.ttsCharge);
      }
    } catch (e, st) {
      debugPrint('DetectionController: reference error: $e\n$st');
    } finally {
      _scheduleNext();
    }
  }

  void _scheduleNext({String phase = 'detect'}) {
    if (_stopped) return;
    if (warEnded) {
      if (phase == 'retry_reference') {
        _timer = Timer(const Duration(milliseconds: 500), _takeReferenceFrame);
      }
      return;
    }
    _timer = Timer(const Duration(milliseconds: 150), _processFrame);
  }

  Future<void> _processFrame() async {
    try {
      final imagePath = await camera.captureFrame();
      if (imagePath == null) {
        _scheduleNext();
        return;
      }

      lastDetectionFrame = imagePath;
      final result = await detector.detectFromPath(imagePath);

      if (result != null) {
        lastDarkPixelRatio = result.changedRatio;
        lastChangeAmount = result.overallAvgBrightness / 255.0;
      }

      onRefresh?.call();

      if (result != null && result.objectDetected) {
        debugPrint('LIVE detect: OBJECT DETECTED after $detectionCount polls '
            'changed=${result.changedRatio.toStringAsFixed(3)}');
        stop();
        _triggerCapture();
        return;
      } else if (result != null && detector.hasReference) {
        detectionCount++;
        if (detectionCount == 1 || detectionCount % 5 == 0) {
          debugPrint('LIVE detect: poll=$detectionCount '
              'changed=${result.changedRatio.toStringAsFixed(3)} '
              'dark=${result.centerDarkRatio.toStringAsFixed(3)}');
        }
      }
    } catch (e, st) {
      debugPrint('DetectionController: frame error: $e\n$st');
    } finally {
      if (!warEnded && !_capturing) _scheduleNext();
    }
  }

  Future<void> _triggerCapture() async {
    if (warEnded) return;
    if (_capturing || _cooldown) {
      debugPrint('DetectionController: trigger blocked');
      return;
    }
    _capturing = true;
    _cooldown = true;

    if (_startTime != null) {
      final duration = DateTime.now().difference(_startTime!);
      detectionTiming = '${duration.inSeconds}秒${duration.inMilliseconds % 1000}毫秒';
      // 注意：中心区变化只是"触发一次尝试"，不代表识别成功（光照/手/手机微动都
      // 可能误触发）。真正的成功由定位器确认 2 颗可信棋子 + 装配决定，所以这里
      // 不再播报"检测成功"，避免"什么都没经过却报成功"。
      debugPrint('DetectionController: capture triggered in $detectionTiming');
    }

    Future.delayed(const Duration(seconds: 2), () {
      if (!warEnded) _cooldown = false;
    });

    try {
      await onCapture?.call();
    } finally {
      _capturing = false;
    }
  }
}
