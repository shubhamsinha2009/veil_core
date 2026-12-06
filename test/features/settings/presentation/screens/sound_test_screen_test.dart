import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/constants/sound_assets.dart';
import 'package:veil_core/features/settings/presentation/screens/sound_test_screen.dart';

import '../../../../helpers/ui_test_harness.dart';

void main() {
  setUpAll(() async {
    await UiTestHarness.setUpAllHarness();
  });

  setUp(() {
    UiTestHarness.resetMocks();
  });

  group('SoundTestScreen', () {
    testWidgets(
      'renders music & SFX controls and triggers AudioService playBgm, stopBgm, and playSfx',
      (tester) async {
        UiTestHarness.setTestScreenSize(tester);

        await tester.pumpWidget(
          UiTestHarness.wrapWithApp(child: const SoundTestScreen()),
        );

        expect(find.text('Sound Test (Dev Tool)'), findsOneWidget);
        expect(find.text('Music / Ambience'), findsOneWidget);
        expect(find.text('Core SFX'), findsOneWidget);
        expect(find.text('UI & Feedback'), findsOneWidget);
        expect(find.text('Game Events'), findsOneWidget);

        // Play and stop Lobby Ambience
        await tester.tap(find.byIcon(Icons.play_arrow).first);
        await tester.tap(find.byIcon(Icons.stop).first);
        await tester.pump();

        verify(
          () => UiTestHarness.audioService.playBgm(SoundAssets.lobbyAmbience),
        ).called(1);
        verify(() => UiTestHarness.audioService.stopBgm()).called(1);

        // Trigger SFX buttons across sections
        await tester.tap(find.text('Card Flip'));
        await tester.tap(find.text('Button Tap'));
        await tester.ensureVisible(find.text('Challenge'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Challenge'));
        await tester.ensureVisible(find.text('Bluff Caught'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Bluff Caught'));
        await tester.pump();

        verify(
          () => UiTestHarness.audioService.playSfx(SoundAssets.cardFlip),
        ).called(1);
        verify(
          () => UiTestHarness.audioService.playSfx(SoundAssets.buttonTap),
        ).called(1);
        verify(
          () => UiTestHarness.audioService.playSfx(SoundAssets.challenge),
        ).called(1);
        verify(
          () => UiTestHarness.audioService.playSfx(SoundAssets.bluffCaught),
        ).called(1);
      },
    );
  });
}
