import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import '../../../../core/data/data.dart';
import '../../../../core/repositories/session_repository.dart';
import '../../../../core/utils/error_messages.dart';
import '../../../../core/error/failure.dart' as f;
import 'auth_event.dart';
import 'auth_state.dart';
import '../../../../core/di/service_locator.dart' as di;

class AuthBloc extends Bloc<AuthEvent, AuthState> {
  final AuthRepository _authRepository;
  final UserRepository _userRepository;
  final SessionRepository _sessionRepository;
  StreamSubscription? _authStateSubscription;
  StreamSubscription? _statsSubscription;

  AuthBloc({
    required AuthRepository authRepository,
    required UserRepository userRepository,
    required SessionRepository sessionRepository,
  }) : _authRepository = authRepository,
       _userRepository = userRepository,
       _sessionRepository = sessionRepository,
       super(AuthInitial()) {
    on<AuthCheckRequested>(_onAuthCheckRequested);
    on<GoogleSignInRequested>(_onGoogleSignInRequested);
    on<GuestSignInRequested>(_onGuestSignInRequested);
    on<LinkGoogleAccountRequested>(_onLinkGoogleAccountRequested);
    on<SignOutRequested>(_onSignOutRequested);
    on<DeleteAccountRequested>(_onDeleteAccountRequested);
    on<AuthSilentSignInRequested>(_onAuthSilentSignInRequested);
    on<AuthStatsUpdated>(_onAuthStatsUpdated);

    _authStateSubscription = _authRepository.authStateChanges.listen((user) {
      if (!isClosed && user != null) {
        add(AuthCheckRequested());
      }
    });

    _statsSubscription = di.sl.webSocketSessionHandler.statsStream.listen((
      stats,
    ) {
      if (!isClosed) {
        add(AuthStatsUpdated(stats));
      }
    });
  }

  void _setCrashlyticsUserId(String uid) {
    if (!kDebugMode && Firebase.apps.isNotEmpty) {
      FirebaseCrashlytics.instance.setUserIdentifier(uid);
    }
  }

  Future<void> _onAuthCheckRequested(
    AuthCheckRequested event,
    Emitter<AuthState> emit,
  ) async {
    final user = _authRepository.currentUser;
    if (user != null) {
      _setCrashlyticsUserId(user.uid);
      await _userRepository.syncUser(user);
      emit(Authenticated(user));
    } else {
      emit(Unauthenticated());
    }
  }

  Future<void> _onGoogleSignInRequested(
    GoogleSignInRequested event,
    Emitter<AuthState> emit,
  ) async {
    emit(AuthLoading());
    try {
      await _authRepository.signInWithGoogle();
      final user = _authRepository.currentUser;
      if (user != null) {
        _setCrashlyticsUserId(user.uid);
        await _userRepository.syncUser(user);
        emit(Authenticated(user));
      } else {
        emit(Unauthenticated());
      }
    } on FirebaseAuthException catch (e) {
      f.Failure failure;
      switch (e.code) {
        case 'ERROR_ABORTED_BY_USER':
        case 'canceled':
          failure = const f.AuthFailure('Sign-in was cancelled.');
          break;
        case 'network-request-failed':
          failure = const f.NetworkFailure();
          break;
        case 'invalid-credential':
          failure = const f.AuthFailure('Invalid credentials. Try again.');
          break;
        case 'user-disabled':
          failure = const f.AuthFailure('This account has been disabled.');
          break;
        default:
          failure = f.AuthFailure(
            e.message ?? 'Sign-in failed. Please try again.',
          );
      }
      emit(AuthFailure(failure));
    } catch (e) {
      emit(AuthFailure(f.UnknownFailure(ErrorMessages.getFromException(e))));
    }
  }

  Future<void> _onGuestSignInRequested(
    GuestSignInRequested event,
    Emitter<AuthState> emit,
  ) async {
    emit(AuthLoading());
    try {
      final userCredential = await _authRepository.signInAnonymously();
      if (userCredential.user != null) {
        await _userRepository.syncUser(userCredential.user!);
        emit(Authenticated(userCredential.user!));
      } else {
        emit(
          const AuthFailure(
            f.AuthFailure('Guest sign-in failed. Please try again.'),
          ),
        );
      }
    } catch (e) {
      emit(AuthFailure(f.UnknownFailure(ErrorMessages.getFromException(e))));
    }
  }

  Future<void> _onLinkGoogleAccountRequested(
    LinkGoogleAccountRequested event,
    Emitter<AuthState> emit,
  ) async {
    final previousUid = _authRepository.currentUser?.uid;
    emit(AuthLoading());
    try {
      final userCredential = await _authRepository.linkWithGoogle();
      if (userCredential.user != null) {
        if (previousUid != null && previousUid != userCredential.user!.uid) {
          await _sessionRepository.disconnect();
        }
        await _userRepository.syncUser(userCredential.user!);
        emit(Authenticated(userCredential.user!));
      } else {
        emit(
          const AuthFailure(
            f.AuthFailure('Account linking failed. Please try again.'),
          ),
        );
        final stillSignedIn = _authRepository.currentUser;
        if (stillSignedIn != null) {
          emit(Authenticated(stillSignedIn));
        }
      }
    } catch (e) {
      emit(AuthFailure(f.UnknownFailure(ErrorMessages.getFromException(e))));
      final stillSignedIn = _authRepository.currentUser;
      if (stillSignedIn != null) {
        emit(Authenticated(stillSignedIn));
      }
    }
  }

  Future<void> _onAuthSilentSignInRequested(
    AuthSilentSignInRequested event,
    Emitter<AuthState> emit,
  ) async {
    // STARTUP FIX: Check if we are already authenticated via Firebase
    // This prevents this event (queued during AuthInitial) from clobbering
    // an Authenticated state established by a preceding AuthCheckRequested.
    final currentUser = _authRepository.currentUser;
    if (currentUser != null) {
      // Ensure data is synced, then confirm authentication
      _setCrashlyticsUserId(currentUser.uid);
      await _userRepository.syncUser(currentUser);
      emit(Authenticated(currentUser));
      return;
    }

    emit(AuthLoading());
    try {
      final userCredential = await _authRepository.signInSilently();
      if (userCredential?.user != null) {
        _setCrashlyticsUserId(userCredential!.user!.uid);
        await _userRepository.syncUser(userCredential.user!);
        emit(Authenticated(userCredential.user!));
      } else {
        emit(Unauthenticated());
      }
    } catch (e) {
      emit(Unauthenticated());
    }
  }

  Future<void> _onSignOutRequested(
    SignOutRequested event,
    Emitter<AuthState> emit,
  ) async {
    emit(AuthLoading());
    _setCrashlyticsUserId('');
    await _sessionRepository.disconnect();
    await _authRepository.signOut();
    emit(Unauthenticated());
  }

  Future<void> _onDeleteAccountRequested(
    DeleteAccountRequested event,
    Emitter<AuthState> emit,
  ) async {
    emit(AuthLoading());
    try {
      // 1. Re-authenticate first (non-anonymous users) so cancelling re-auth never deletes server data
      final currentUser = _authRepository.currentUser;
      if (currentUser == null || !currentUser.isAnonymous) {
        await _authRepository.reauthenticate();
      }

      final token = await _authRepository.getIdToken(forceRefresh: true);
      if (token == null || token.isEmpty) {
        throw Exception('Missing authentication token');
      }

      // 2. Delete backend data via authenticated HTTP DELETE /api/user and disconnect WS
      await _sessionRepository.deleteAccount(token);

      // 3. Delete Firebase user and revoke OAuth grant
      await _authRepository.deleteAccount();

      _setCrashlyticsUserId('');
      emit(Unauthenticated());
    } catch (e) {
      emit(AuthFailure(f.UnknownFailure(ErrorMessages.getFromException(e))));
      final stillSignedIn = _authRepository.currentUser;
      if (stillSignedIn != null) {
        emit(Authenticated(stillSignedIn));
      }
    }
  }

  void _onAuthStatsUpdated(AuthStatsUpdated event, Emitter<AuthState> emit) {
    if (state is Authenticated) {
      final currentState = state as Authenticated;
      emit(currentState.copyWith(stats: event.stats));
    }
  }

  @override
  Future<void> close() {
    _authStateSubscription?.cancel();
    _statsSubscription?.cancel();
    return super.close();
  }
}
