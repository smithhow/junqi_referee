import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensors_plus/sensors_plus.dart';

/// 翻转感知器：通过加速度计监测手机倒扣/拿起状态。
///
/// 用途：
/// 1. 检测手机是否稳定倒扣（z < -6 持续 3 次 = 600ms），供 _startGame 等待翻转完毕再拍净空照
/// 2. 检测手机是否被拿起（z > -2 持续 3 次 = 600ms），触发 [onPickUp] 回调弹出对话框
///
/// 不依赖 BuildContext，UI 交互通过 [onPickUp] 回调委托给调用方。
class FlipDetector {
  StreamSubscription<AccelerometerEvent>? _subscription;

  /// 手机是否处于稳定倒扣状态（摄像头朝上）
  bool _isFaceDown = false;

  /// 公开只读状态
  bool get isFaceDown => _isFaceDown;

  int _faceDownCount = 0;
  int _pickingUpCount = 0;
  DateTime? _lastFlipTime;
  
  /// 倒扣稳定性检测：连续加速度变化小于阈值的计数
  int _stabilityCount = 0;
  /// 前一个加速度值，用于稳定性判断
  AccelerometerEvent? _prevAccel;
  /// 稳定性阈值（xyz变化总和）
  static const double _stabilityThreshold = 0.5;

  /// 检测到手机被拿起时调用（由 HomeScreen 注入，用于弹出对话框）
  VoidCallback? onPickUp;

  /// 是否处于活动状态
  bool _active = false;

  /// 日志：最近事件计数（用于文件日志，限制写入频率）
  int _logCount = 0;

  Future<void> _logEvent(String msg) async {
    if (++_logCount % 10 != 0) return;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/flip_log.txt');
      await f.writeAsString('${DateTime.now().toIso8601String()} $msg\n',
          mode: FileMode.append);
    } catch (_) {}
  }

  /// 启动加速度计监听。
  /// 每次调用前会取消旧订阅，重置计数器。
  void init() {
    dispose();
    _isFaceDown = false;
    _faceDownCount = 0;
    _pickingUpCount = 0;
    _stabilityCount = 0;
    _prevAccel = null;
    _lastFlipTime = null;
    _active = true;
    _logCount = 0;

    try {
      _subscription = accelerometerEventStream(
        samplingPeriod: const Duration(milliseconds: 200),
      ).listen(_handleEvent);
      debugPrint('FlipDetector: monitoring started');
      // ignore: unawaited_futures
      _logEvent('init: subscription created');
    } catch (e) {
      debugPrint('FlipDetector: init error (non-fatal): $e');
      // ignore: unawaited_futures
      _logEvent('init ERROR: $e');
    }
  }

  void _handleEvent(AccelerometerEvent event) {
    if (!_active) return;
    final z = event.z;
    // ignore: unawaited_futures
    _logEvent('event: z=$z faceDown=$_isFaceDown active=$_active');

    // 检测倒扣稳定性
    if (_prevAccel != null && _isFaceDown) {
      final delta = (event.x - _prevAccel!.x).abs() +
          (event.y - _prevAccel!.y).abs() +
          (event.z - _prevAccel!.z).abs();
      if (delta < _stabilityThreshold) {
        _stabilityCount++;
      } else {
        _stabilityCount = 0; // 重置稳定性计数
      }
    }
    _prevAccel = event;

    if (!_isFaceDown) {
      // ---- 检测倒扣：z < -6 持续 3 次 ----
      if (z < -6) {
        _faceDownCount++;
        if (_faceDownCount >= 3) {
          _isFaceDown = true;
          _faceDownCount = 0;
          debugPrint('FlipDetector: face-down confirmed (z=$z)');
        }
      } else {
        _faceDownCount = 0;
      }
      return;
    }

    // ============================================================
    // IMPORTANT: This is the "pick-up detection" (second flip) logic.
    // When phone is picked up (z > -2 for 3 consecutive samples),
    // it triggers onPickUp callback which asks "end war?" dialog.
    // The flow: each referee round auto-continues; ONLY picking up
    // the phone triggers the "end war?" prompt.
    // ANY modification to this section REQUIRES EXPLICIT USER APPROVAL.
    // ============================================================
    // ---- 已倒扣 → 检测拿起：z > -2 持续 3 次 ----
    // 注意：warEnded 标志由 HomeScreen 在 _onPickUpDetected 中同步更新
    // 防抖机制：在 onPickUp 触发后重置计数器，防止连续触发
    if (z > -2) {
      _pickingUpCount++;
      if (_pickingUpCount >= 3) {
        _pickingUpCount = 0;
        _isFaceDown = false;
        _stabilityCount = 0; // 重置稳定性计数

        final now = DateTime.now();
        if (_lastFlipTime != null &&
            now.difference(_lastFlipTime!).inSeconds < 15) {
          debugPrint('FlipDetector: debounced (last=$_lastFlipTime)');
          return;
        }
        _lastFlipTime = now;

        onPickUp?.call();
        
        // 重置计数器，防止连续触发
        _pickingUpCount = 0;
      }
    } else {
      _pickingUpCount = 0;
    }
  }

  /// 重置到初始状态，不清除回调。
  void reset() {
    _isFaceDown = false;
    _faceDownCount = 0;
    _pickingUpCount = 0;
    _stabilityCount = 0;
    _prevAccel = null;
    _lastFlipTime = null;
    // 注意：_active 不重置，保持监听状态
  }
  
  /// 检查倒扣是否稳定（用于净空照拍摄时机）
  bool get isStableFaceDown => _isFaceDown && _stabilityCount >= 3;

  /// 停止监听并释放资源
  void dispose() {
    _subscription?.cancel();
    _subscription = null;
    _active = false;
    debugPrint('FlipDetector: disposed');
  }
}
