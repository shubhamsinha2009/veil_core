import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/core/services/greeting_service.dart';

void main() {
  group('GreetingService', () {
    test('getTimeBasedGreeting returns greeting matching current hour of day', () {
      final service = GreetingService();
      final hour = DateTime.now().hour;
      final greeting = service.getTimeBasedGreeting();

      expect(
        greeting,
        anyOf('Good Morning', 'Good Afternoon', 'Good Evening'),
      );

      if (hour < 12) {
        expect(greeting, 'Good Morning');
      } else if (hour < 17) {
        expect(greeting, 'Good Afternoon');
      } else {
        expect(greeting, 'Good Evening');
      }
    });
  });
}
