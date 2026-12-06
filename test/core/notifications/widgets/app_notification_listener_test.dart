import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_bloc.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_event.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_state.dart';
import 'package:veil_core/core/notifications/widgets/app_notification_listener.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Widget buildSubject(AppNotificationBloc bloc) {
    return BlocProvider<AppNotificationBloc>.value(
      value: bloc,
      child: const MaterialApp(
        home: AppNotificationListener(
          child: Scaffold(body: Center(child: Text('Body'))),
        ),
      ),
    );
  }

  group('AppNotificationListener', () {
    testWidgets('renders SnackBar with severity color and auto-dismisses state', (
      tester,
    ) async {
      final bloc = AppNotificationBloc();
      addTearDown(bloc.close);

      await tester.pumpWidget(buildSubject(bloc));
      expect(find.text('Body'), findsOneWidget);

      bloc.add(
        const ShowSuccessNotification(
          'Profile updated',
          duration: Duration(milliseconds: 50),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('Profile updated'), findsOneWidget);
      final snackBar = tester.widget<SnackBar>(find.byType(SnackBar));
      expect(snackBar.backgroundColor, const Color(0xFF4CAF50));

      // Flush auto-dismiss timer and snackbar animation
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(bloc.state, const NotificationIdle());
    });

    testWidgets('renders action button on error notification and invokes callback on tap', (
      tester,
    ) async {
      final bloc = AppNotificationBloc();
      addTearDown(bloc.close);
      var actionPressed = false;

      await tester.pumpWidget(buildSubject(bloc));

      bloc.add(
        ShowErrorNotification(
          'Failed to sync',
          duration: const Duration(seconds: 2),
          actionLabel: 'RETRY',
          onAction: () => actionPressed = true,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Failed to sync'), findsOneWidget);
      expect(find.text('RETRY'), findsOneWidget);

      final snackBar = tester.widget<SnackBar>(find.byType(SnackBar));
      expect(snackBar.backgroundColor, const Color(0xFFE53935));

      await tester.tap(find.text('RETRY'));
      await tester.pump();
      expect(actionPressed, isTrue);

      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(bloc.state, const NotificationIdle());
    });

    testWidgets('applies warning and info background colors accurately', (
      tester,
    ) async {
      final bloc = AppNotificationBloc();
      addTearDown(bloc.close);

      await tester.pumpWidget(buildSubject(bloc));

      bloc.add(
        const ShowWarningNotification(
          'Low coins',
          duration: Duration(milliseconds: 50),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        tester.widget<SnackBar>(find.byType(SnackBar)).backgroundColor,
        const Color(0xFFFFA726),
      );

      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();

      bloc.add(
        const ShowInfoNotification(
          'Room ready',
          duration: Duration(milliseconds: 50),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Room ready'), findsOneWidget);
      expect(
        tester.widget<SnackBar>(find.byType(SnackBar)).backgroundColor,
        const Color(0xFF29B6F6),
      );

      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(bloc.state, const NotificationIdle());
    });
  });
}
