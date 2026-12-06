import 'package:bloc_test/bloc_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/engine.dart';
import 'package:veil_core/features/session/presentation/bloc/session_bloc.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';
import 'package:veil_core/features/session/presentation/widgets/rank_selector_modal.dart';

class MockSessionBloc extends MockBloc<SessionEvent, SessionBlocState>
    implements SessionBloc {}

class FakeSessionEvent extends Fake implements SessionEvent {}

void main() {
  setUpAll(() {
    registerFallbackValue(FakeSessionEvent());
  });

  group('RankSelectorModal', () {
    late MockSessionBloc mockSessionBloc;

    setUp(() {
      mockSessionBloc = MockSessionBloc();
    });

    Widget buildSubject(SessionBlocState state) {
      return MaterialApp(
        home: Scaffold(
          body: BlocProvider<SessionBloc>.value(
            value: mockSessionBloc,
            child: RankSelectorModal(state: state),
          ),
        ),
      );
    }

    testWidgets('is hidden when isSelectingRank is false', (tester) async {
      final state = SessionBlocState.initial();
      await tester.pumpWidget(buildSubject(state));

      expect(find.text('SELECT ROUND RANK'), findsNothing);
    });

    testWidgets('shows all 13 ranks when isSelectingRank is true', (
      tester,
    ) async {
      final state = SessionBlocState.initial().copyWith(isSelectingRank: true);
      await tester.pumpWidget(buildSubject(state));
      await tester.pumpAndSettle();

      expect(find.text('SELECT ROUND RANK'), findsOneWidget);
      expect(find.text('A'), findsOneWidget);
      expect(find.text('K'), findsOneWidget);
      expect(find.text('Q'), findsOneWidget);
      expect(find.text('J'), findsOneWidget);
      expect(find.text('10'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('CONFIRM SELECTION'), findsNothing);
    });

    testWidgets('tapping rank dispatches RankStaged', (tester) async {
      final state = SessionBlocState.initial().copyWith(isSelectingRank: true);
      await tester.pumpWidget(buildSubject(state));
      await tester.pumpAndSettle();

      await tester.tap(find.text('A'));
      await tester.pump();

      verify(() => mockSessionBloc.add(const RankStaged(UnitRank.ace))).called(1);
    });

    testWidgets('shows CONFIRM SELECTION when rank is staged and dispatches toggle', (
      tester,
    ) async {
      final state = SessionBlocState.initial().copyWith(
        isSelectingRank: true,
        stagedRank: UnitRank.king,
      );
      await tester.pumpWidget(buildSubject(state));
      await tester.pumpAndSettle();

      expect(find.text('CONFIRM SELECTION'), findsOneWidget);

      await tester.tap(find.text('CONFIRM SELECTION'));
      await tester.pump();

      verify(
        () => mockSessionBloc.add(any(that: isA<RankSelectionToggleRequested>())),
      ).called(1);
    });
  });
}
