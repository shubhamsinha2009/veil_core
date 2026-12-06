import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/core/theme/colors.dart';
import 'package:veil_core/core/theme/bloc/theme_event.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_event.dart';
import 'package:veil_core/features/settings/presentation/screens/settings_screen.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('SettingsScreen', () {
    testWidgets(
      'loads settings, toggles Music, changes SFX variant, and dispatches ThemeChanged',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final themeBloc = UiTestHarness.createDefaultThemeBloc();

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            themeBloc: themeBloc,
            child: const SettingsScreen(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('SETTINGS'), findsOneWidget);
        expect(find.text('AUDIO'), findsOneWidget);
        verify(
          () => UiTestHarness.audioService.updateVolumes(any()),
        ).called(greaterThanOrEqualTo(1));

        // Toggle Music switch (first Switch.adaptive in SettingsAudioSection)
        final musicRow = find.widgetWithText(ListTile, 'Music');
        await tester.scrollUntilVisible(
          musicRow,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        final musicSwitch = find.descendant(
          of: musicRow,
          matching: find.byType(Switch),
        );
        await tester.tap(musicSwitch);
        await tester.pump();
        verify(
          () => UiTestHarness.storageService.setBool('pref_music', false),
        ).called(1);

        // Select SFX variant V2
        final v2Finder = find.text('V2');
        await tester.scrollUntilVisible(
          v2Finder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(v2Finder);
        await tester.pump();
        verify(
          () => UiTestHarness.storageService.setInt('pref_sfx_variant', 2),
        ).called(1);

        // Select MIDNIGHT theme
        final midnightFinder = find.text('MIDNIGHT');
        await tester.scrollUntilVisible(
          midnightFinder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(midnightFinder);
        await tester.pump();
        verify(
          () => themeBloc.add(
            any(
              that: isA<ThemeChanged>().having(
                (e) => e.mode,
                'mode',
                AppThemeMode.midnight,
              ),
            ),
          ),
        ).called(1);
      },
    );

    testWidgets(
      'launches Terms of Service URL, shows version info, and navigates to /sound_test and /admin when admin',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        AppConfig.instance.isAdmin = true;
        AppConfig.instance.enableAdminDashboard = true;
        final mockPlatformUser = UiTestHarness.createMockUserPlatform(
          uid: 'admin-1',
          displayName: 'Admin User',
          email: 'admin@example.com',
        );
        UiTestHarness.setMockFirebaseUser(mockPlatformUser);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const SettingsScreen()),
        );
        await tester.pumpAndSettle();

        // Scroll to Terms of Service
        final tosFinder = find.text('Terms of Service');
        await tester.scrollUntilVisible(
          tosFinder,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(tosFinder);
        await tester.pump();
        expect(
          UiTestHarness.launchedUrls,
          contains(AppConfig.instance.termsUrl),
        );

        // Scroll to About & Server section
        final serverUrlFinder = find.text(AppConfig.instance.serverUrl);
        await tester.scrollUntilVisible(
          serverUrlFinder,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Version 2.4.1 • Build 890'), findsOneWidget);
        expect(find.text('ADMIN PANEL'), findsOneWidget);
        expect(find.text('SOUND TEST'), findsOneWidget);

        await tester.tap(find.text('SOUND TEST'));
        await tester.pumpAndSettle();
        expect(find.text('ROUTE:/sound_test'), findsOneWidget);
      },
    );

    testWidgets(
      'ADMIN PANEL button navigates to /admin when admin',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        AppConfig.instance.isAdmin = true;
        AppConfig.instance.enableAdminDashboard = true;

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const SettingsScreen()),
        );
        await tester.pumpAndSettle();

        final adminBtn = find.text('ADMIN PANEL');
        await tester.scrollUntilVisible(
          adminBtn,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(adminBtn);
        await tester.pumpAndSettle();

        expect(find.text('ROUTE:/admin'), findsOneWidget);
      },
    );

    testWidgets(
      'Sign Out dialog dispatches SignOutRequested and navigates to /splash',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final authBloc = UiTestHarness.createDefaultAuthBloc();

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            child: const SettingsScreen(),
          ),
        );
        await tester.pumpAndSettle();

        final signOutTile = find.text('Sign Out');
        await tester.scrollUntilVisible(
          signOutTile,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(signOutTile);
        await tester.pumpAndSettle();

        expect(
          find.text('Are you sure you want to sign out?'),
          findsOneWidget,
        );

        // Tap dialog 'Sign Out' action button
        await tester.tap(find.widgetWithText(TextButton, 'Sign Out'));
        await tester.pumpAndSettle();

        verify(
          () => authBloc.add(any(that: isA<SignOutRequested>())),
        ).called(1);
        expect(find.text('ROUTE:/splash'), findsOneWidget);
      },
    );

    testWidgets(
      'Delete Account two-step confirmation dispatches DeleteAccountRequested and navigates to /splash',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final authBloc = UiTestHarness.createDefaultAuthBloc();

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            authBloc: authBloc,
            child: const SettingsScreen(),
          ),
        );
        await tester.pumpAndSettle();

        final deleteTile = find.text('Delete Account');
        await tester.scrollUntilVisible(
          deleteTile,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(deleteTile);
        await tester.pumpAndSettle();
        await tester.tap(deleteTile);
        await tester.pumpAndSettle();

        expect(find.text('Delete Account?'), findsOneWidget);
        await tester.tap(find.text('Yes, Delete'));
        await tester.pumpAndSettle();

        expect(find.text('Final Warning'), findsOneWidget);
        await tester.tap(find.text('DELETE FOREVER'));
        await tester.pumpAndSettle();

        verify(
          () => authBloc.add(any(that: isA<DeleteAccountRequested>())),
        ).called(1);
        expect(find.text('ROUTE:/splash'), findsOneWidget);
      },
    );
  });
}
