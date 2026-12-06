import 'package:bloc_test/bloc_test.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_messaging_platform_interface/firebase_messaging_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/core/data/repositories/auth_repository.dart';
import 'package:veil_core/core/di/service_locator.dart';
import 'package:veil_core/core/engine/data/handlers/websocket_session_handler.dart';
import 'package:veil_core/core/engine/domain/models/session_enums.dart';
import 'package:veil_core/core/navigation/app_router.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_bloc.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_event.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_state.dart';
import 'package:veil_core/core/services/navigation_service.dart';
import 'package:veil_core/core/services/notification_service.dart';
import 'package:veil_core/features/session/presentation/bloc/session_bloc.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';

const FirebaseOptions _testFirebaseOptions = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1234567890:android:abcdef123456',
  messagingSenderId: '1234567890',
  projectId: 'veil-core-test',
);

class MockFirebasePlatform extends Mock
    with MockPlatformInterfaceMixin
    implements FirebasePlatform {}

class FakeFirebaseAppPlatform extends FirebaseAppPlatform {
  FakeFirebaseAppPlatform()
    : super(defaultFirebaseAppName, _testFirebaseOptions);
}

class FakeFirebaseApp extends Fake implements FirebaseApp {}

class MockNotificationSettings extends Mock implements NotificationSettings {}

class FakeFirebaseMessagingPlatform extends Fake
    with MockPlatformInterfaceMixin
    implements FirebaseMessagingPlatform {
  NotificationSettings permissionSettings;
  RemoteMessage? initialMessage;
  String? tokenToReturn;
  int requestPermissionCalls = 0;
  int getTokenCalls = 0;

  FakeFirebaseMessagingPlatform({
    required this.permissionSettings,
    this.initialMessage,
    this.tokenToReturn,
  });

  @override
  FirebaseMessagingPlatform delegateFor({FirebaseApp? app}) => this;

  @override
  FirebaseMessagingPlatform setInitialValues({bool? isAutoInitEnabled}) => this;

  @override
  Stream<String> get onTokenRefresh => const Stream<String>.empty();

  @override
  Future<NotificationSettings> requestPermission({
    bool alert = true,
    bool announcement = false,
    bool badge = true,
    bool carPlay = false,
    bool criticalAlert = false,
    bool provisional = false,
    bool providesAppNotificationSettings = false,
    bool sound = true,
  }) async {
    requestPermissionCalls++;
    return permissionSettings;
  }

  @override
  Future<RemoteMessage?> getInitialMessage() async => initialMessage;

  @override
  Future<String?> getToken({
    String? vapidKey,
    String? serviceWorkerScriptPath,
  }) async {
    getTokenCalls++;
    return tokenToReturn;
  }

  @override
  void registerBackgroundMessageHandler(BackgroundMessageHandler handler) {}
}

class MockAppNotificationBloc
    extends MockBloc<AppNotificationEvent, AppNotificationState>
    implements AppNotificationBloc {}

class MockSessionBloc extends MockBloc<SessionEvent, SessionBlocState>
    implements SessionBloc {}

class MockWebSocketSessionHandler extends Mock
    implements WebSocketSessionHandler {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockNavigationService extends Mock implements NavigationService {}

class MockUser extends Mock implements User {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockFirebasePlatform firebasePlatform;
  late FakeFirebaseAppPlatform firebaseAppPlatform;
  late FakeFirebaseMessagingPlatform fakeMessagingPlatform;
  late MockNotificationSettings mockSettings;

  late MockAppNotificationBloc mockNotificationBloc;
  late MockSessionBloc mockSessionBloc;
  late MockWebSocketSessionHandler mockWsHandler;
  late MockAuthRepository mockAuthRepository;
  late MockNavigationService mockNavigationService;

  setUpAll(() async {
    registerFallbackValue(FakeFirebaseApp());
    registerFallbackValue(const DismissNotification());
    registerFallbackValue(const SessionResetRequested());

    await AppConfig.initialize(
      env: 'development',
      appName: 'Bluff',
      customServerUrl: 'ws://127.0.0.1:8080/ws',
      customApiUrl: 'http://127.0.0.1:8080/api',
    );
    AppConfig.instance.load();

    firebasePlatform = MockFirebasePlatform();
    firebaseAppPlatform = FakeFirebaseAppPlatform();

    when(() => firebasePlatform.apps).thenReturn([firebaseAppPlatform]);
    when(() => firebasePlatform.app(any())).thenReturn(firebaseAppPlatform);
    when(
      () => firebasePlatform.initializeApp(
        name: any(named: 'name'),
        options: any(named: 'options'),
      ),
    ).thenAnswer((_) async => firebaseAppPlatform);

    FirebasePlatform.instance = firebasePlatform;

    mockNotificationBloc = MockAppNotificationBloc();
    mockSessionBloc = MockSessionBloc();
    mockWsHandler = MockWebSocketSessionHandler();
    mockAuthRepository = MockAuthRepository();
    mockNavigationService = MockNavigationService();

    try {
      sl.notificationBloc = mockNotificationBloc;
    } catch (_) {}
    try {
      sl.sessionBloc = mockSessionBloc;
    } catch (_) {}
    try {
      sl.authRepository = mockAuthRepository;
    } catch (_) {}
    try {
      sl.navigationService = mockNavigationService;
    } catch (_) {}
    sl.webSocketSessionHandler = mockWsHandler;

    mockSettings = MockNotificationSettings();
    when(
      () => mockSettings.authorizationStatus,
    ).thenReturn(AuthorizationStatus.authorized);

    fakeMessagingPlatform = FakeFirebaseMessagingPlatform(
      permissionSettings: mockSettings,
      initialMessage: null,
      tokenToReturn: 'fcm-token-abc',
    );
    FirebaseMessagingPlatform.instance = fakeMessagingPlatform;
  });

  setUp(() {
    reset(mockNotificationBloc);
    reset(mockSessionBloc);
    reset(mockWsHandler);
    reset(mockAuthRepository);
    reset(mockNavigationService);

    mockSettings = MockNotificationSettings();
    when(
      () => mockSettings.authorizationStatus,
    ).thenReturn(AuthorizationStatus.authorized);

    fakeMessagingPlatform.permissionSettings = mockSettings;
    fakeMessagingPlatform.initialMessage = null;
    fakeMessagingPlatform.tokenToReturn = 'fcm-token-abc';
    fakeMessagingPlatform.requestPermissionCalls = 0;
    fakeMessagingPlatform.getTokenCalls = 0;

    when(() => mockWsHandler.setFcmToken(any())).thenReturn(null);
    when(
      () => mockWsHandler.connectionStatus,
    ).thenReturn(ConnectionStatus.connected);
    when(() => mockWsHandler.joinPrivateRoom(any())).thenAnswer((_) async {});
    when(
      () => mockWsHandler.connect(
        any(),
        any(),
        displayName: any(named: 'displayName'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => mockNavigationService.navigateTo(any()),
    ).thenAnswer((_) async => null);
    when(() => mockAuthRepository.currentUser).thenReturn(null);
  });

  group('NotificationService', () {
    test('initialize returns early without fetching token when permission is denied', () async {
      when(
        () => mockSettings.authorizationStatus,
      ).thenReturn(AuthorizationStatus.denied);

      final service = NotificationService();
      await service.initialize();

      expect(fakeMessagingPlatform.requestPermissionCalls, 1);
      expect(fakeMessagingPlatform.getTokenCalls, 0);
      verifyNever(() => mockWsHandler.setFcmToken(any()));
    });

    test('initialize forwards FCM token and dispatches foreground notification when authorized', () async {
      final service = NotificationService();
      await service.initialize();

      expect(fakeMessagingPlatform.requestPermissionCalls, 1);
      expect(fakeMessagingPlatform.getTokenCalls, 1);
      verify(() => mockWsHandler.setFcmToken('fcm-token-abc')).called(1);

      FirebaseMessagingPlatform.onMessage.add(
        const RemoteMessage(
          notification: RemoteNotification(
            title: 'Your Turn',
            body: 'Play your cards!',
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      verify(
        () => mockNotificationBloc.add(
          const ShowInfoNotification('Your Turn: Play your cards!'),
        ),
      ).called(1);
    });

    test('initialize proceeds and forwards FCM token when permission is provisional', () async {
      when(
        () => mockSettings.authorizationStatus,
      ).thenReturn(AuthorizationStatus.provisional);

      final service = NotificationService();
      await service.initialize();

      expect(fakeMessagingPlatform.requestPermissionCalls, 1);
      expect(fakeMessagingPlatform.getTokenCalls, 1);
      verify(() => mockWsHandler.setFcmToken('fcm-token-abc')).called(1);
    });

    test('handles initialMessage game_invite by reconnecting, joining room, and navigating to lobby', () async {
      final mockUser = MockUser();
      when(() => mockUser.displayName).thenReturn('PlayerOne');
      when(() => mockUser.getIdToken(true)).thenAnswer((_) async => 'fresh-jwt');
      when(() => mockAuthRepository.currentUser).thenReturn(mockUser);
      when(
        () => mockWsHandler.connectionStatus,
      ).thenReturn(ConnectionStatus.disconnected);

      fakeMessagingPlatform.initialMessage = const RemoteMessage(
        data: <String, dynamic>{'type': 'game_invite', 'roomId': 'ROOM99'},
      );

      final service = NotificationService();
      await service.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 600));

      verify(
        () => mockWsHandler.connect(
          AppConfig.instance.serverUrl,
          'fresh-jwt',
          displayName: 'PlayerOne',
        ),
      ).called(1);
      verify(() => mockWsHandler.joinPrivateRoom('ROOM99')).called(1);
      verify(
        () => mockSessionBloc.add(SessionHandlerSwapped(mockWsHandler)),
      ).called(1);
      verify(() => mockNavigationService.navigateTo(AppRouter.lobby)).called(1);
    });

    test('shows error notification when reconnect fails on notification tap', () async {
      final mockUser = MockUser();
      when(() => mockUser.displayName).thenReturn('PlayerOne');
      when(
        () => mockUser.getIdToken(true),
      ).thenThrow(Exception('Token refresh error'));
      when(() => mockAuthRepository.currentUser).thenReturn(mockUser);
      when(
        () => mockWsHandler.connectionStatus,
      ).thenReturn(ConnectionStatus.disconnected);

      fakeMessagingPlatform.initialMessage = const RemoteMessage(
        data: <String, dynamic>{'type': 'game_start'},
      );

      final service = NotificationService();
      await service.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 600));

      verify(
        () => mockNotificationBloc.add(
          const ShowErrorNotification('Failed to connect to server'),
        ),
      ).called(1);
      verifyNever(() => mockNavigationService.navigateTo(any()));
    });
  });
}
