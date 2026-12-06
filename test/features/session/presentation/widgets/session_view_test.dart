import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/core/engine/engine.dart';
import 'package:veil_core/features/game/presentation/widgets/chat_widget.dart';
import 'package:veil_core/features/game/presentation/widgets/emoji_picker.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';
import 'package:veil_core/features/session/presentation/handlers/navigation_handler.dart';
import 'package:veil_core/features/session/presentation/managers/card_animation_manager.dart';
import 'package:veil_core/features/session/presentation/managers/turn_popup_manager.dart';
import 'package:veil_core/features/session/presentation/widgets/game_table_view.dart';
import 'package:veil_core/features/session/presentation/widgets/game_win_overlay.dart';
import 'package:veil_core/features/session/presentation/widgets/opponent_row.dart';
import 'package:veil_core/features/session/presentation/widgets/rank_selector_modal.dart';
import 'package:veil_core/features/session/presentation/widgets/session_bottom_controls.dart';
import 'package:veil_core/features/session/presentation/widgets/session_staging_area.dart';
import 'package:veil_core/features/session/presentation/widgets/session_top_bar.dart';
import 'package:veil_core/features/session/presentation/widgets/session_view.dart';
import 'package:veil_core/features/voice/presentation/widgets/voice_overlay.dart';

import '../../../../helpers/session_ui_test_harness.dart';

void main() {
  late MockSessionBloc mockSessionBloc;

  setUpAll(() async {
    await initSessionUiTestHarness();
  });

  setUp(() {
    resetSessionUiTestMocks();
    mockSessionBloc = MockSessionBloc();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    await mockSessionBloc.close();
  });

  Widget buildSubject({
    required SessionBlocState state,
    bool showChat = false,
    bool showEmoji = false,
    bool isWebSocket = false,
    VoidCallback? onToggleChat,
    VoidCallback? onToggleEmoji,
    void Function(bool)? onSetChatVisible,
    void Function(bool)? onSetEmojiVisible,
    Map<String, WidgetBuilder>? routes,
  }) {
    when(() => mockSessionBloc.state).thenReturn(state);

    final entryController = AnimationController(
      vsync: const TestVSync(),
      duration: const Duration(milliseconds: 300),
      value: 1.0,
    );
    final cardAnimations = CardAnimationManager(setState: (fn) => fn());
    cardAnimations.updateAvatarKeys(state);
    final turnPopups = TurnPopupManager(setState: (fn) => fn());

    addTearDown(() {
      turnPopups.dispose();
      cardAnimations.dispose();
      entryController.dispose();
    });

    return wrapSessionTestApp(
      sessionBloc: mockSessionBloc,
      routes: routes,
      child: Builder(
        builder: (context) {
          final navigation = NavigationHandler(
            context: context,
            setState: (fn) => fn(),
            cardAnimations: cardAnimations,
            turnPopups: turnPopups,
            activeEmojis: [],
            isWebSocket: () => isWebSocket,
          );

          return SessionView(
            state: state,
            visualState: state,
            entryController: entryController,
            cardAnimations: cardAnimations,
            turnPopups: turnPopups,
            navigation: navigation,
            activeEmojis: [],
            showChat: showChat,
            showEmoji: showEmoji,
            onToggleChat: onToggleChat ?? () {},
            onToggleEmoji: onToggleEmoji ?? () {},
            onSetChatVisible: onSetChatVisible ?? (_) {},
            onSetEmojiVisible: onSetEmojiVisible ?? (_) {},
          );
        },
      ),
    );
  }

  group('SessionView', () {
    testWidgets('renders gameplay layout in active player mode', (tester) async {
      setPhoneViewport(tester);
      final state = makeSessionBlocState();

      await tester.pumpWidget(buildSubject(state: state));
      await tester.pump();

      expect(find.byType(SessionTopBar), findsOneWidget);
      expect(find.byType(OpponentRow), findsOneWidget);
      expect(find.byType(GameTableView), findsOneWidget);
      expect(find.byType(SessionStagingArea), findsOneWidget);
      expect(find.byType(SessionBottomControls), findsOneWidget);
      expect(find.text('SPECTATING'), findsNothing);
      expect(find.byType(GameWinOverlay), findsNothing);
    });

    testWidgets(
      'renders SPECTATING label and hides player controls in spectator mode',
      (tester) async {
        setPhoneViewport(tester);
        AppConfig.instance.enableGameChat = true;
        final state = makeSessionBlocState(isSpectator: true);

        await tester.pumpWidget(buildSubject(state: state));
        await tester.pump();

        expect(find.text('SPECTATING'), findsOneWidget);
        expect(find.byType(SessionStagingArea), findsNothing);
        expect(find.byType(SessionBottomControls), findsNothing);
        expect(find.byIcon(Icons.emoji_emotions_outlined), findsNothing);
      },
    );

    testWidgets(
      'renders GameWinOverlay when phase is finished and handles HOME / PLAY AGAIN',
      (tester) async {
        setPhoneViewport(tester);
        final state = makeSessionBlocState(
          currentPhase: SessionPhase.finished,
          winnerId: 'me',
        );

        await tester.pumpWidget(
          buildSubject(
            state: state,
            routes: {
              '/home': (_) => const Scaffold(body: Text('Home Route')),
              '/bot_settings': (_) =>
                  const Scaffold(body: Text('Bot Settings Route')),
              '/matchmaking': (_) =>
                  const Scaffold(body: Text('Matchmaking Route')),
            },
          ),
        );
        await tester.pump(const Duration(milliseconds: 700));

        expect(find.byType(GameWinOverlay), findsOneWidget);
        expect(find.text('YOU WON!'), findsOneWidget);

        await tester.ensureVisible(find.text('PLAY AGAIN'));
        await tester.tap(find.text('PLAY AGAIN'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        verify(
          () => mockSessionBloc.add(const SessionResetRequested()),
        ).called(1);
        expect(find.text('Bot Settings Route'), findsOneWidget);
      },
    );

    testWidgets(
      'renders chat/emoji toggles and overlays when enableGameChat is true',
      (tester) async {
        setPhoneViewport(tester);
        AppConfig.instance.enableGameChat = true;
        var chatToggled = false;
        var emojiToggled = false;
        bool? chatVisible;
        bool? emojiVisible;

        final state = makeSessionBlocState();

        await tester.pumpWidget(
          buildSubject(
            state: state,
            showChat: true,
            showEmoji: true,
            onToggleChat: () => chatToggled = true,
            onToggleEmoji: () => emojiToggled = true,
            onSetChatVisible: (v) => chatVisible = v,
            onSetEmojiVisible: (v) => emojiVisible = v,
          ),
        );
        await tester.pump();

        expect(find.byType(ChatWidget), findsOneWidget);
        expect(find.byType(EmojiPicker), findsOneWidget);

        await tester.tap(find.byIcon(Icons.chat_bubble_outline));
        await tester.pump();
        expect(chatToggled, isTrue);

        await tester.tap(find.byIcon(Icons.emoji_emotions_outlined));
        await tester.pump();
        expect(emojiToggled, isTrue);

        await tester.tap(
          find.descendant(
            of: find.byType(EmojiPicker),
            matching: find.byIcon(Icons.close),
          ),
        );
        await tester.pump();
        expect(emojiVisible, isFalse);

        await tester.pumpWidget(
          buildSubject(
            state: state,
            showChat: true,
            showEmoji: false,
            onToggleChat: () => chatToggled = true,
            onToggleEmoji: () => emojiToggled = true,
            onSetChatVisible: (v) => chatVisible = v,
            onSetEmojiVisible: (v) => emojiVisible = v,
          ),
        );
        await tester.pump();

        await tester.tap(
          find.descendant(
            of: find.byType(ChatWidget),
            matching: find.byIcon(Icons.close),
          ),
        );
        await tester.pump();
        expect(chatVisible, isFalse);
      },
    );

    testWidgets(
      'shows RankSelectorModal when isSelectingRank is true and dispatches RankStaged',
      (tester) async {
        setPhoneViewport(tester);
        final state = makeSessionBlocState(
          isSelectingRank: true,
          lastMove: null,
        );

        await tester.pumpWidget(buildSubject(state: state));
        await tester.pump(const Duration(milliseconds: 450));

        expect(find.byType(RankSelectorModal), findsOneWidget);
        expect(find.text('SELECT ROUND RANK'), findsOneWidget);

        await tester.tap(
          find.descendant(
            of: find.byType(RankSelectorModal),
            matching: find.text('A'),
          ),
        );
        await tester.pump();

        verify(() => mockSessionBloc.add(const RankStaged(UnitRank.ace))).called(1);
      },
    );

    testWidgets(
      'does not mount VoiceOverlay when voiceSessionHandler is null even if enableVoiceChat is true',
      (tester) async {
        setPhoneViewport(tester);
        AppConfig.instance.enableVoiceChat = true;
        final state = makeSessionBlocState();

        await tester.pumpWidget(buildSubject(state: state));
        await tester.pump();

        expect(find.byType(VoiceOverlay), findsNothing);
      },
    );
  });
}
