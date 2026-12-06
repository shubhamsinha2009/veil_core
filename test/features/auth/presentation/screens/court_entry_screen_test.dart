import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/features/auth/presentation/screens/court_entry_screen.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('CourtEntryScreen', () {
    testWidgets(
      'displays shield, lobby entry copy, and navigates to /home after 1400ms',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const CourtEntryScreen()),
        );

        expect(find.byIcon(Icons.security), findsOneWidget);
        expect(find.text('ENTERING THE LOBBY'), findsOneWidget);
        expect(find.text('Preparing your seat…'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 1450));
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('ROUTE:/home'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
