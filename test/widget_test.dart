import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/app.dart';

void main() {
  testWidgets('App loads welcome screen', (WidgetTester tester) async {
    await tester.pumpWidget(const JunQiApp());
    expect(find.text('军棋裁判'), findsOneWidget);
    expect(find.text('开始游戏'), findsNothing);
    expect(find.text('战争开始'), findsOneWidget);
  });
}
