import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/core/models/system_status.dart';
import 'package:veil_core/core/theme/colors.dart';
import 'package:veil_core/features/home/presentation/widgets/insufficient_coins_dialog.dart';
import 'package:veil_core/features/home/presentation/widgets/system_status_diagnostics_modal.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('InsufficientCoinsDialog', () {
    testWidgets('shows dialog copy and invokes onOk and pops when OK tapped', (
      tester,
    ) async {
      UiTestHarness.setTestScreenSize(tester);
      final palette = AppColors.getPalette(AppThemeMode.classic);
      var okPressed = false;

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  InsufficientCoinsDialog.show(
                    context: context,
                    palette: palette,
                    onOk: () => okPressed = true,
                  );
                },
                child: const Text('OPEN'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN'));
      await tester.pumpAndSettle();

      expect(find.text('Insufficient Coins'), findsOneWidget);
      expect(
        find.text('You need at least 100 coins to play online.'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Refill your coins or complete daily challenges to earn more!',
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(okPressed, isTrue);
      expect(find.byType(InsufficientCoinsDialog), findsNothing);
    });
  });

  group('SystemStatusDiagnosticsModal', () {
    testWidgets(
      'renders status label, description, actionLabel and triggers onAction',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final palette = AppColors.getPalette(AppThemeMode.classic);
        final status = SystemStatus.serverDown();
        var actionCalled = false;

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            child: Scaffold(
              body: SystemStatusDiagnosticsModal(
                status: status,
                palette: palette,
                onAction: () => actionCalled = true,
              ),
            ),
          ),
        );

        expect(find.byIcon(status.icon), findsOneWidget);
        expect(find.text('SERVER OFFLINE'), findsOneWidget);
        expect(find.text(status.description), findsOneWidget);
        expect(find.text('RETRY CONNECTION'), findsOneWidget);

        await tester.tap(find.text('RETRY CONNECTION'));
        await tester.pump();

        expect(actionCalled, isTrue);
      },
    );

    testWidgets('pops route when onAction is null', (tester) async {
      UiTestHarness.setTestScreenSize(tester);
      final palette = AppColors.getPalette(AppThemeMode.classic);
      final status = SystemStatus.noInternet();

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  showModalBottomSheet<void>(
                    context: context,
                    builder: (_) => SystemStatusDiagnosticsModal(
                      status: status,
                      palette: palette,
                    ),
                  );
                },
                child: const Text('OPEN MODAL'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN MODAL'));
      await tester.pumpAndSettle();

      expect(find.text('NO INTERNET'), findsOneWidget);
      await tester.tap(find.text('CHECK CONNECTION'));
      await tester.pumpAndSettle();

      expect(find.byType(SystemStatusDiagnosticsModal), findsNothing);
    });
  });
}
