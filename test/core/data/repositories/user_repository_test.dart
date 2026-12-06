import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/data/repositories/user_repository.dart';

class MockUser extends Mock implements User {}

void main() {
  group('UserRepository', () {
    test('syncUser completes cleanly and reads firebaseUser uid', () async {
      final repository = UserRepository();
      final mockUser = MockUser();
      when(() => mockUser.uid).thenReturn('user-uid-42');

      await expectLater(repository.syncUser(mockUser), completes);
      verify(() => mockUser.uid).called(1);
    });
  });
}
