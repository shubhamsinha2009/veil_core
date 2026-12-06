import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/engine.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';
import 'package:veil_core/features/session/presentation/widgets/session_bottom_controls.dart';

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

  Widget buildSubject(SessionBlocState state, GlobalKey avatarKey) {
    when(() => mockSessionBloc.state).thenReturn(state);
    return wrapSessionTestApp(
      sessionBloc: mockSessionBloc,
      child: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SessionBottomControls(state: state, myAvatarKey: avatarKey),
        ),
      ),
    );
  }

  group('SessionBottomControls', () {
    testWidgets('disables all buttons when it is not my turn', (tester) async {
      final state = makeSessionBlocState(
        activeParticipantId: 'p2',
        selectedUnitIds: const ['u1'],
        stagedRank: UnitRank.ace,
      );

      await tester.pumpWidget(buildSubject(state, GlobalKey()));
      await tester.pump(const Duration(milliseconds: 250));

      final passBtn = tester.widget<OutlinedButton>(
        find.ancestor(
          of: find.text('PASS'),
          matching: find.byType(OutlinedButton),
        ),
      );
      final playBtn = tester.widget<ElevatedButton>(
        find.ancestor(
          of: find.text('PLAY 1'),
          matching: find.byType(ElevatedButton),
        ),
      );
      final bluffBtn = tester.widget<ElevatedButton>(
        find.ancestor(
          of: find.text('BLUFF'),
          matching: find.byType(ElevatedButton),
        ),
      );

      expect(passBtn.onPressed, isNull);
      expect(playBtn.onPressed, isNull);
      expect(bluffBtn.onPressed, isNull);

      await tester.tap(find.text('PASS'));
      await tester.tap(find.text('PLAY 1'));
      await tester.tap(find.text('BLUFF'));
      await tester.pump();

      verifyNever(() => mockSessionBloc.add(any()));
    });

    testWidgets(
      'disables PASS, PLAY, and BLUFF on my turn when starting a new round (lastMove == null)',
      (tester) async {
        final state = makeSessionBlocState(
          activeParticipantId: 'me',
          selectedUnitIds: const [],
          stagedRank: null,
          lastMove: null,
          currentPhase: SessionPhase.thinking,
        );

        await tester.pumpWidget(buildSubject(state, GlobalKey()));
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('PLAY'), findsOneWidget);

        final passBtn = tester.widget<OutlinedButton>(
          find.ancestor(
            of: find.text('PASS'),
            matching: find.byType(OutlinedButton),
          ),
        );
        final playBtn = tester.widget<ElevatedButton>(
          find.ancestor(
            of: find.text('PLAY'),
            matching: find.byType(ElevatedButton),
          ),
        );
        final bluffBtn = tester.widget<ElevatedButton>(
          find.ancestor(
            of: find.text('BLUFF'),
            matching: find.byType(ElevatedButton),
          ),
        );

        expect(passBtn.onPressed, isNull);
        expect(playBtn.onPressed, isNull);
        expect(bluffBtn.onPressed, isNull);
      },
    );

    testWidgets(
      'enables PASS and BLUFF in SessionPhase.challenging and disables them in SessionPhase.revealing',
      (tester) async {
        final challengingState = makeSessionBlocState(
          activeParticipantId: 'me',
          currentPhase: SessionPhase.challenging,
          lastMove: const GameMove(
            playerId: 'p2',
            declaredRank: UnitRank.ace,
            actualUnits: [],
          ),
        );

        await tester.pumpWidget(buildSubject(challengingState, GlobalKey()));
        await tester.pump(const Duration(milliseconds: 250));

        final passBtn = tester.widget<OutlinedButton>(
          find.ancestor(
            of: find.text('PASS'),
            matching: find.byType(OutlinedButton),
          ),
        );
        final bluffBtn = tester.widget<ElevatedButton>(
          find.ancestor(
            of: find.text('BLUFF'),
            matching: find.byType(ElevatedButton),
          ),
        );

        expect(passBtn.onPressed, isNotNull);
        expect(bluffBtn.onPressed, isNotNull);

        await tester.tap(find.text('PASS'));
        await tester.pump();
        verify(() => mockSessionBloc.add(TurnPassRequested())).called(1);

        final revealingState = makeSessionBlocState(
          activeParticipantId: 'me',
          currentPhase: SessionPhase.revealing,
          lastMove: const GameMove(
            playerId: 'p2',
            declaredRank: UnitRank.ace,
            actualUnits: [],
          ),
        );

        await tester.pumpWidget(buildSubject(revealingState, GlobalKey()));
        await tester.pump(const Duration(milliseconds: 250));

        final revealingPassBtn = tester.widget<OutlinedButton>(
          find.ancestor(
            of: find.text('PASS'),
            matching: find.byType(OutlinedButton),
          ),
        );
        final revealingBluffBtn = tester.widget<ElevatedButton>(
          find.ancestor(
            of: find.text('BLUFF'),
            matching: find.byType(ElevatedButton),
          ),
        );

        expect(revealingPassBtn.onPressed, isNull);
        expect(revealingBluffBtn.onPressed, isNull);
      },
    );

    testWidgets(
      'keeps PLAY disabled when cards selected on new round without stagedRank',
      (tester) async {
        final state = makeSessionBlocState(
          activeParticipantId: 'me',
          selectedUnitIds: const ['u1', 'u2'],
          stagedRank: null,
          lastMove: null,
        );

        await tester.pumpWidget(buildSubject(state, GlobalKey()));
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('PLAY 2'), findsOneWidget);
        final playBtn = tester.widget<ElevatedButton>(
          find.ancestor(
            of: find.text('PLAY 2'),
            matching: find.byType(ElevatedButton),
          ),
        );
        expect(playBtn.onPressed, isNull);
      },
    );

    testWidgets(
      'enables PLAY N and dispatches CardsPlayRequested when canSubmit is true with stagedRank',
      (tester) async {
        final state = makeSessionBlocState(
          activeParticipantId: 'me',
          selectedUnitIds: const ['u1', 'u2'],
          stagedRank: UnitRank.king,
          lastMove: null,
        );

        await tester.pumpWidget(buildSubject(state, GlobalKey()));
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('PLAY 2'), findsOneWidget);
        final playBtn = tester.widget<ElevatedButton>(
          find.ancestor(
            of: find.text('PLAY 2'),
            matching: find.byType(ElevatedButton),
          ),
        );
        expect(playBtn.onPressed, isNotNull);

        await tester.tap(find.text('PLAY 2'));
        await tester.pump();

        verify(() => mockSessionBloc.add(CardsPlayRequested())).called(1);
      },
    );

    testWidgets(
      'enables BLUFF and PLAY N when round is set and it is my turn',
      (tester) async {
        when(
          () => testStorageService.getBool('pref_confirm_bluff'),
        ).thenReturn(false);
        final state = makeSessionBlocState(
          activeParticipantId: 'me',
          currentPhase: SessionPhase.challenging,
          selectedUnitIds: const ['u1', 'u2', 'u3'],
          lastMove: GameMove(
            playerId: 'p2',
            declaredRank: UnitRank.queen,
            actualUnits: const [
              Unit(id: 'x1', type: UnitType.spades, rank: UnitRank.queen),
            ],
          ),
        );

        await tester.pumpWidget(buildSubject(state, GlobalKey()));
        await tester.pump(const Duration(milliseconds: 250));

        final playBtn = tester.widget<ElevatedButton>(
          find.ancestor(
            of: find.text('PLAY 3'),
            matching: find.byType(ElevatedButton),
          ),
        );
        final bluffBtn = tester.widget<ElevatedButton>(
          find.ancestor(
            of: find.text('BLUFF'),
            matching: find.byType(ElevatedButton),
          ),
        );

        expect(playBtn.onPressed, isNotNull);
        expect(bluffBtn.onPressed, isNotNull);

        await tester.tap(find.text('BLUFF'));
        await tester.pump();

        verify(() => mockSessionBloc.add(ChallengeRaiseRequested())).called(1);
      },
    );
  });
}
