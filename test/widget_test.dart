import 'package:flutter_test/flutter_test.dart';
import 'package:karna_live_captions/main.dart';

void main() {
  testWidgets('Renders Call Link mode, 6 languages, and Mic mode controls',
      (WidgetTester tester) async {
    await tester.pumpWidget(const KarnaLiveCaptionsApp());

    expect(find.text('Call Link'), findsWidgets);
    expect(find.text('Mic / Face-to-Face'), findsOneWidget);
    expect(find.text('CREATE CALL LINK'), findsOneWidget);
    expect(find.text('Relay server settings'), findsOneWidget);

    expect(find.text('English'), findsOneWidget);
    expect(find.text('ಕನ್ನಡ'), findsOneWidget);
    expect(find.text('తెలుగు'), findsOneWidget);
    expect(find.text('தமிழ்'), findsOneWidget);
    expect(find.text('हिन्दी'), findsOneWidget);
    expect(find.text('മലയാളം'), findsOneWidget);

    await tester.tap(find.text('Mic / Face-to-Face'));
    await tester.pumpAndSettle();

    expect(find.text('READY'), findsOneWidget);
    expect(find.text('Auto-start on phone calls'), findsOneWidget);
    expect(find.text('START CAPTIONS'), findsOneWidget);
    expect(find.text("I'M SPEAKING — HOLD TO PAUSE"), findsOneWidget);
  });
}
