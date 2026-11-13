import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ride_tft/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('RIDE TFT cockpit renders', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const RideTftApp());
    await tester.pump();

    expect(find.text('RIDE'), findsOneWidget);
    expect(find.text('LIVE SPEED'), findsOneWidget);
    expect(find.text('COMPASS'), findsOneWidget);
    expect(find.text('PLAN ROUTE'), findsOneWidget);
  });
}
