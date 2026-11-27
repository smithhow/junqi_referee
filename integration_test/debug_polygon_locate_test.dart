import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('debug polygon locate', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final names = [
      'CAP3699463380476713360.jpg',
      '20261102_144436_549_photo2.jpg',
      '20261102_144518_525_photo1.jpg',
    ];
    final ocr = OcrService();
    for (final name in names) {
      final f = File('${dir.path}/replay_in/$name');
      if (!f.existsSync()) continue;
      final loc = PieceLocator(
        ocr: ocr,
        log: (s) {
          // ignore: avoid_print
          print('LOC|$name|$s');
        },
      );
      final out = await loc.locate(f.path);
      // ignore: avoid_print
      print('LOC|$name|OUT n=${out.length} '
          '${out.map((p) => '${p.rank.name} poly=${p.polygon?.length}').join(",")}');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}
