import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/data/repositories/auth_repository.dart';

class MockFirebaseAuth extends Mock implements FirebaseAuth {}

class MockGoogleSignIn extends Mock implements GoogleSignIn {}

class MockGoogleSignInAccount extends Mock implements GoogleSignInAccount {}

class MockGoogleSignInAuthentication extends Mock
    implements GoogleSignInAuthentication {}

class MockUserCredential extends Mock implements UserCredential {}

class MockUser extends Mock implements User {}

class FakeAuthCredential extends Fake implements AuthCredential {}

void main() {
  late MockFirebaseAuth mockFirebaseAuth;
  late MockGoogleSignIn mockGoogleSignIn;
  late MockGoogleSignInAccount mockGoogleAccount;
  late MockGoogleSignInAuthentication mockGoogleAuth;
  late MockUserCredential mockUserCredential;
  late MockUser mockUser;
  late AuthRepository repository;

  setUpAll(() {
    registerFallbackValue(FakeAuthCredential());
  });

  setUp(() {
    mockFirebaseAuth = MockFirebaseAuth();
    mockGoogleSignIn = MockGoogleSignIn();
    mockGoogleAccount = MockGoogleSignInAccount();
    mockGoogleAuth = MockGoogleSignInAuthentication();
    mockUserCredential = MockUserCredential();
    mockUser = MockUser();

    when(() => mockGoogleSignIn.initialize()).thenAnswer((_) async {});
    when(
      () => mockGoogleSignIn.authenticate(),
    ).thenAnswer((_) async => mockGoogleAccount);
    when(() => mockGoogleSignIn.signOut()).thenAnswer((_) async {});
    when(() => mockGoogleAccount.authentication).thenReturn(mockGoogleAuth);
    when(() => mockGoogleAuth.idToken).thenReturn('google-id-token');

    when(() => mockFirebaseAuth.signOut()).thenAnswer((_) async {});
    when(
      () => mockFirebaseAuth.signInWithCredential(any()),
    ).thenAnswer((_) async => mockUserCredential);
    when(() => mockUserCredential.user).thenReturn(mockUser);
    when(() => mockUser.uid).thenReturn('uid-123');

    repository = AuthRepository(
      firebaseAuth: mockFirebaseAuth,
      googleSignIn: mockGoogleSignIn,
    );
  });

  group('AuthRepository', () {
    test('exposes authStateChanges and currentUser from FirebaseAuth', () async {
      when(() => mockFirebaseAuth.currentUser).thenReturn(mockUser);
      when(
        () => mockFirebaseAuth.authStateChanges(),
      ).thenAnswer((_) => Stream<User?>.value(mockUser));

      expect(repository.currentUser, mockUser);
      expect(await repository.authStateChanges.first, mockUser);
    });

    test('signInWithGoogle initializes GoogleSignIn, authenticates, and signs in with credential', () async {
      final result = await repository.signInWithGoogle();

      expect(result, mockUserCredential);
      verify(() => mockGoogleSignIn.initialize()).called(1);
      verify(() => mockGoogleSignIn.authenticate()).called(1);
      verify(() => mockFirebaseAuth.signInWithCredential(any())).called(1);
    });

    test('signInWithGoogle rethrows errors from authenticate', () async {
      when(
        () => mockGoogleSignIn.authenticate(),
      ).thenThrow(Exception('User canceled'));

      await expectLater(repository.signInWithGoogle(), throwsException);
    });

    test('signInSilently returns null when lightweight authentication returns null', () async {
      when(
        () => mockGoogleSignIn.attemptLightweightAuthentication(),
      ).thenReturn(null);

      final result = await repository.signInSilently();

      expect(result, isNull);
      verifyNever(() => mockFirebaseAuth.signInWithCredential(any()));
    });

    test('signInSilently returns null when lightweight future resolves to null', () async {
      when(
        () => mockGoogleSignIn.attemptLightweightAuthentication(),
      ).thenAnswer((_) async => null);

      final result = await repository.signInSilently();

      expect(result, isNull);
      verifyNever(() => mockFirebaseAuth.signInWithCredential(any()));
    });

    test('signInSilently returns UserCredential when lightweight authentication succeeds', () async {
      when(
        () => mockGoogleSignIn.attemptLightweightAuthentication(),
      ).thenAnswer((_) async => mockGoogleAccount);

      final result = await repository.signInSilently();

      expect(result, mockUserCredential);
      verify(() => mockFirebaseAuth.signInWithCredential(any())).called(1);
    });

    test('signInSilently catches exceptions and returns null', () async {
      when(
        () => mockGoogleSignIn.attemptLightweightAuthentication(),
      ).thenThrow(Exception('Silent auth unavailable'));

      final result = await repository.signInSilently();

      expect(result, isNull);
    });

    test('signOut initializes GoogleSignIn and signs out from both Firebase and Google', () async {
      await repository.signOut();

      verify(() => mockGoogleSignIn.initialize()).called(1);
      verify(() => mockFirebaseAuth.signOut()).called(1);
      verify(() => mockGoogleSignIn.signOut()).called(1);
    });

    test('reauthenticate does nothing when currentUser is null', () async {
      when(() => mockFirebaseAuth.currentUser).thenReturn(null);

      await repository.reauthenticate();

      verifyNever(() => mockGoogleSignIn.authenticate());
    });

    test('reauthenticate reauthenticates current user with Google credential', () async {
      when(() => mockFirebaseAuth.currentUser).thenReturn(mockUser);
      when(
        () => mockUser.reauthenticateWithCredential(any()),
      ).thenAnswer((_) async => mockUserCredential);

      await repository.reauthenticate();

      verify(() => mockUser.reauthenticateWithCredential(any())).called(1);
    });

    test('deleteAccount deletes user and signs out of Google', () async {
      when(() => mockFirebaseAuth.currentUser).thenReturn(mockUser);
      when(() => mockUser.delete()).thenAnswer((_) async {});

      await repository.deleteAccount();

      verify(() => mockUser.delete()).called(1);
      verify(() => mockGoogleSignIn.signOut()).called(1);
    });

    test('deleteAccount reauthenticates and retries delete on requires-recent-login', () async {
      var deleteAttempts = 0;
      when(() => mockFirebaseAuth.currentUser).thenReturn(mockUser);
      when(
        () => mockUser.reauthenticateWithCredential(any()),
      ).thenAnswer((_) async => mockUserCredential);
      when(() => mockUser.delete()).thenAnswer((_) async {
        deleteAttempts++;
        if (deleteAttempts == 1) {
          throw FirebaseAuthException(code: 'requires-recent-login');
        }
      });

      await repository.deleteAccount();

      verify(() => mockUser.reauthenticateWithCredential(any())).called(1);
      verify(() => mockUser.delete()).called(2);
      verify(() => mockGoogleSignIn.signOut()).called(1);
    });

    test('deleteAccount rethrows non-requires-recent-login FirebaseAuthException', () async {
      when(() => mockFirebaseAuth.currentUser).thenReturn(mockUser);
      when(() => mockUser.delete()).thenThrow(
        FirebaseAuthException(code: 'network-request-failed'),
      );

      await expectLater(
        repository.deleteAccount(),
        throwsA(isA<FirebaseAuthException>()),
      );
    });
  });
}
