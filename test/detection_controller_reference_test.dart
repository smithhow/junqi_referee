import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/camera_service.dart';
import 'package:junqi_referee/services/center_detector.dart';
import 'package:junqi_referee/services/detection_controller.dart';
import 'package:junqi_referee/services/tts_service.dart';
import 'package:junqi_referee/utils/constants.dart';

class FakeCamera implements CameraService {
  int captures = 0;

  @override
  Future<bool> init() async => true;

  @override
  Future<String?> captureFrame() async {
    captures++;
    return 'frame_$captures.jpg';
  }

  @override
  Future<bool> turnOn() async => true;

  @override
  Future<bool> turnOff() async => true;

  @override
  Future<String?> takePicture() async => 'photo.jpg';

  @override
  Future<bool> setAutoFocus() async => true;

  @override
  Future<bool> triggerFocus() async => true;

  @override
  Future<void> lockExposure({double offset = -0.7}) async {}

  @override
  Future<void> setExposureOffset(double offset) async {}

  @override
  Future<void> unlockExposure() async {}

  @override
  Future<void> dispose() async {}

  @override
  CameraController? get controller => null;

  @override
  bool get isInitialized => true;

  @override
  bool get isReady => true;
}

class FakeCenterDetector extends CenterDetector {
  bool _has = false;
  int setRefCalls = 0;
  int detectCalls = 0;
  List<bool> detections = const [];

  @override
  bool get hasReference => _has;

  @override
  void clearReference() {
    _has = false;
  }

  @override
  Future<bool> setReferenceFromPath(String imagePath) async {
    setRefCalls++;
    _has = true;
    return true;
  }

  @override
  Future<CenterDetection?> detectFromPath(String imagePath) async {
    final i = detectCalls < detections.length ? detectCalls : detections.length - 1;
    final detected = detections.isEmpty ? false : detections[i];
    detectCalls++;
    return CenterDetection(
      objectDetected: detected,
      changedRatio: detected ? 0.5 : 0.0,
      avgChange: 0,
      centerAvgBrightness: 100,
      overallAvgBrightness: 100,
      centerDarkRatio: detected ? 0.5 : 0.0,
    );
  }
}

class FakeTts extends TtsService {
  final List<String> spoken = [];

  @override
  Future<void> speak(String text) async {
    spoken.add(text);
  }
}

void main() {
  test('新会话拍一次净空参考帧', () async {
    final cam = FakeCamera();
    final det = FakeCenterDetector();
    final tts = FakeTts();
    final c = DetectionController(camera: cam, detector: det, tts: tts);
    addTearDown(c.stop);

    c.start();
    await Future.delayed(const Duration(milliseconds: 250));

    expect(det.setRefCalls, 1);
    expect(cam.captures, 1);
  });

  test('续局复用参考帧，不重新 setReference', () async {
    final cam = FakeCamera();
    final det = FakeCenterDetector();
    final tts = FakeTts();
    final c = DetectionController(camera: cam, detector: det, tts: tts);
    addTearDown(c.stop);
    await det.setReferenceFromPath('reference.jpg');
    det.setRefCalls = 0;
    det.detections = const [false];

    c.start(takeReference: false);
    await Future.delayed(const Duration(milliseconds: 250));

    expect(det.setRefCalls, 0);
    expect(tts.spoken, contains(AppConstants.ttsCharge));
    expect(cam.captures, greaterThanOrEqualTo(1));
  });

  test('续局等待上一轮棋子离开画面后再开始检测', () async {
    final cam = FakeCamera();
    final det = FakeCenterDetector();
    final tts = FakeTts();
    final c = DetectionController(camera: cam, detector: det, tts: tts);
    addTearDown(c.stop);
    await det.setReferenceFromPath('reference.jpg');
    det.setRefCalls = 0;
    det.detections = const [true, true, false];

    c.start(takeReference: false);
    await Future.delayed(const Duration(milliseconds: 900));

    expect(det.setRefCalls, 0);
    expect(det.detectCalls, greaterThanOrEqualTo(3));
  });

  test('参考帧拍到棋子时重拍，直到净空才采用', () async {
    final cam = FakeCamera();
    final det = FakeCenterDetector();
    final tts = FakeTts();
    var checks = 0;
    final c = DetectionController(
      camera: cam,
      detector: det,
      tts: tts,
      isReferenceEmpty: (path) async {
        checks++;
        return checks >= 2;
      },
    );
    addTearDown(c.stop);

    c.start();
    await Future.delayed(const Duration(milliseconds: 900));

    expect(checks, 2);
    expect(cam.captures, 2);
    expect(det.setRefCalls, 1);
  });

  test('没有参考帧时，续局回退为重拍一次', () async {
    final cam = FakeCamera();
    final det = FakeCenterDetector();
    final tts = FakeTts();
    final c = DetectionController(camera: cam, detector: det, tts: tts);
    addTearDown(c.stop);

    c.start(takeReference: false);
    await Future.delayed(const Duration(milliseconds: 250));

    expect(det.setRefCalls, 1);
    expect(cam.captures, 1);
  });
}
