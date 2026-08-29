import 'dart:async';
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

/// Singleton service for managing the rear camera
/// The phone sits face-down on the table, rear camera pointing up.
class CameraService {
  CameraService._();

  static final CameraService _instance = CameraService._();
  static CameraService get instance => _instance;

  CameraController? _controller;
  List<CameraDescription>? _cameras;
  bool _initialized = false;

  CameraController? get controller => _controller;
  bool get isInitialized => _initialized;

  /// Initialize the rear camera
  Future<bool> init() async {
    if (_initialized) return true;

    // Request camera permission
    final status = await Permission.camera.request();
    if (!status.isGranted) return false;

    try {
      _cameras = await availableCameras();
      final rearCamera = _cameras!.firstWhere(
        (cam) => cam.lensDirection == CameraLensDirection.back,
        orElse: () => _cameras!.first,
      );

      _controller = CameraController(
        rearCamera,
        ResolutionPreset.low, // 较低分辨率，对焦更灵活，适合近距离
        enableAudio: false,
      );

      await _controller!.initialize();
      _initialized = true;
      return true;
    } catch (e) {
      debugPrint('CameraService.init error: $e');
      return false;
    }
  }

  /// Capture a frame for detection
  /// Returns the image file path or null on failure
  Future<String?> captureFrame() async {
    return _takePictureWithRetry('captureFrame');
  }

  /// Check if camera is ready for capture
  bool get isReady => _initialized && _controller != null && _controller!.value.isInitialized;

  /// Turn flashlight on
  Future<bool> turnOn() async {
    if (_controller == null || !_controller!.value.isInitialized) {
      debugPrint('CameraService.turnOn: controller not ready');
      return false;
    }
    try {
      await _controller!.setFlashMode(FlashMode.torch);
      debugPrint('CameraService.turnOn: success');
      return true;
    } catch (e, stack) {
      debugPrint('CameraService.turnOn error: $e\n$stack');
      return false;
    }
  }

  /// Turn flashlight off
  Future<bool> turnOff() async {
    if (_controller == null || !_controller!.value.isInitialized) {
      return false;
    }
    try {
      await _controller!.setFlashMode(FlashMode.off);
      return true;
    } catch (e, stack) {
      debugPrint('CameraService.turnOff error: $e\n$stack');
      return false;
    }
  }

  /// Take a picture and return the file path
  Future<String?> takePicture() async {
    return _takePictureWithRetry('takePicture');
  }

  /// 内部：带指数退避重试的 takePicture，解决部分设备（Oppo 等）
  /// 在连续 takePicture 调用时返回 "Previous capture has not returned yet" 的问题。
  Future<String?> _takePictureWithRetry(String tag) async {
    if (_controller == null) {
      debugPrint('CameraService.$tag: controller is null');
      return null;
    }
    if (!_controller!.value.isInitialized) {
      debugPrint('CameraService.$tag: controller not initialized');
      return null;
    }
    const delays = [Duration.zero, Duration(milliseconds: 500), Duration(milliseconds: 1500)];
    for (int i = 0; i < delays.length; i++) {
      if (i > 0) await Future.delayed(delays[i]);
      try {
        debugPrint('CameraService.$tag: attempt ${i + 1}...');
        final xFile = await _controller!.takePicture();
        debugPrint('CameraService.$tag: got file ${xFile.path}');
        return xFile.path;
      } catch (e) {
        debugPrint('CameraService.$tag attempt ${i + 1} error: $e');
      }
    }
    return null;
  }

  /// Set focus mode to auto (if supported by device)
  Future<bool> setAutoFocus() async {
    if (_controller == null || !_controller!.value.isInitialized) return false;
    try {
      // Check if setFocusMode is available
      if (_controller!.value.focusMode == FocusMode.auto) {
        debugPrint('CameraService: focus already in auto mode');
        return true;
      }
      // This might not be available on all devices
      debugPrint('CameraService: focus mode not changeable on this device');
      return false;
    } catch (e) {
      debugPrint('CameraService.setAutoFocus error: $e');
      return false;
    }
  }

  /// Trigger auto focus (no-op for this camera version)
  Future<bool> triggerFocus() async {
    // setFocusPointAndMeteringPoint not available in camera 0.11.4
    // Just log and continue
    debugPrint('CameraService: triggerFocus not supported, skipping');
    return true;
  }

  /// 锁定曝光并设置曝光补偿。
  ///
  /// [offset] 曝光补偿值，范围由设备决定（通常 -2.0 ~ +2.0）。
  ///   负值压暗画面，减小桌面反射影响；推荐 -0.7 ~ -1.0。
  ///
  /// 调用时机：闪光灯开启且画面稳定后。锁定后后续所有 takePicture()
  /// 使用同一曝光参数，不受桌面亮度变化干扰。
  Future<void> lockExposure({double offset = -0.7}) async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    try {
      await _controller!.setExposureMode(ExposureMode.locked);
      await _controller!.setExposureOffset(offset);
      debugPrint('CameraService: exposure locked at offset=$offset');
    } catch (e) {
      debugPrint('CameraService.lockExposure error (non-fatal): $e');
    }
  }

  /// 在曝光锁定状态下，调整曝光补偿值。
  /// 不同照片用不同 offset 进行包围曝光，让合并逻辑自动选最优结果。
  Future<void> setExposureOffset(double offset) async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    try {
      await _controller!.setExposureOffset(offset);
      debugPrint('CameraService: exposure offset changed to $offset');
    } catch (e) {
      debugPrint('CameraService.setExposureOffset error (non-fatal): $e');
    }
  }

  /// 恢复自动曝光。
  Future<void> unlockExposure() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    try {
      await _controller!.setExposureMode(ExposureMode.auto);
      await _controller!.setExposureOffset(0.0);
      debugPrint('CameraService: exposure unlocked');
    } catch (e) {
      debugPrint('CameraService.unlockExposure error (non-fatal): $e');
    }
  }

  /// Clean up resources
  Future<void> dispose() async {
    await _controller?.dispose();
    _controller = null;
    _initialized = false;
  }
}
