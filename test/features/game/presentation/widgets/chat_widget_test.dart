import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/theme/colors.dart';
import 'package:veil_core/features/game/presentation/widgets/chat_widget.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';

import '../../../../helpers/session_ui_test_harness.dart';

void main() {
  late MockSessionBloc mockSessionBloc;

  setUpAll(() async {
    await initSessionUiTestHarness();
  });

  setUp(() {
    resetSessionUiTestMocks();
    mockSessionBloc = MockSessionBloc();
  });

  tearDown(() async {
    await mockSessionBloc.close();
  });

  Widget buildSubject(SessionBlocState state, {VoidCallback? onClose}) {
    when(() => mockSessionBloc.state).thenReturn(state);
    return wrapSessionTestApp(
      sessionBloc: mockSessionBloc,
      child: Scaffold(
        body: Center(child: ChatWidget(onClose: onClose ?? () {})),
      ),
    );
  }

  group('ChatWidget', () {
    testWidgets(
      'renders chat messages with isMe vs opponent styling and ignores emoji entries',
      (tester) async {
        final mockUser = MockUser();
        when(() => mockUser.uid).thenReturn('uid-me');
        when(() => testAuthRepository.currentUser).thenReturn(mockUser);

        final state = makeSessionBlocState(
          chatMessages: const [
            {
              'type': 'chat',
              'senderId': 'uid-me',
              'senderName': 'You',
              'message': 'Nice bluff!',
              'time': 1700000000,
            },
            {
              'type': 'chat',
              'senderId': 'p2',
              'senderName': 'Alex',
              'message': 'No chance!',
              'time': 1700000060,
            },
            {
              'type': 'emoji',
              'senderId': 'p2',
              'emojiId': '🔥',
            },
          ],
        );

        await tester.pumpWidget(buildSubject(state));
        await tester.pump();

        expect(find.text('Game Chat'), findsOneWidget);
        expect(find.text('You'), findsOneWidget);
        expect(find.text('Nice bluff!'), findsOneWidget);
        expect(find.text('Alex'), findsOneWidget);
        expect(find.text('No chance!'), findsOneWidget);
        expect(find.text('🔥'), findsNothing);

        final myBubbleContainer = tester.widget<Container>(
          find.ancestor(
            of: find.text('Nice bluff!'),
            matching: find.byType(Container),
          ).first,
        );
        final myDecoration = myBubbleContainer.decoration as BoxDecoration;
        expect(myDecoration.color, AppColors.primaryDim);

        final oppBubbleContainer = tester.widget<Container>(
          find.ancestor(
            of: find.text('No chance!'),
            matching: find.byType(Container),
          ).first,
        );
        final oppDecoration = oppBubbleContainer.decoration as BoxDecoration;
        expect(oppDecoration.color, const Color(0xFF1E293B));
      },
    );

    testWidgets(
      'renders typing indicator for other players while excluding current user',
      (tester) async {
        final mockUser = MockUser();
        when(() => mockUser.uid).thenReturn('uid-me');
        when(() => testAuthRepository.currentUser).thenReturn(mockUser);

        final singleState = makeSessionBlocState(
          pNames: const {'uid-me': 'You', 'p2': 'Alex', 'p3': 'Sam'},
          typingStatus: const {'uid-me': true, 'p2': true, 'p3': false},
        );

        await tester.pumpWidget(buildSubject(singleState));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.text('Alex is typing...'), findsOneWidget);

        final multiState = makeSessionBlocState(
          pNames: const {'uid-me': 'You', 'p2': 'Alex', 'p3': 'Sam'},
          typingStatus: const {'p2': true, 'p3': true},
        );
        final multiBloc = MockSessionBloc();
        addTearDown(multiBloc.close);
        when(() => multiBloc.state).thenReturn(multiState);
        await tester.pumpWidget(
          wrapSessionTestApp(
            sessionBloc: multiBloc,
            child: Scaffold(
              body: Center(child: ChatWidget(onClose: () {})),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.text('Alex, Sam are typing...'), findsOneWidget);
      },
    );

    testWidgets(
      'dispatches SendTypingStatus true then false after typing timer elapses',
      (tester) async {
        final state = makeSessionBlocState();

        await tester.pumpWidget(buildSubject(state));
        await tester.pump();

        await tester.enterText(find.byType(TextField), 'Hello');
        await tester.pump();

        verify(
          () => mockSessionBloc.add(const SendTypingStatus(true)),
        ).called(1);

        await tester.pump(const Duration(seconds: 2));

        verify(
          () => mockSessionBloc.add(const SendTypingStatus(false)),
        ).called(1);
      },
    );

    testWidgets(
      'sends trimmed message, clears input, and resets typing status on send tap',
      (tester) async {
        final state = makeSessionBlocState();

        await tester.pumpWidget(buildSubject(state));
        await tester.pump();

        await tester.enterText(find.byType(TextField), '  Good luck!  ');
        await tester.pump();

        await tester.tap(find.byIcon(Icons.send));
        await tester.pump();

        verify(
          () => mockSessionBloc.add(const SendChatMessage('Good luck!')),
        ).called(1);
        verify(
          () => mockSessionBloc.add(const SendTypingStatus(false)),
        ).called(1);

        final textField = tester.widget<TextField>(find.byType(TextField));
        expect(textField.controller?.text, isEmpty);
      },
    );

    testWidgets('cancels pending typing timer cleanly on dispose and invokes onClose', (
      tester,
    ) async {
      var closed = false;
      final state = makeSessionBlocState();

      await tester.pumpWidget(
        buildSubject(state, onClose: () => closed = true),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'Typing...');
      await tester.pump();

      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      expect(closed, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
