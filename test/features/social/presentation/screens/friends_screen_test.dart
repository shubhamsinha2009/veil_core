import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/domain/models/session_enums.dart';
import 'package:veil_core/features/auth/domain/models/user_stats.dart';
import 'package:veil_core/features/profile/domain/models/user_profile.dart';
import 'package:veil_core/features/profile/presentation/screens/profile_view_screen.dart';
import 'package:veil_core/features/social/domain/models/friend_record.dart';
import 'package:veil_core/features/social/presentation/screens/friends_screen.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('FriendsScreen', () {
    testWidgets(
      'shows sign-in error state when disconnected and no Firebase user',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const FriendsScreen()),
        );
        await tester.pump();

        expect(find.text('THE INNER CIRCLE'), findsOneWidget);
        expect(find.text('Please sign in to view friends'), findsOneWidget);
        expect(find.text('RETRY'), findsOneWidget);
      },
    );

    testWidgets(
      'displays empty state when connected with empty friends stream and sends friend request',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final friendsController =
            StreamController<List<FriendRecord>>.broadcast();
        when(
          () => UiTestHarness.webSocketSessionHandler.connectionStatus,
        ).thenReturn(ConnectionStatus.connected);
        when(
          () => UiTestHarness.webSocketSessionHandler.friendsStream,
        ).thenAnswer((_) => friendsController.stream);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const FriendsScreen()),
        );
        await tester.pump();

        verify(
          () => UiTestHarness.webSocketSessionHandler.requestFriends(),
        ).called(1);

        friendsController.add(const []);
        await tester.pump();

        expect(
          find.text('Your circle is empty\nAdd friends to see their status'),
          findsOneWidget,
        );

        await tester.enterText(find.byType(TextField), 'user_999');
        await tester.tap(find.byIcon(Icons.person_add_alt_1));
        await tester.pump();

        verify(
          () => UiTestHarness.webSocketSessionHandler.addFriend('user_999'),
        ).called(1);
        expect(find.text('Friend request sent'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await friendsController.close();
      },
    );

    testWidgets(
      'renders friends list, accepts pending friend, navigates to ProfileViewScreen, and calls onBack',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);
        final friendsController =
            StreamController<List<FriendRecord>>.broadcast();
        when(
          () => UiTestHarness.webSocketSessionHandler.connectionStatus,
        ).thenReturn(ConnectionStatus.connected);
        when(
          () => UiTestHarness.webSocketSessionHandler.friendsStream,
        ).thenAnswer((_) => friendsController.stream);
        when(
          () => UiTestHarness.profileRepository.getProfile('f1'),
        ).thenAnswer(
          (_) async => UserProfile(
            userId: 'f1',
            name: 'Lady Evelyn',
            photoUrl: null,
            stats: const UserStats(userId: 'f1', name: 'Lady Evelyn'),
            isOnline: true,
            isFriend: true,
            joinedDate: DateTime(2025, 1, 1),
          ),
        );

        var backCalled = false;
        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(
            child: FriendsScreen(onBack: () => backCalled = true),
          ),
        );
        await tester.pump();

        friendsController.add([
          FriendRecord(
            userId: 'me',
            friendId: 'f1',
            status: 'accepted',
            name: 'Lady Evelyn',
            rank: 'Baroness',
            lastSeen: DateTime(2025, 1, 1),
            isOnline: true,
          ),
          FriendRecord(
            userId: 'me',
            friendId: 'f2',
            status: 'pending',
            name: 'Sir Cedric',
            rank: 'Knight',
            lastSeen: DateTime(2025, 1, 1),
            isOnline: false,
            isIncoming: true,
          ),
        ]);
        await tester.pump();

        expect(find.text('Lady Evelyn'), findsOneWidget);
        expect(find.text('BARONESS'), findsOneWidget);
        expect(find.text('ONLINE'), findsOneWidget);
        expect(find.text('Sir Cedric'), findsOneWidget);
        expect(find.text('ACCEPT'), findsOneWidget);

        await tester.tap(find.text('ACCEPT'));
        await tester.pump();
        verify(
          () => UiTestHarness.webSocketSessionHandler.acceptFriend('f2'),
        ).called(1);

        await tester.tap(find.byIcon(Icons.arrow_back));
        await tester.pump();
        expect(backCalled, isTrue);

        await tester.tap(find.text('Lady Evelyn'));
        await tester.pumpAndSettle();
        expect(find.byType(ProfileViewScreen), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await friendsController.close();
      },
    );
  });
}
