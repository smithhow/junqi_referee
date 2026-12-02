// test/fixtures/fixture_paths.dart
import 'dart:io';

String fixturesRecognitionDir() =>
    File('test/fixtures/recognition/truth.csv').parent.path;

class FixtureCase {
  final String file;
  final List<(String, String, String)> pieces; // (rank,bg,text)
  FixtureCase(this.file, this.pieces);
}

List<FixtureCase> loadRecognitionTruth(String dir) {
  final f = File('$dir/truth.csv');
  if (!f.existsSync()) return const [];
  final out = <FixtureCase>[];
  for (final line in f.readAsLinesSync().skip(1)) {
    if (line.trim().isEmpty) continue;
    final c = line.split(',');
    if (c.length < 7) continue;
    out.add(FixtureCase(c[0].trim(), [
      (c[1].trim(), c[2].trim(), c[3].trim()),
      (c[4].trim(), c[5].trim(), c[6].trim()),
    ]));
  }
  return out;
}
