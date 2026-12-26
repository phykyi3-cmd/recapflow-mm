import 'package:flutter_test/flutter_test.dart';
import 'package:recapflow_studio/main.dart';

void main() {
  testWidgets('RecapFlowApp boots', (WidgetTester tester) async {
    await tester.pumpWidget(const RecapFlowApp());
    expect(find.text('RecapFlow Studio'), findsOneWidget);
  });
}
