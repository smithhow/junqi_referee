import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/flip_detector.dart';
import 'package:sensors_plus/sensors_plus.dart';

void main() {
  AccelerometerEvent ev(double z) => AccelerometerEvent(0, 0, z, DateTime.now());

  void feed(FlipDetector d, double z, [int times = 1]) {
    for (var i = 0; i < times; i++) {
      d.debugFeedAccelerometer(ev(z));
    }
  }

  test('face-down needs 3 consecutive samples; tilted -5.5 re-arms', () {
    final d = FlipDetector();
    int picks = 0;
    d.onPickUp = () => picks++;

    feed(d, -9, 2);
    expect(d.isFaceDown, isFalse, reason: '2 samples not enough');
    feed(d, -9);
    expect(d.isFaceDown, isTrue);

    // pick up
    feed(d, 0, 3);
    expect(d.isFaceDown, isFalse);
    expect(picks, 1);

    // a tilted set-down (z=-5.5, above old -6 gate) must re-arm
    feed(d, -5.5, 3);
    expect(d.isFaceDown, isTrue, reason: 'relaxed re-arm threshold');
  });

  test('second flip within debounce window does not corrupt state', () {
    final d = FlipDetector();
    int picks = 0;
    d.onPickUp = () => picks++;

    feed(d, -9, 3);
    feed(d, 0, 3);
    expect(d.isFaceDown, isFalse);
    expect(picks, 1);

    // re-arm and flip again immediately (within 15s debounce)
    feed(d, -9, 3);
    expect(d.isFaceDown, isTrue);
    feed(d, 0, 3);
    expect(picks, 1, reason: 'debounced');
    expect(d.isFaceDown, isTrue,
        reason: 'debounced event must NOT clear face-down state');
  });

  test('hysteresis: small wobble does not reset pick-up count', () {
    final d = FlipDetector();
    int picks = 0;
    d.onPickUp = () => picks++;

    feed(d, -9, 3);
    // 3 pickup samples with a small wobble (-2.5, inside dead-band) in between
    feed(d, 0);
    feed(d, -2.5);
    feed(d, 0);
    feed(d, 0);
    expect(picks, 1, reason: 'dead-band sample should not reset the count');
    expect(d.isFaceDown, isFalse);
  });

  test('hysteresis: clearly face-down sample resets pick-up count', () {
    final d = FlipDetector();
    int picks = 0;
    d.onPickUp = () => picks++;

    feed(d, -9, 3);
    feed(d, 0);
    feed(d, -8); // clearly put back down
    feed(d, 0);
    feed(d, 0); // only 2 consecutive pickup samples after reset
    expect(picks, 0);
    expect(d.isFaceDown, isTrue);
  });
}
