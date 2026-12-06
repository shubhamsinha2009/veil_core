import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/domain/models/session_enums.dart';
import 'package:veil_core/features/session/presentation/screens/bot_settings_screen.dart';

import '../../../../helpers/session_ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await initSessionUiTestHarness();
  });

  setUp(() {
    resetSessionUiTestMocks();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  group('BotSettingsScreen', () {
    testWidgets(
      'renders default configuration sliders and all bot personalities',
      (tester) async {
        setPhoneViewport(tester);

        await tester.pumpWidget(
          wrapSessionTestApp(child: const BotSettingsScreen()),
        );
        await tester.pump();

        expect(find.text('BOT MATCH SETTINGS'), findsOneWidget);
        expect(find.text('Game Configuration'), findsOneWidget);
        expect(find.text('PLAYERS'), findsOneWidget);
        expect(find.text('5'), findsOneWidget);
        expect(find.text('BOT THINKING TIME'), findsOneWidget);
        expect(find.text('10s'), findsOneWidget);

        expect(find.text('Personalities in this Match'), findsOneWidget);
        expect(find.text('Rahul (Conservative)'), findsOneWidget);
        expect(find.text('Priya (Aggressive)'), findsOneWidget);
        expect(find.text('Soniya (The Ghost)'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Amit (Balanced)'),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Amit (Balanced)'), findsOneWidget);
        expect(find.text('START BATTLE'), findsOneWidget);
      },
    );

    testWidgets(
      'adjusts sliders, calls startBotMatch with selected settings, and navigates to /session',
      (tester) async {
        setPhoneViewport(tester);
        when(
          () => testWebSocketSessionHandler.connectionStatus,
        ).thenReturn(ConnectionStatus.connected);
        when(
          () => testWebSocketSessionHandler.startBotMatch(
            playerCount: any(named: 'playerCount'),
            thinkingTimeS: any(named: 'thinkingTimeS'),
          ),
        ).thenAnswer((_) async {});

        await tester.pumpWidget(
          wrapSessionTestApp(
            routes: {
              '/session': (_) => const Scaffold(body: Text('Session Route')),
            },
            child: const BotSettingsScreen(),
          ),
        );
        await tester.pump();

        final playersSlider = find.byType(Slider).first;
        final playersRect = tester.getRect(playersSlider);
        await tester.tapAt(Offset(playersRect.right - 24, playersRect.center.dy));
        await tester.pump();

        final timeSlider = find.byType(Slider).last;
        final timeRect = tester.getRect(timeSlider);
        await tester.tapAt(Offset(timeRect.left + 24, timeRect.center.dy));
        await tester.pump();

        expect(find.text('10'), findsOneWidget);
        expect(find.text('1s'), findsOneWidget);

        await tester.tap(find.text('START BATTLE'));
        await tester.pumpAndSettle();

        verify(
          () => testWebSocketSessionHandler.startBotMatch(
            playerCount: 10,
            thinkingTimeS: 1,
          ),
        ).called(1);
        expect(find.text('Session Route'), findsOneWidget);
      },
    );
  });
}
