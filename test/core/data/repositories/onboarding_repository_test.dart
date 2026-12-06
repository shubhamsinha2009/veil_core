import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:veil_core/core/data/repositories/onboarding_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OnboardingRepository', () {
    test('hasSeenIntro returns false by default and true after markIntroAsSeen', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final repository = OnboardingRepository(prefs);

      expect(repository.hasSeenIntro(), isFalse);

      await repository.markIntroAsSeen();

      expect(repository.hasSeenIntro(), isTrue);
      expect(prefs.getBool('has_seen_intro'), isTrue);

      final reloaded = OnboardingRepository(prefs);
      expect(reloaded.hasSeenIntro(), isTrue);
    });

    test('hasSeenIntro reflects pre-existing true preference value', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'has_seen_intro': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final repository = OnboardingRepository(prefs);

      expect(repository.hasSeenIntro(), isTrue);
    });
  });
}
