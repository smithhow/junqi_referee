import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';

/// 探针：量定位器在 51 张实拍照上的表现（只报数，不判对错）。
///
/// 输出 LOC|photo|lines=..|rects=..|confirmed=..|pair=..|ranks=..
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('探针：定位器产出量', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final ocr = OcrService();
    for (final f in files) {
      final name = f.uri.pathSegments.last;
      try {
        final loc = PieceLocator(ocr: ocr, log: (_) {});
        for (final ls in [0, 480, 640, 720, 960, 1280, 1600]) {
          final res = await loc.locate(f.path, workingLongSide: ls);
          final ranks = res.map((e) => e.rank.label).join(',');
          // ignore: avoid_print
          print('LOC|$name|side=$ls|pieces=${res.length}|ranks=$ranks');
        }
      } catch (e) {
        // ignore: avoid_print
        print('LOC|$name|ERROR|$e');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 90)));
}
