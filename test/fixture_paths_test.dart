// test/fixture_paths_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'fixtures/fixture_paths.dart' as fp;

void main() {
  test('fixtures dir exists and has truth', () {
    final dir = fp.fixturesRecognitionDir();
    expect(dir, isNotEmpty);
    final cases = fp.loadRecognitionTruth(dir);
    expect(cases.length, greaterThanOrEqualTo(6));
    for (final c in cases) {
      expect(c.pieces.length, 2);
    }
  });
}
