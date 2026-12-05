import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/error/failure.dart' as core_failure;
import 'package:veil_core/core/notifications/bloc/app_notification_event.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_bloc.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_event.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_state.dart';
import 'package:veil_core/features/auth/presentation/screens/intro_screen.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('IntroScreen', () {
    testWidgets(
      'renders mood page first and auto-advances through hint page to entry page',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const IntroScreen(initialPage: 0)),
        );

        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('BLUFF'), findsOneWidget);
        expect(find.text('Where lies rule\nand truth burns'), findsOneWidget);

        // Auto-advance page 0 -> page 1 (3000ms timer + 800ms page animation)
        await tester.pump(const Duration(milliseconds: 3000));
        await tester.pump(const Duration(milliseconds: 900));

        expect(find.text('Lie with confidence.'), findsOneWidget);
        expect(find.text('Call bluffs\nat the right moment.'), findsOneWidget);

        // Auto-advance page 1 -> page 2 (3000ms timer + 800ms page animation)
        await tester.pump(const Duration(milliseconds: 3000));
        await tester.pump(const Duration(milliseconds: 900));
        await tester.pump(const Duration(milliseconds: 900));

        expect(find.text('Play with real players.'), findsOneWidget);
        expect(find.text('ENTER THE COURT'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'entry page dispatches GoogleSignInRequested on tap and shows ASCENDING... when loading',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final authBloc = MockAuthBloc();
        final controller = StreamController<AuthState>.broadcast();
        whenListen(authBloc, controller.stream, initialState: Unauthenticated());

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            child: const IntroScreen(initialPage: 2),
          ),
        );

        await tester.pump(const Duration(milliseconds: 900));
        expect(find.text('ENTER THE COURT'), findsOneWidget);

        await tester.tap(find.text('ENTER THE COURT'));
        await tester.pump();

        verify(
          () => authBloc.add(any(that: isA<GoogleSignInRequested>())),
        ).called(1);

        controller.add(AuthLoading());
        await tester.pump();
        expect(find.text('ASCENDING...'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await controller.close();
      },
    );

    testWidgets(
      'entry page marks intro seen and navigates to /court_entry on Authenticated',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final authBloc = MockAuthBloc();
        final controller = StreamController<AuthState>.broadcast();
        whenListen(authBloc, controller.stream, initialState: Unauthenticated());

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            child: const IntroScreen(initialPage: 2),
          ),
        );

        await tester.pump(const Duration(milliseconds: 900));
        controller.add(Authenticated(UiTestHarness.createMockAuthUser()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        verify(
          () => UiTestHarness.onboardingRepository.markIntroAsSeen(),
        ).called(1);
        expect(find.text('ROUTE:/court_entry'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await controller.close();
      },
    );

    testWidgets(
      'entry page dispatches ShowErrorNotification on AuthFailure',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final authBloc = MockAuthBloc();
        final notificationBloc = UiTestHarness.createDefaultNotificationBloc();
        final controller = StreamController<AuthState>.broadcast();
        whenListen(authBloc, controller.stream, initialState: Unauthenticated());

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            notificationBloc: notificationBloc,
            child: const IntroScreen(initialPage: 2),
          ),
        );

        await tester.pump(const Duration(milliseconds: 900));
        controller.add(
          const AuthFailure(core_failure.AuthFailure('Sign in aborted')),
        );
        await tester.pump();

        verify(
          () => notificationBloc.add(
            any(
              that: isA<ShowErrorNotification>().having(
                (e) => e.message,
                'message',
                'Sign in aborted',
              ),
            ),
          ),
        ).called(1);

        await tester.pumpWidget(const SizedBox());
        await controller.close();
      },
    );
  });
}
