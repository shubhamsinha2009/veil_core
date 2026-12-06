import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/features/game/presentation/widgets/emoji_picker.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';

import '../../../../helpers/session_ui_test_harness.dart';

void main() {
  late MockSessionBloc mockSessionBloc;

  setUpAll(() async {
    await initSessionUiTestHarness();
  });

  setUp(() {
    resetSessionUiTestMocks();
    mockSessionBloc = MockSessionBloc();
    when(() => mockSessionBloc.state).thenReturn(makeSessionBlocState());
  });

  tearDown(() async {
    await mockSessionBloc.close();
  });

  Widget buildSubject({required VoidCallback onClose}) {
    return wrapSessionTestApp(
      sessionBloc: mockSessionBloc,
      child: Scaffold(
        body: Center(child: EmojiPicker(onClose: onClose)),
      ),
    );
  }

  group('EmojiPicker', () {
    testWidgets('renders Reaction header and all 12 emoji reactions', (
      tester,
    ) async {
      await tester.pumpWidget(buildSubject(onClose: () {}));
      await tester.pump();

      expect(find.text('Reaction'), findsOneWidget);
      const expectedEmojis = [
        '👍',
        '👎',
        '😂',
        '🔥',
        '❤️',
        '🎉',
        '😎',
        '🤔',
        '👀',
        '😡',
        '😮',
        '💯',
      ];
      for (final emoji in expectedEmojis) {
        expect(find.text(emoji), findsOneWidget);
      }
    });

    testWidgets(
      'tapping an emoji dispatches SendEmojiMessage and invokes onClose',
      (tester) async {
        var closed = false;
        await tester.pumpWidget(buildSubject(onClose: () => closed = true));
        await tester.pump();

        await tester.tap(find.text('🔥'));
        await tester.pump();

        verify(
          () => mockSessionBloc.add(const SendEmojiMessage('🔥')),
        ).called(1);
        expect(closed, isTrue);
      },
    );

    testWidgets('tapping close icon invokes onClose without sending emoji', (
      tester,
    ) async {
      var closed = false;
      await tester.pumpWidget(buildSubject(onClose: () => closed = true));
      await tester.pump();

      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();

      expect(closed, isTrue);
      verifyNever(() => mockSessionBloc.add(any()));
    });
  });
}
