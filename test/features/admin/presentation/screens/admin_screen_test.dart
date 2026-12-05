import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/features/admin/presentation/screens/admin_screen.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('AdminScreen', () {
    testWidgets(
      'shows UNAUTHORIZED ACCESS when user is not admin and pops on RETREAT',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            child: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const AdminScreen(),
                      ),
                    );
                  },
                  child: const Text('OPEN ADMIN'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN ADMIN'));
        await tester.pumpAndSettle();

        expect(find.text('SERVER ADMIN'), findsOneWidget);
        expect(find.text('UNAUTHORIZED ACCESS'), findsOneWidget);
        expect(find.text('RETREAT'), findsOneWidget);

        await tester.tap(find.text('RETREAT'));
        await tester.pumpAndSettle();

        expect(find.byType(AdminScreen), findsNothing);
      },
    );

    testWidgets(
      'shows LOGIN FAILED with retry when admin stats fetch fails, then loads dashboard on retry',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        AppConfig.instance.isAdmin = true;
        final mockUser = UiTestHarness.createMockUserPlatform(uid: 'admin-uid');
        UiTestHarness.setMockFirebaseUser(mockUser);

        var attempts = 0;
        when(() => UiTestHarness.adminRepository.getStats()).thenAnswer((
          _,
        ) async {
          attempts++;
          if (attempts == 1) throw Exception('403 Forbidden');
          return {'uptime_sec': 42, 'goroutines': 8};
        });
        when(() => UiTestHarness.adminRepository.getRooms()).thenAnswer(
          (_) async => const [],
        );

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const AdminScreen()),
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('LOGIN FAILED'), findsOneWidget);
        expect(find.text('RETRY INITIALIZATION'), findsOneWidget);

        await tester.tap(find.text('RETRY INITIALIZATION'));
        await tester.pumpAndSettle();

        expect(find.text('UPTIME'), findsOneWidget);
        expect(find.text('42s'), findsOneWidget);
        expect(find.text('GOROUTINES'), findsOneWidget);
        expect(find.text('8'), findsOneWidget);
        expect(find.text('No active rooms'), findsOneWidget);
      },
    );

    testWidgets(
      'supports closing rooms, banning users, broadcasting messages, and logging out',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        AppConfig.instance.isAdmin = true;
        final mockUser = UiTestHarness.createMockUserPlatform(uid: 'admin-uid');
        UiTestHarness.setMockFirebaseUser(mockUser);

        when(() => UiTestHarness.adminRepository.getStats()).thenAnswer(
          (_) async => {'uptime_sec': 120, 'goroutines': 12},
        );
        when(() => UiTestHarness.adminRepository.getRooms()).thenAnswer(
          (_) async => [
            {
              'id': 'room-9',
              'playerCount': 2,
              'phase': 'thinking',
              'playerIds': ['user-a', 'user-b'],
            },
          ],
        );
        when(
          () => UiTestHarness.adminRepository.closeRoom('room-9'),
        ).thenAnswer((_) async {});
        when(
          () => UiTestHarness.adminRepository.banUser('user-a'),
        ).thenAnswer((_) async {});
        when(
          () => UiTestHarness.adminRepository.broadcastMessage('Maintenance!'),
        ).thenAnswer((_) async {});

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const AdminScreen()),
        );
        await tester.pumpAndSettle();

        expect(find.text('Room: room-9'), findsOneWidget);
        expect(find.text('Players: 2 | Phase: thinking'), findsOneWidget);

        // Expand room and ban user-a
        await tester.tap(find.text('Room: room-9'));
        await tester.pumpAndSettle();
        expect(find.text('user-a'), findsOneWidget);

        await tester.tap(find.text('BAN').first);
        await tester.pumpAndSettle();
        verify(() => UiTestHarness.adminRepository.banUser('user-a')).called(1);

        // Close room
        await tester.tap(find.byIcon(Icons.delete_forever));
        await tester.pumpAndSettle();
        verify(
          () => UiTestHarness.adminRepository.closeRoom('room-9'),
        ).called(1);

        // Broadcast dialog
        await tester.tap(find.byIcon(Icons.campaign));
        await tester.pumpAndSettle();
        expect(find.text('BROADCAST ALERT'), findsOneWidget);

        await tester.enterText(find.byType(TextField), 'Maintenance!');
        await tester.tap(find.text('TRANSMIT'));
        await tester.pumpAndSettle();

        verify(
          () => UiTestHarness.adminRepository.broadcastMessage('Maintenance!'),
        ).called(1);
        expect(find.text('Broadcasting signal...'), findsOneWidget);

        // Logout
        await tester.tap(find.byIcon(Icons.logout));
        await tester.pumpAndSettle();
        expect(find.text('UNAUTHORIZED ACCESS'), findsOneWidget);
      },
    );
  });
}
