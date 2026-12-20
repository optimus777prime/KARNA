import 'package:flutter_test/flutter_test.dart';
import 'package:karna_live_captions/main.dart';

void main() {
  testWidgets('Renders core live caption controls and languages',
      (WidgetTester tester) async {
    await tester.pumpWidget(const KarnaLiveCaptionsApp());

    expect(find.text('READY'), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
    expect(find.text('ಕನ್ನಡ'), findsOneWidget);
    expect(find.text('తెలుగు'), findsOneWidget);
    expect(find.text('Auto-start on phone calls'), findsOneWidget);
    expect(find.text('START CAPTIONS'), findsOneWidget);
    expect(find.text("I'M SPEAKING — HOLD TO PAUSE"), findsOneWidget);
  });
}
