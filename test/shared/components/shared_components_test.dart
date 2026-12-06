import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/shared/components/app_error_widget.dart';
import 'package:veil_core/shared/components/error_boundary.dart';
import 'package:veil_core/shared/components/primary_button.dart';

void main() {
  group('PrimaryButton', () {
    testWidgets('renders label and invokes onPressed when enabled', (
      tester,
    ) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PrimaryButton(
              label: 'CONTINUE',
              icon: Icons.play_arrow,
              onPressed: () => tapped = true,
            ),
          ),
        ),
      );

      expect(find.text('CONTINUE'), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);

      await tester.tap(find.text('CONTINUE'));
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('shows CircularProgressIndicator and disables tap when loading', (
      tester,
    ) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PrimaryButton(
              label: 'SUBMIT',
              isLoading: true,
              onPressed: () => tapped = true,
            ),
          ),
        ),
      );

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('SUBMIT'), findsNothing);

      await tester.tap(find.byType(PrimaryButton));
      await tester.pump();
      expect(tapped, isFalse);
    });
  });

  group('AppErrorWidget', () {
    testWidgets('renders full layout and triggers onRetry', (tester) async {
      var retried = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppErrorWidget(
              message: 'Connection lost',
              retryLabel: 'Try Again',
              onRetry: () => retried = true,
            ),
          ),
        ),
      );

      expect(find.text('Oops!'), findsOneWidget);
      expect(find.text('Connection lost'), findsOneWidget);
      await tester.tap(find.text('Try Again'));
      await tester.pump();
      expect(retried, isTrue);
    });

    testWidgets('renders compact layout without Oops heading', (tester) async {
      var retried = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppErrorWidget(
              message: 'Compact error',
              isCompact: true,
              onRetry: () => retried = true,
            ),
          ),
        ),
      );

      expect(find.text('Oops!'), findsNothing);
      expect(find.text('Compact error'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(retried, isTrue);
    });
  });

  group('ErrorBoundary', () {
    testWidgets('renders child when no error occurs', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: ErrorBoundary(child: Text('Healthy Child')),
        ),
      );

      expect(find.text('Healthy Child'), findsOneWidget);
    });
  });
}
