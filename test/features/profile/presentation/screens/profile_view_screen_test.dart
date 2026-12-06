import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_event.dart';
import 'package:veil_core/features/auth/domain/models/user_stats.dart';
import 'package:veil_core/features/profile/domain/models/match_history_item.dart';
import 'package:veil_core/features/profile/domain/models/user_profile.dart';
import 'package:veil_core/features/profile/presentation/screens/profile_view_screen.dart';
import 'package:veil_core/features/profile/presentation/widgets/match_history_list.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('ProfileViewScreen & MatchHistoryList', () {
    testWidgets('shows loading indicator while profile request is pending', (
      tester,
    ) async {
      UiTestHarness.setTestScreenSize(tester);
      final completer = Completer<UserProfile>();
      when(
        () => UiTestHarness.profileRepository.getProfile('u1'),
      ).thenAnswer((_) => completer.future);

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: const ProfileViewScreen(userId: 'u1'),
        ),
      );
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('shows AppErrorWidget on error and retries on button tap', (
      tester,
    ) async {
      UiTestHarness.setTestScreenSize(tester);
      var callCount = 0;
      when(() => UiTestHarness.profileRepository.getProfile('u1')).thenAnswer((
        _,
      ) async {
        callCount++;
        if (callCount == 1) {
          throw Exception('Network timeout');
        }
        return UserProfile(
          userId: 'u1',
          name: 'Arthur',
          photoUrl: null,
          stats: const UserStats(userId: 'u1', name: 'Arthur'),
          isOnline: true,
          isFriend: false,
          joinedDate: DateTime(2025, 1, 1),
        );
      });

      await tester.pumpWidget(
        UiTestHarness.wrapWithApp(
          child: const ProfileViewScreen(userId: 'u1'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Failed to load profile'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('Arthur'), findsOneWidget);
      expect(callCount, 2);
    });

    testWidgets(
      'own profile displays empty match history and then populated Victory/Defeat history from stream',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final mockPlatformUser = UiTestHarness.createMockUserPlatform(
          uid: 'own-uid',
          displayName: 'Own Player',
        );
        UiTestHarness.setMockFirebaseUser(mockPlatformUser);

        final historyController =
            StreamController<List<MatchHistoryItem>>.broadcast();
        when(
          () => UiTestHarness.profileRepository.myMatchHistoryStream,
        ).thenAnswer((_) => historyController.stream);
        when(
          () => UiTestHarness.profileRepository.getProfile('own-uid'),
        ).thenAnswer(
          (_) async => UserProfile(
            userId: 'own-uid',
            name: 'Own Player',
            photoUrl: null,
            stats: const UserStats(
              userId: 'own-uid',
              name: 'Own Player',
              gamesPlayed: 8,
              wins: 6,
              losses: 2,
              rank: 'Marquis',
              coins: 1200,
            ),
            isOnline: true,
            isFriend: false,
            joinedDate: DateTime(2025, 1, 1),
          ),
        );

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            child: const ProfileViewScreen(userId: 'own-uid'),
          ),
        );
        await tester.pumpAndSettle();

        verify(
          () => UiTestHarness.profileRepository.fetchMyMatchHistory(),
        ).called(1);

        expect(find.text('Own Player'), findsOneWidget);
        expect(find.text('MARQUIS'), findsOneWidget);
        expect(find.text('ONLINE'), findsOneWidget);
        expect(find.text('75.0%'), findsOneWidget);
        expect(find.text('MATCH HISTORY'), findsOneWidget);
        expect(find.byType(MatchHistoryList), findsOneWidget);
        expect(find.text('No recent matches'), findsOneWidget);
        expect(find.text('ADD FRIEND'), findsNothing);

        historyController.add([
          MatchHistoryItem(
            matchId: 'm1',
            playedAt: DateTime(2025, 5, 1, 14, 30),
            duration: 180,
            winnerId: 'own-uid',
            potAmount: 500,
            playerIds: const ['own-uid', 'other-1'],
          ),
          MatchHistoryItem(
            matchId: 'm2',
            playedAt: DateTime(2025, 5, 2, 16, 0),
            duration: 210,
            winnerId: 'other-1',
            potAmount: 300,
            playerIds: const ['own-uid', 'other-1'],
          ),
        ]);
        await tester.pumpAndSettle();

        expect(find.text('No recent matches'), findsNothing);
        expect(find.text('Victory'), findsOneWidget);
        expect(find.text('Defeat'), findsOneWidget);
        expect(find.text('+500 🪙'), findsOneWidget);
        expect(find.text('300 🪙'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await historyController.close();
      },
    );

    testWidgets(
      'other user profile supports ADD FRIEND and REMOVE FRIEND actions',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final mockPlatformUser = UiTestHarness.createMockUserPlatform(
          uid: 'me-uid',
        );
        UiTestHarness.setMockFirebaseUser(mockPlatformUser);

        var isFriend = false;
        when(
          () => UiTestHarness.profileRepository.getProfile('other-uid'),
        ).thenAnswer(
          (_) async => UserProfile(
            userId: 'other-uid',
            name: 'Rival Player',
            photoUrl: null,
            stats: const UserStats(userId: 'other-uid', name: 'Rival Player'),
            isOnline: true,
            isFriend: isFriend,
            joinedDate: DateTime(2025, 1, 1),
          ),
        );
        when(
          () => UiTestHarness.profileRepository.addFriend('other-uid'),
        ).thenAnswer((_) async {
          isFriend = true;
        });
        when(
          () => UiTestHarness.profileRepository.removeFriend('other-uid'),
        ).thenAnswer((_) async {
          isFriend = false;
        });

        final notificationBloc = UiTestHarness.createDefaultNotificationBloc();

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            notificationBloc: notificationBloc,
            child: const ProfileViewScreen(userId: 'other-uid'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('MATCH HISTORY'), findsNothing);
        expect(find.text('ADD FRIEND'), findsOneWidget);

        await tester.tap(find.text('ADD FRIEND'));
        await tester.pumpAndSettle();

        verify(
          () => UiTestHarness.profileRepository.addFriend('other-uid'),
        ).called(1);
        verify(
          () => notificationBloc.add(
            any(
              that: isA<ShowInfoNotification>().having(
                (e) => e.message,
                'message',
                'Friend request sent',
              ),
            ),
          ),
        ).called(1);

        expect(find.text('CHALLENGE'), findsOneWidget);
        expect(find.text('REMOVE FRIEND'), findsOneWidget);

        await tester.tap(find.text('REMOVE FRIEND'));
        await tester.pumpAndSettle();

        verify(
          () => UiTestHarness.profileRepository.removeFriend('other-uid'),
        ).called(1);
        expect(find.text('ADD FRIEND'), findsOneWidget);
      },
    );
  });
}
