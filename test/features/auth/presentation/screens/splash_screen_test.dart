import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_bloc.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_event.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_state.dart';
import 'package:veil_core/features/auth/presentation/screens/intro_screen.dart';
import 'package:veil_core/features/auth/presentation/screens/splash_screen.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('SplashScreen', () {
    testWidgets(
      'navigates to /court_entry and removes native splash when already authenticated',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final mockUser = UiTestHarness.createMockAuthUser();
        final authBloc = UiTestHarness.createDefaultAuthBloc(
          state: Authenticated(mockUser),
        );

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            child: const SplashScreen(),
          ),
        );

        expect(find.byIcon(Icons.security), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 750));
        await tester.pump(const Duration(milliseconds: 300));

        expect(UiTestHarness.splashMethodCalls, contains('remove'));
        expect(find.text('ROUTE:/court_entry'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'attempts silent sign-in when unauthenticated and navigates to IntroScreen page 0 if intro not seen',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        when(
          () => UiTestHarness.onboardingRepository.hasSeenIntro(),
        ).thenReturn(false);

        final authBloc = MockAuthBloc();
        final controller = StreamController<AuthState>.broadcast();
        whenListen(authBloc, controller.stream, initialState: Unauthenticated());

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            child: const SplashScreen(),
          ),
        );

        await tester.pump(const Duration(milliseconds: 750));
        verify(
          () => authBloc.add(any(that: isA<AuthSilentSignInRequested>())),
        ).called(1);

        controller.add(Unauthenticated());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));

        expect(UiTestHarness.splashMethodCalls, contains('remove'));
        expect(find.byType(IntroScreen), findsOneWidget);
        expect(find.text('BLUFF'), findsOneWidget);

        // Drain IntroMoodPage delayed timers and dispose IntroScreen timers cleanly.
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpWidget(const SizedBox());
        await controller.close();
      },
    );

    testWidgets(
      'navigates to IntroScreen page 2 when unauthenticated and intro was already seen',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        when(
          () => UiTestHarness.onboardingRepository.hasSeenIntro(),
        ).thenReturn(true);

        final authBloc = MockAuthBloc();
        final controller = StreamController<AuthState>.broadcast();
        whenListen(authBloc, controller.stream, initialState: Unauthenticated());

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            child: const SplashScreen(),
          ),
        );

        await tester.pump(const Duration(milliseconds: 750));
        controller.add(Unauthenticated());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));

        expect(find.byType(IntroScreen), findsOneWidget);
        expect(find.text('Play with real players.'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 900));
        await tester.pumpWidget(const SizedBox());
        await controller.close();
      },
    );
  });
}
