import 'package:bloc_test/bloc_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/theme/colors.dart';
import 'package:veil_core/features/home/presentation/bloc/home_bloc.dart';
import 'package:veil_core/features/home/presentation/bloc/home_event.dart';
import 'package:veil_core/features/home/presentation/bloc/home_state.dart';
import 'package:veil_core/features/home/presentation/widgets/home_play_online_card.dart';
import 'package:veil_core/features/home/presentation/widgets/rejoin_game_dialog.dart';

class MockHomeBloc extends MockBloc<HomeEvent, HomeState> implements HomeBloc {}

class FakeHomeEvent extends Fake implements HomeEvent {}

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    registerFallbackValue(FakeHomeEvent());
  });

  group('HomePlayOnlineCard', () {
    late MockHomeBloc mockHomeBloc;
    late AppColorPalette palette;

    setUp(() {
      mockHomeBloc = MockHomeBloc();
      palette = AppColors.getPalette(AppThemeMode.classic);
    });

    Widget buildSubject({required bool hasActiveSession}) {
      return MaterialApp(
        home: Scaffold(
          body: BlocProvider<HomeBloc>.value(
            value: mockHomeBloc,
            child: HomePlayOnlineCard(
              palette: palette,
              hasActiveSession: hasActiveSession,
            ),
          ),
        ),
      );
    }

    testWidgets('shows PLAY ONLINE when no active session', (tester) async {
      await tester.pumpWidget(buildSubject(hasActiveSession: false));

      expect(find.text('PLAY ONLINE'), findsOneWidget);
      expect(find.text('GAME IN PROGRESS'), findsNothing);
      expect(find.text('RESUME GAME'), findsNothing);
    });

    testWidgets('shows RESUME GAME banner when active session exists', (
      tester,
    ) async {
      await tester.pumpWidget(buildSubject(hasActiveSession: true));

      expect(find.text('GAME IN PROGRESS'), findsOneWidget);
      expect(find.text('RESUME GAME'), findsOneWidget);
      expect(find.text('Tap to rejoin'), findsOneWidget);
    });

    testWidgets('dispatches HomePlayOnlineClicked when tapped', (tester) async {
      await tester.pumpWidget(buildSubject(hasActiveSession: false));

      await tester.tap(find.text('PLAY ONLINE'));
      await tester.pump();

      verify(
        () => mockHomeBloc.add(any(that: isA<HomePlayOnlineClicked>())),
      ).called(1);
    });
  });

  group('RejoinGameDialog', () {
    testWidgets('invokes onResume and closes dialog on Resume Game tap', (
      tester,
    ) async {
      var resumed = false;
      var startedNew = false;
      final palette = AppColors.getPalette(AppThemeMode.classic);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  RejoinGameDialog.show(
                    context: context,
                    palette: palette,
                    onResume: () => resumed = true,
                    onNewGame: () => startedNew = true,
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Active Game Found'), findsOneWidget);

      await tester.tap(find.text('Resume Game'));
      await tester.pumpAndSettle();

      expect(resumed, isTrue);
      expect(startedNew, isFalse);
      expect(find.text('Active Game Found'), findsNothing);
    });

    testWidgets('invokes onNewGame and closes dialog on New Game tap', (
      tester,
    ) async {
      var resumed = false;
      var startedNew = false;
      final palette = AppColors.getPalette(AppThemeMode.classic);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  RejoinGameDialog.show(
                    context: context,
                    palette: palette,
                    onResume: () => resumed = true,
                    onNewGame: () => startedNew = true,
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('New Game'));
      await tester.pumpAndSettle();

      expect(startedNew, isTrue);
      expect(resumed, isFalse);
      expect(find.text('Active Game Found'), findsNothing);
    });
  });
}
