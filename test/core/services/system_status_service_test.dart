import 'dart:async';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/data/handlers/websocket_session_handler.dart';
import 'package:veil_core/core/engine/domain/models/session_enums.dart';
import 'package:veil_core/core/error/failure.dart' as f;
import 'package:veil_core/core/models/system_status.dart';
import 'package:veil_core/core/services/system_status_service.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_bloc.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_event.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_state.dart';

class MockWebSocketSessionHandler extends Mock
    implements WebSocketSessionHandler {}

class MockAuthBloc extends MockBloc<AuthEvent, AuthState> implements AuthBloc {}

class MockUser extends Mock implements User {}

void main() {
  late MockWebSocketSessionHandler mockSessionHandler;
  late MockAuthBloc mockAuthBloc;
  late StreamController<ConnectionStatus> connectionController;
  late StreamController<AuthState> authStateController;
  late ConnectionStatus currentConnectionStatus;
  late bool hasDnsLookup;

  setUpAll(() async {
    registerFallbackValue(AuthCheckRequested());
    hasDnsLookup = false;
    try {
      final result = await InternetAddress.lookup(
        'google.com',
      ).timeout(const Duration(seconds: 2));
      hasDnsLookup = result.isNotEmpty && result[0].rawAddress.isNotEmpty;
    } catch (_) {
      hasDnsLookup = false;
    }
  });

  setUp(() {
    mockSessionHandler = MockWebSocketSessionHandler();
    mockAuthBloc = MockAuthBloc();
    connectionController = StreamController<ConnectionStatus>.broadcast();
    authStateController = StreamController<AuthState>.broadcast();
    currentConnectionStatus = ConnectionStatus.connected;

    when(
      () => mockSessionHandler.connectionStatusStream,
    ).thenAnswer((_) => connectionController.stream);
    when(
      () => mockSessionHandler.connectionStatus,
    ).thenAnswer((_) => currentConnectionStatus);
  });

  tearDown(() async {
    await connectionController.close();
    await authStateController.close();
    await mockAuthBloc.close();
  });

  group('SystemStatusService', () {
    test('transitions across AuthInitial/AuthLoading -> syncing, AuthFailure -> authIssue, and Authenticated + connected -> healthy', () async {
      final mockUser = MockUser();
      whenListen(
        mockAuthBloc,
        authStateController.stream,
        initialState: AuthInitial(),
      );

      final service = SystemStatusService(
        sessionHandler: mockSessionHandler,
        authBloc: mockAuthBloc,
      );
      final emitted = <SystemStatusType>[];
      final sub = service.statusStream.listen((s) => emitted.add(s.type));
      addTearDown(sub.cancel);

      final initialSyncing = service.statusStream
          .firstWhere((s) => s.type == SystemStatusType.syncing)
          .timeout(const Duration(seconds: 4));
      await initialSyncing;
      expect(service.currentStatus.type, SystemStatusType.syncing);
      expect(emitted, contains(SystemStatusType.syncing));

      authStateController.add(AuthLoading());
      await Future<void>.delayed(Duration.zero);
      expect(service.currentStatus.type, SystemStatusType.syncing);

      final authIssueFuture = service.statusStream
          .firstWhere((s) => s.type == SystemStatusType.authIssue)
          .timeout(const Duration(seconds: 4));
      authStateController.add(const AuthFailure(f.AuthFailure('Expired')));
      await authIssueFuture;
      expect(service.currentStatus.type, SystemStatusType.authIssue);

      final healthyFuture = service.statusStream
          .firstWhere((s) => s.type == SystemStatusType.healthy)
          .timeout(const Duration(seconds: 4));
      authStateController.add(Authenticated(mockUser));
      await healthyFuture;
      expect(service.currentStatus.type, SystemStatusType.healthy);

      expect(
        emitted,
        containsAllInOrder([
          SystemStatusType.syncing,
          SystemStatusType.authIssue,
          SystemStatusType.healthy,
        ]),
      );

      service.dispose();
    });

    test('maps connecting, reconnecting, failed, and connected WebSocket statuses', () async {
      final mockUser = MockUser();
      currentConnectionStatus = ConnectionStatus.connecting;
      whenListen(
        mockAuthBloc,
        authStateController.stream,
        initialState: Authenticated(mockUser),
      );

      final service = SystemStatusService(
        sessionHandler: mockSessionHandler,
        authBloc: mockAuthBloc,
      );

      final initialType = hasDnsLookup
          ? SystemStatusType.syncing
          : SystemStatusType.noInternet;
      final initialStatus = service.statusStream
          .firstWhere((s) => s.type == initialType)
          .timeout(const Duration(seconds: 4));
      await initialStatus;
      expect(service.currentStatus.type, initialType);

      if (hasDnsLookup) {
        final reconnectingStatus = service.statusStream
            .firstWhere((s) => s.type == SystemStatusType.reconnecting)
            .timeout(const Duration(seconds: 4));
        currentConnectionStatus = ConnectionStatus.reconnecting;
        connectionController.add(ConnectionStatus.reconnecting);
        await reconnectingStatus;
        expect(service.currentStatus.type, SystemStatusType.reconnecting);

        final serverDownStatus = service.statusStream
            .firstWhere((s) => s.type == SystemStatusType.serverDown)
            .timeout(const Duration(seconds: 4));
        currentConnectionStatus = ConnectionStatus.failed;
        connectionController.add(ConnectionStatus.failed);
        await serverDownStatus;
        expect(service.currentStatus.type, SystemStatusType.serverDown);
      } else {
        currentConnectionStatus = ConnectionStatus.reconnecting;
        connectionController.add(ConnectionStatus.reconnecting);
        await Future<void>.delayed(Duration.zero);
        expect(service.currentStatus.type, SystemStatusType.noInternet);

        currentConnectionStatus = ConnectionStatus.failed;
        connectionController.add(ConnectionStatus.failed);
        await Future<void>.delayed(Duration.zero);
        expect(service.currentStatus.type, SystemStatusType.noInternet);
      }

      // Transition back to healthy before dispose so any internal sync timer is cancelled
      final healthyStatus = service.statusStream
          .firstWhere((s) => s.type == SystemStatusType.healthy)
          .timeout(const Duration(seconds: 4));
      currentConnectionStatus = ConnectionStatus.connected;
      connectionController.add(ConnectionStatus.connected);
      await healthyStatus;
      expect(service.currentStatus.type, SystemStatusType.healthy);

      service.dispose();
    });

    test('dispose closes statusStream and cancels subscriptions cleanly', () async {
      final mockUser = MockUser();
      whenListen(
        mockAuthBloc,
        authStateController.stream,
        initialState: Authenticated(mockUser),
      );

      final service = SystemStatusService(
        sessionHandler: mockSessionHandler,
        authBloc: mockAuthBloc,
      );

      var streamDone = false;
      final doneCompleter = Completer<void>();
      final sub = service.statusStream.listen(
        (_) {},
        onDone: () {
          streamDone = true;
          if (!doneCompleter.isCompleted) {
            doneCompleter.complete();
          }
        },
      );
      addTearDown(sub.cancel);

      await Future<void>.delayed(Duration.zero);
      service.dispose();
      await doneCompleter.future.timeout(const Duration(seconds: 4));

      expect(streamDone, isTrue);
      expect(connectionController.hasListener, isFalse);
      authStateController.add(Unauthenticated());
      await Future<void>.delayed(Duration.zero);
    });
  });
}
