import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';
import 'package:veil_core/features/session/presentation/widgets/session_hand_view.dart';
import 'package:veil_core/features/session/presentation/widgets/unit_card.dart';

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

  Widget buildSubject(SessionBlocState state) {
    when(() => mockSessionBloc.state).thenReturn(state);
    return wrapSessionTestApp(
      sessionBloc: mockSessionBloc,
      child: Scaffold(
        body: Center(
          child: SessionHandView(state: state, myAvatarKey: GlobalKey()),
        ),
      ),
    );
  }

  group('SessionHandView', () {
    testWidgets('shows EMPTY HAND when myHand is empty', (tester) async {
      final state = makeSessionBlocState(myHand: const []);

      await tester.pumpWidget(buildSubject(state));
      await tester.pump();

      expect(find.text('EMPTY HAND'), findsOneWidget);
      expect(find.byType(UnitCard), findsNothing);
    });

    testWidgets('shows EMPTY HAND when all cards are selected', (tester) async {
      final hand = makeTestHand(2);
      final state = makeSessionBlocState(
        myHand: hand,
        selectedUnitIds: const ['u1', 'u2'],
      );

      await tester.pumpWidget(buildSubject(state));
      await tester.pump();

      expect(find.text('EMPTY HAND'), findsOneWidget);
      expect(find.byType(UnitCard), findsNothing);
    });

    testWidgets(
      'renders 2-row hand for 4 unselected cards and excludes selected ones',
      (tester) async {
        final hand = makeTestHand(5);
        final state = makeSessionBlocState(
          myHand: hand,
          selectedUnitIds: const ['u1'],
        );

        await tester.pumpWidget(buildSubject(state));
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('EMPTY HAND'), findsNothing);
        expect(find.byType(ReorderableListView), findsNWidgets(2));
        expect(find.byType(UnitCard), findsNWidgets(4));
      },
    );

    testWidgets('tapping a UnitCard dispatches UnitToggled with its unit id', (
      tester,
    ) async {
      final hand = makeTestHand(4);
      final state = makeSessionBlocState(myHand: hand);

      await tester.pumpWidget(buildSubject(state));
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.byType(UnitCard).last);
      await tester.pump();

      verify(() => mockSessionBloc.add(const UnitToggled('u4'))).called(1);
    });
  });
}
