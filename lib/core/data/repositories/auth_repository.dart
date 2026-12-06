import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import '../../utils/app_logger.dart';

class AuthRepository {
  FirebaseAuth? _firebaseAuthInstance;
  GoogleSignIn? _googleSignInInstance;
  bool _googleInitialized = false;

  AuthRepository({FirebaseAuth? firebaseAuth, GoogleSignIn? googleSignIn})
    : _firebaseAuthInstance = firebaseAuth,
      _googleSignInInstance = googleSignIn;

  FirebaseAuth get _firebaseAuth =>
      _firebaseAuthInstance ??= FirebaseAuth.instance;
  GoogleSignIn get _googleSignIn =>
      _googleSignInInstance ??= GoogleSignIn.instance;

  Future<void> _ensureGoogleInitialized() async {
    if (!_googleInitialized) {
      await _googleSignIn.initialize();
      _googleInitialized = true;
    }
  }

  Stream<User?> get authStateChanges => _firebaseAuth.authStateChanges();

  User? get currentUser => _firebaseAuth.currentUser;

  Future<String?> getIdToken({bool forceRefresh = false}) async {
    return _firebaseAuth.currentUser?.getIdToken(forceRefresh);
  }

  Future<UserCredential> signInWithGoogle() async {
    AppLogger.info('Auth: Starting Google Sign-In');
    try {
      await _ensureGoogleInitialized();
      final GoogleSignInAccount googleUser = await _googleSignIn.authenticate();
      final GoogleSignInAuthentication googleAuth = googleUser.authentication;
      final AuthCredential credential = GoogleAuthProvider.credential(
        idToken: googleAuth.idToken,
      );

      final result = await _firebaseAuth.signInWithCredential(credential);
      AppLogger.info(
        'Auth: Google Sign-In Success',
        data: {'uid': result.user?.uid},
      );
      return result;
    } catch (e) {
      AppLogger.error('Auth: Google Sign-In Failed', exception: e);
      rethrow;
    }
  }

  Future<UserCredential> signInAnonymously() async {
    AppLogger.info('Auth: Starting Anonymous/Guest Sign-In');
    try {
      final result = await _firebaseAuth.signInAnonymously();
      AppLogger.info(
        'Auth: Guest Sign-In Success',
        data: {'uid': result.user?.uid},
      );
      return result;
    } catch (e) {
      AppLogger.error('Auth: Guest Sign-In Failed', exception: e);
      rethrow;
    }
  }

  Future<UserCredential> linkWithGoogle() async {
    AppLogger.info('Auth: Linking Guest account with Google');
    final user = _firebaseAuth.currentUser;
    if (user == null) {
      return signInWithGoogle();
    }
    await _ensureGoogleInitialized();
    final GoogleSignInAccount googleUser = await _googleSignIn.authenticate();
    final GoogleSignInAuthentication googleAuth = googleUser.authentication;
    final AuthCredential credential = GoogleAuthProvider.credential(
      idToken: googleAuth.idToken,
    );
    try {
      return await user.linkWithCredential(credential);
    } on FirebaseAuthException catch (e) {
      if (e.code == 'credential-already-in-use') {
        return await _firebaseAuth.signInWithCredential(credential);
      }
      rethrow;
    }
  }

  Future<UserCredential?> signInSilently() async {
    AppLogger.info('Auth: Attempting Silent Sign-In');
    try {
      await _ensureGoogleInitialized();
      final future = _googleSignIn.attemptLightweightAuthentication();
      final GoogleSignInAccount? googleUser = future != null
          ? await future
          : null;
      if (googleUser == null) return null;

      final GoogleSignInAuthentication googleAuth = googleUser.authentication;
      final AuthCredential credential = GoogleAuthProvider.credential(
        idToken: googleAuth.idToken,
      );

      final result = await _firebaseAuth.signInWithCredential(credential);
      AppLogger.info(
        'Auth: Silent Sign-In Success',
        data: {'uid': result.user?.uid},
      );
      return result;
    } catch (e) {
      AppLogger.info('Auth: Silent Sign-In Failed/Not available');
      return null;
    }
  }

  Future<void> signOut() async {
    AppLogger.info('Auth: Signing out');
    await _ensureGoogleInitialized();
    await Future.wait([_firebaseAuth.signOut(), _googleSignIn.signOut()]);
  }

  Future<void> reauthenticate() async {
    final user = _firebaseAuth.currentUser;
    if (user == null) return;

    await _ensureGoogleInitialized();
    final GoogleSignInAccount googleUser = await _googleSignIn.authenticate();
    final GoogleSignInAuthentication googleAuth = googleUser.authentication;
    final AuthCredential credential = GoogleAuthProvider.credential(
      idToken: googleAuth.idToken,
    );

    await user.reauthenticateWithCredential(credential);
  }

  Future<void> deleteAccount() async {
    final user = _firebaseAuth.currentUser;
    if (user != null) {
      try {
        await user.delete();
        await _revokeGoogleGrant();
      } on FirebaseAuthException catch (e) {
        if (e.code == 'requires-recent-login') {
          await reauthenticate();
          await user.delete();
          await _revokeGoogleGrant();
        } else {
          rethrow;
        }
      }
    }
  }

  Future<void> _revokeGoogleGrant() async {
    await _ensureGoogleInitialized();
    try {
      await _googleSignIn.disconnect();
    } catch (_) {
      await _googleSignIn.signOut();
    }
  }
}
