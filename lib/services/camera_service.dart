import 'dart:async';
import 'dart:typed_data';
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
        ResolutionPreset.medium,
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
    if (_controller == null || !_controller!.value.isInitialized) {
      debugPrint('CameraService.captureFrame: not initialized');
      return null;
    }
    try {
      final xFile = await _controller!.takePicture();
      return xFile.path;
    } catch (e) {
      debugPrint('CameraService.captureFrame error: $e');
      return null;
    }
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
    if (_controller == null) {
      debugPrint('CameraService.takePicture: controller is null');
      return null;
    }
    if (!_controller!.value.isInitialized) {
      debugPrint('CameraService.takePicture: controller not initialized');
      return null;
    }
    try {
      debugPrint('CameraService.takePicture: starting...');
      final xFile = await _controller!.takePicture();
      debugPrint('CameraService.takePicture: got file ${xFile.path}');
      return xFile.path;
    } catch (e, stack) {
      debugPrint('CameraService.takePicture error: $e\n$stack');
      return null;
    }
  }

  /// Clean up resources
  Future<void> dispose() async {
    await _controller?.dispose();
    _controller = null;
    _initialized = false;
  }
}
