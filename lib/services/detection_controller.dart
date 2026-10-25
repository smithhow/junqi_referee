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

  /// 开始自动检测（先拍参考帧）
  void start() {
    if (warEnded) return;
    _stopped = false;
    _startTime = DateTime.now();
    detectionCount = 0;
    detector.clearReference();
    debugPrint('DetectionController: started');
    _takeReferenceFrame();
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
    try {
      try { await camera.turnOff(); } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 100));

      final imagePath = await camera.captureFrame();
      if (imagePath == null) {
        _scheduleNext(phase: 'retry_reference');
        return;
      }
      referenceFramePath = imagePath;
      onReferenceFrame?.call(imagePath);
      final ok = await detector.setReferenceFromPath(imagePath);
      if (ok) {
        await Future.delayed(const Duration(milliseconds: 400));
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
        debugPrint('DetectionController: OBJECT DETECTED');
        stop();
        _triggerCapture();
        return;
      } else if (result != null && detector.hasReference) {
        detectionCount++;
        if (detectionCount % 5 == 0) {
          debugPrint('DetectionController: clear (changed=${result.changedRatio.toStringAsFixed(3)})');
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
