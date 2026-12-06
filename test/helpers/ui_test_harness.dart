import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mocktail/mocktail.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/core/data/repositories/auth_repository.dart';
import 'package:veil_core/core/data/repositories/onboarding_repository.dart';
import 'package:veil_core/core/data/repositories/user_repository.dart';
import 'package:veil_core/core/di/service_locator.dart';
import 'package:veil_core/core/engine/data/handlers/websocket_session_handler.dart';
import 'package:veil_core/core/engine/domain/handlers/game_session_handler.dart';
import 'package:veil_core/core/engine/domain/handlers/voice_session_handler.dart';
import 'package:veil_core/core/engine/domain/models/room_event.dart';
import 'package:veil_core/core/engine/domain/models/session_enums.dart';
import 'package:veil_core/core/engine/domain/models/session_state.dart';
import 'package:veil_core/core/error/failure.dart' show Failure;
import 'package:veil_core/core/models/system_status.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_bloc.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_event.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_state.dart';
import 'package:veil_core/core/repositories/session_repository.dart';
import 'package:veil_core/core/services/audio/audio_service_interface.dart';
import 'package:veil_core/core/services/greeting_service.dart';
import 'package:veil_core/core/services/navigation_service.dart';
import 'package:veil_core/core/services/storage_service.dart';
import 'package:veil_core/core/services/system_status_service.dart';
import 'package:veil_core/core/theme/app_theme.dart';
import 'package:veil_core/core/theme/bloc/theme_bloc.dart';
import 'package:veil_core/core/theme/bloc/theme_event.dart';
import 'package:veil_core/core/theme/bloc/theme_state.dart';
import 'package:veil_core/core/theme/colors.dart';
import 'package:veil_core/features/admin/data/admin_repository.dart';
import 'package:veil_core/features/admin/presentation/bloc/admin_bloc.dart';
import 'package:veil_core/features/auth/domain/models/user_stats.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_bloc.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_event.dart';
import 'package:veil_core/features/auth/presentation/bloc/auth_state.dart';
import 'package:veil_core/features/challenges/presentation/bloc/challenges_bloc.dart';
import 'package:veil_core/features/home/presentation/bloc/home_bloc.dart';
import 'package:veil_core/features/home/presentation/bloc/home_event.dart';
import 'package:veil_core/features/home/presentation/bloc/home_state.dart';
import 'package:veil_core/features/matchmaking/presentation/bloc/matchmaking_bloc.dart';
import 'package:veil_core/features/matchmaking/presentation/bloc/matchmaking_event.dart';
import 'package:veil_core/features/matchmaking/presentation/bloc/matchmaking_state.dart';
import 'package:veil_core/features/profile/data/repositories/profile_repository.dart';
import 'package:veil_core/features/profile/domain/models/match_history_item.dart';
import 'package:veil_core/features/profile/presentation/bloc/profile_bloc.dart';
import 'package:veil_core/features/profile/presentation/bloc/profile_event.dart';
import 'package:veil_core/features/profile/presentation/bloc/profile_state.dart';
import 'package:veil_core/features/session/presentation/bloc/session_bloc.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';
import 'package:veil_core/features/social/domain/models/friend_record.dart';
import 'package:veil_core/features/voice/presentation/bloc/voice_bloc.dart';

// --- Mock Repositories & Services ---
class MockAuthRepository extends Mock implements AuthRepository {}

class MockUserRepository extends Mock implements UserRepository {}

class MockOnboardingRepository extends Mock implements OnboardingRepository {}

class MockSessionRepository extends Mock implements SessionRepository {}

class MockProfileRepository extends Mock implements ProfileRepository {}

class MockAdminRepository extends Mock implements AdminRepository {}

class MockStorageService extends Mock implements StorageService {}

class MockAudioService extends Mock implements AudioService {}

class MockSystemStatusService extends Mock implements SystemStatusService {}

class MockGreetingService extends Mock implements GreetingService {}

class MockNavigationService extends Mock implements NavigationService {}

class MockWebSocketSessionHandler extends Mock
    implements WebSocketSessionHandler {}

class MockGameSessionHandler extends Mock implements GameSessionHandler {}

class MockVoiceSessionHandler extends Mock implements VoiceSessionHandler {}

class MockUser extends Mock implements User {}

// --- Mock BLoCs ---
class MockAuthBloc extends MockBloc<AuthEvent, AuthState> implements AuthBloc {}

class MockThemeBloc extends MockBloc<ThemeEvent, ThemeState>
    implements ThemeBloc {}

class MockSessionBloc extends MockBloc<SessionEvent, SessionBlocState>
    implements SessionBloc {}

class MockAppNotificationBloc
    extends MockBloc<AppNotificationEvent, AppNotificationState>
    implements AppNotificationBloc {}

class MockHomeBloc extends MockBloc<HomeEvent, HomeState> implements HomeBloc {}

class MockProfileBloc extends MockBloc<ProfileEvent, ProfileState>
    implements ProfileBloc {}

class MockChallengesBloc extends MockBloc<ChallengesEvent, ChallengesState>
    implements ChallengesBloc {}

class MockAdminBloc extends MockBloc<AdminEvent, AdminState>
    implements AdminBloc {}

class MockVoiceBloc extends MockBloc<VoiceEvent, VoiceState>
    implements VoiceBloc {}

class MockMatchmakingBloc extends MockBloc<MatchmakingEvent, MatchmakingState>
    implements MatchmakingBloc {}

// --- Firebase Platform Interface Mocks ---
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

class MockFirebaseAuthPlatform extends Mock
    with MockPlatformInterfaceMixin
    implements FirebaseAuthPlatform {}

class MockUserPlatform extends Mock
    with MockPlatformInterfaceMixin
    implements UserPlatform {}

class FakeUserMetadata extends Fake implements UserMetadata {
  @override
  DateTime? get creationTime => DateTime(2025, 1, 1);

  @override
  DateTime? get lastSignInTime => DateTime(2025, 1, 2);
}

class FakeAudioSettings extends Fake implements AudioSettings {}

class UiTestHarness {
  static bool _initialized = false;

  static late final MockAuthRepository authRepository;
  static late final MockUserRepository userRepository;
  static late final MockOnboardingRepository onboardingRepository;
  static late final MockSessionRepository sessionRepository;
  static late final MockProfileRepository profileRepository;
  static late final MockAdminRepository adminRepository;
  static late final MockStorageService storageService;
  static late final MockAudioService audioService;
  static late final MockSystemStatusService systemStatusService;
  static late final MockGreetingService greetingService;
  static late final MockNavigationService navigationService;
  static late final MockWebSocketSessionHandler webSocketSessionHandler;
  static late final MockGameSessionHandler gameSessionHandler;
  static late final MockVoiceSessionHandler voiceSessionHandler;
  static late final MockAppNotificationBloc slNotificationBloc;
  static late final MockSessionBloc slSessionBloc;

  static late final MockFirebasePlatform firebasePlatform;
  static late final FakeFirebaseAppPlatform firebaseAppPlatform;
  static late final MockFirebaseAuthPlatform firebaseAuthPlatform;

  static final List<String> splashMethodCalls = <String>[];
  static final List<String> launchedUrls = <String>[];

  static Future<void> setUpAllHarness() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues(<String, Object>{});

    if (!_initialized) {
      _initialized = true;

      registerFallbackValue(FakeFirebaseApp());
      registerFallbackValue(FakeAudioSettings());
      registerFallbackValue(AppThemeMode.classic);
      registerFallbackValue(AuthCheckRequested());
      registerFallbackValue(ThemeLoadRequested());
      registerFallbackValue(const SessionResetRequested());
      registerFallbackValue(const DismissNotification());

      await AppConfig.initialize(
        env: 'development',
        appName: 'Bluff',
        customServerUrl: 'ws://localhost:8080/ws',
        customApiUrl: 'http://localhost:8080/api',
      );
      AppConfig.instance.load();

      _setupPlatformChannelMocks();
      _setupFirebaseMocks();

      authRepository = MockAuthRepository();
      userRepository = MockUserRepository();
      onboardingRepository = MockOnboardingRepository();
      sessionRepository = MockSessionRepository();
      profileRepository = MockProfileRepository();
      adminRepository = MockAdminRepository();
      storageService = MockStorageService();
      audioService = MockAudioService();
      systemStatusService = MockSystemStatusService();
      greetingService = MockGreetingService();
      navigationService = MockNavigationService();
      webSocketSessionHandler = MockWebSocketSessionHandler();
      gameSessionHandler = MockGameSessionHandler();
      voiceSessionHandler = MockVoiceSessionHandler();
      slNotificationBloc = MockAppNotificationBloc();
      slSessionBloc = MockSessionBloc();

      try {
        sl.authRepository = authRepository;
      } catch (_) {}
      try {
        sl.userRepository = userRepository;
      } catch (_) {}
      try {
        sl.onboardingRepository = onboardingRepository;
      } catch (_) {}
      try {
        sl.sessionRepository = sessionRepository;
      } catch (_) {}
      try {
        sl.profileRepository = profileRepository;
      } catch (_) {}
      try {
        sl.adminRepository = adminRepository;
      } catch (_) {}
      try {
        sl.storageService = storageService;
      } catch (_) {}
      try {
        sl.audioService = audioService;
      } catch (_) {}
      try {
        sl.systemStatusService = systemStatusService;
      } catch (_) {}
      try {
        sl.greetingService = greetingService;
      } catch (_) {}
      try {
        sl.navigationService = navigationService;
      } catch (_) {}
      try {
        sl.gameSessionHandler = gameSessionHandler;
      } catch (_) {}
      try {
        sl.voiceSessionHandler = voiceSessionHandler;
      } catch (_) {}
      try {
        sl.notificationBloc = slNotificationBloc;
      } catch (_) {}
      try {
        sl.sessionBloc = slSessionBloc;
      } catch (_) {}
      sl.webSocketSessionHandler = webSocketSessionHandler;
    }

    resetMocks();
  }

  static void _setupPlatformChannelMocks() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (call) async => <String>['wifi'],
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      (call) async => null,
    );

    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers.global'),
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers'),
      (call) async => <String, dynamic>{'playerId': 'test-player-id'},
    );

    messenger.setMockMethodCallHandler(
      const MethodChannel('flutter_native_splash'),
      (call) async {
        splashMethodCalls.add(call.method);
        return null;
      },
    );

    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/package_info'),
      (call) async => <String, dynamic>{
        'appName': 'Bluff',
        'packageName': 'com.veil.core',
        'version': '2.4.1',
        'buildNumber': '890',
        'buildSignature': '',
      },
    );

    Future<dynamic> handleUrlLauncher(MethodCall call) async {
      if (call.method == 'canLaunch') {
        return true;
      }
      if (call.method == 'launch' || call.method == 'launchUrl') {
        final args = call.arguments;
        if (args is Map && args['url'] is String) {
          launchedUrls.add(args['url'] as String);
        }
        return true;
      }
      return true;
    }

    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      handleUrlLauncher,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher_linux'),
      handleUrlLauncher,
    );
  }

  static void _setupFirebaseMocks() {
    firebasePlatform = MockFirebasePlatform();
    firebaseAppPlatform = FakeFirebaseAppPlatform();
    firebaseAuthPlatform = MockFirebaseAuthPlatform();

    when(() => firebasePlatform.apps).thenReturn([firebaseAppPlatform]);
    when(() => firebasePlatform.app(any())).thenReturn(firebaseAppPlatform);
    when(
      () => firebasePlatform.initializeApp(
        name: any(named: 'name'),
        options: any(named: 'options'),
      ),
    ).thenAnswer((_) async => firebaseAppPlatform);

    FirebasePlatform.instance = firebasePlatform;

    when(
      // ignore: invalid_use_of_protected_member
      () => firebaseAuthPlatform.delegateFor(app: any(named: 'app')),
    ).thenReturn(firebaseAuthPlatform);
    when(
      // ignore: invalid_use_of_protected_member
      () => firebaseAuthPlatform.setInitialValues(
        currentUser: any(named: 'currentUser'),
        languageCode: any(named: 'languageCode'),
      ),
    ).thenReturn(firebaseAuthPlatform);
    when(() => firebaseAuthPlatform.currentUser).thenReturn(null);
    when(
      () => firebaseAuthPlatform.authStateChanges(),
    ).thenAnswer((_) => const Stream<UserPlatform?>.empty());
    when(
      () => firebaseAuthPlatform.idTokenChanges(),
    ).thenAnswer((_) => const Stream<UserPlatform?>.empty());
    when(
      () => firebaseAuthPlatform.userChanges(),
    ).thenAnswer((_) => const Stream<UserPlatform?>.empty());

    FirebaseAuthPlatform.instance = firebaseAuthPlatform;
  }

  static MockUserPlatform createMockUserPlatform({
    String uid = 'test-uid',
    String? displayName = 'Test Player',
    String? email = 'test@example.com',
    String? photoURL,
    String token = 'mock-id-token',
  }) {
    final user = MockUserPlatform();
    when(() => user.uid).thenReturn(uid);
    when(() => user.displayName).thenReturn(displayName);
    when(() => user.email).thenReturn(email);
    when(() => user.photoURL).thenReturn(photoURL);
    when(() => user.isAnonymous).thenReturn(false);
    when(() => user.isEmailVerified).thenReturn(true);
    when(() => user.metadata).thenReturn(FakeUserMetadata());
    when(() => user.getIdToken(any())).thenAnswer((_) async => token);
    return user;
  }

  static void setMockFirebaseUser(MockUserPlatform? user) {
    when(() => firebaseAuthPlatform.currentUser).thenReturn(user);
  }

  static MockUser createMockAuthUser({
    String uid = 'test-uid',
    String? displayName = 'Test Player',
    String? email = 'test@example.com',
    String? photoURL,
  }) {
    final user = MockUser();
    when(() => user.uid).thenReturn(uid);
    when(() => user.displayName).thenReturn(displayName);
    when(() => user.email).thenReturn(email);
    when(() => user.photoURL).thenReturn(photoURL);
    return user;
  }

  static void resetMocks() {
    splashMethodCalls.clear();
    launchedUrls.clear();
    setMockFirebaseUser(null);

    AppConfig.instance.isAdmin = false;
    AppConfig.instance.adminUids = <String>[];
    AppConfig.instance.enableAdminDashboard = true;
    AppConfig.instance.enableVoiceChat = false;
    AppConfig.instance.enableDailyChallenges = false;
    AppConfig.instance.enableTournaments = false;
    AppConfig.instance.enableBotPlayers = true;
    AppConfig.instance.enableInnerCircle = false;
    AppConfig.instance.enableGlobalRankings = false;
    AppConfig.instance.enableEliteDecks = false;
    AppConfig.instance.enableGameChat = false;

    sl.webSocketSessionHandler = webSocketSessionHandler;

    reset(authRepository);
    reset(userRepository);
    reset(onboardingRepository);
    reset(sessionRepository);
    reset(profileRepository);
    reset(adminRepository);
    reset(storageService);
    reset(audioService);
    reset(systemStatusService);
    reset(greetingService);
    reset(navigationService);
    reset(webSocketSessionHandler);
    reset(gameSessionHandler);
    reset(voiceSessionHandler);
    reset(slNotificationBloc);
    reset(slSessionBloc);

    // Default AuthRepository stubs
    when(() => authRepository.currentUser).thenReturn(null);
    when(
      () => authRepository.authStateChanges,
    ).thenAnswer((_) => const Stream<User?>.empty());

    // Default OnboardingRepository stubs
    when(() => onboardingRepository.hasSeenIntro()).thenReturn(false);
    when(() => onboardingRepository.markIntroAsSeen()).thenAnswer((_) async {});

    // Default AudioService stubs
    when(() => audioService.isInitialized).thenReturn(true);
    when(() => audioService.playBgm(any())).thenAnswer((_) async {});
    when(() => audioService.stopBgm()).thenAnswer((_) async {});
    when(() => audioService.pauseBgm()).thenAnswer((_) async {});
    when(() => audioService.resumeBgm()).thenAnswer((_) async {});
    when(() => audioService.playSfx(any())).thenAnswer((_) async {});
    when(() => audioService.updateVolumes(any())).thenAnswer((_) async {});

    // Default GreetingService & SystemStatusService stubs
    when(() => greetingService.getTimeBasedGreeting()).thenReturn('Good Morning');
    when(
      () => systemStatusService.statusStream,
    ).thenAnswer((_) => const Stream<SystemStatus>.empty());
    when(
      () => systemStatusService.currentStatus,
    ).thenReturn(SystemStatus.healthy());
    when(() => systemStatusService.refresh()).thenAnswer((_) async {});

    // Default StorageService stubs
    when(() => storageService.getInt(any())).thenReturn(null);
    when(() => storageService.getBool(any())).thenReturn(null);
    when(() => storageService.getString(any())).thenReturn(null);
    when(
      () => storageService.setInt(any(), any()),
    ).thenAnswer((_) async => true);
    when(
      () => storageService.setBool(any(), any()),
    ).thenAnswer((_) async => true);
    when(
      () => storageService.setString(any(), any()),
    ).thenAnswer((_) async => true);

    // Default ProfileRepository stubs
    when(
      () => profileRepository.myMatchHistoryStream,
    ).thenAnswer((_) => const Stream<List<MatchHistoryItem>>.empty());
    when(
      () => profileRepository.fetchMyMatchHistory(),
    ).thenAnswer((_) async {});

    // Default WebSocketSessionHandler stubs
    when(
      () => webSocketSessionHandler.connectionStatus,
    ).thenReturn(ConnectionStatus.disconnected);
    when(
      () => webSocketSessionHandler.connectionStatusStream,
    ).thenAnswer((_) => const Stream<ConnectionStatus>.empty());
    when(
      () => webSocketSessionHandler.sessionStateStream,
    ).thenAnswer((_) => const Stream<SessionState>.empty());
    when(
      () => webSocketSessionHandler.currentSessionState,
    ).thenReturn(SessionState.initial());
    when(
      () => webSocketSessionHandler.currentState,
    ).thenReturn(SessionState.initial());
    when(
      () => webSocketSessionHandler.eventStream,
    ).thenAnswer((_) => const Stream<SessionEventType>.empty());
    when(
      () => webSocketSessionHandler.roomEventStream,
    ).thenAnswer((_) => const Stream<RoomEvent>.empty());
    when(
      () => webSocketSessionHandler.errorStream,
    ).thenAnswer((_) => const Stream<Failure>.empty());
    when(
      () => webSocketSessionHandler.statsStream,
    ).thenAnswer((_) => const Stream<UserStats>.empty());
    when(
      () => webSocketSessionHandler.leaderboardStream,
    ).thenAnswer((_) => const Stream<List<UserStats>>.empty());
    when(
      () => webSocketSessionHandler.friendsStream,
    ).thenAnswer((_) => const Stream<List<FriendRecord>>.empty());
    when(
      () => webSocketSessionHandler.chatStream,
    ).thenAnswer((_) => const Stream<Map<String, dynamic>>.empty());
    when(() => webSocketSessionHandler.lastStats).thenReturn(null);
    when(() => webSocketSessionHandler.currentFriends).thenReturn(const []);
    when(() => webSocketSessionHandler.typingStatus).thenReturn(const {});
    when(() => webSocketSessionHandler.lastMove).thenReturn(null);
    when(() => webSocketSessionHandler.isRevealingBluff).thenReturn(false);
    when(() => webSocketSessionHandler.pNames).thenReturn(const {});
    when(() => webSocketSessionHandler.gameLog).thenReturn(const []);
    when(() => webSocketSessionHandler.activeEventActorId).thenReturn(null);
    when(() => webSocketSessionHandler.lastCountClaimed).thenReturn(0);
    when(
      () => webSocketSessionHandler.lastEventType,
    ).thenReturn(SessionEventType.none);
    when(() => webSocketSessionHandler.lastEventTimestamp).thenReturn(0);
    when(
      () => webSocketSessionHandler.connect(
        any(),
        any(),
        displayName: any(named: 'displayName'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => webSocketSessionHandler.createPrivateRoom(
        roomName: any(named: 'roomName'),
        password: any(named: 'password'),
        maxPlayers: any(named: 'maxPlayers'),
        bootAmount: any(named: 'bootAmount'),
        voiceChat: any(named: 'voiceChat'),
        spectatorMode: any(named: 'spectatorMode'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => webSocketSessionHandler.joinPrivateRoom(
        any(),
        password: any(named: 'password'),
        isSpectator: any(named: 'isSpectator'),
      ),
    ).thenAnswer((_) async {});
    when(() => webSocketSessionHandler.resetGameSession()).thenReturn(null);
    when(() => webSocketSessionHandler.joinMatchmaking()).thenReturn(null);
    when(() => webSocketSessionHandler.cancelMatchmaking()).thenReturn(null);
    when(() => webSocketSessionHandler.requestFriends()).thenReturn(null);
    when(() => webSocketSessionHandler.requestLeaderboard()).thenReturn(null);
    when(() => webSocketSessionHandler.refillCoins()).thenReturn(null);
    when(() => webSocketSessionHandler.leaveRoom(any())).thenReturn(null);

    // Default GameSessionHandler stubs
    when(
      () => gameSessionHandler.sessionStateStream,
    ).thenAnswer((_) => const Stream<SessionState>.empty());
    when(
      () => gameSessionHandler.eventStream,
    ).thenAnswer((_) => const Stream<SessionEventType>.empty());
    when(
      () => gameSessionHandler.errorStream,
    ).thenAnswer((_) => const Stream<Failure>.empty());
    when(
      () => gameSessionHandler.chatStream,
    ).thenAnswer((_) => const Stream<Map<String, dynamic>>.empty());
    when(
      () => gameSessionHandler.currentState,
    ).thenReturn(SessionState.initial());

    // Default VoiceSessionHandler stubs
    when(() => voiceSessionHandler.raiseHand()).thenAnswer((_) async {});

    // Default SL BLoC stubs
    when(() => slNotificationBloc.state).thenReturn(const NotificationIdle());
    when(
      () => slSessionBloc.state,
    ).thenReturn(SessionBlocState.initial());
    when(() => slSessionBloc.handler).thenReturn(webSocketSessionHandler);
  }

  static void setTestScreenSize(
    WidgetTester tester, {
    Size size = const Size(430, 932),
  }) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  static MockThemeBloc createDefaultThemeBloc({
    AppThemeMode mode = AppThemeMode.classic,
  }) {
    final bloc = MockThemeBloc();
    when(() => bloc.state).thenReturn(ThemeState(mode: mode, isLoaded: true));
    return bloc;
  }

  static MockAuthBloc createDefaultAuthBloc({AuthState? state}) {
    final bloc = MockAuthBloc();
    when(() => bloc.state).thenReturn(state ?? Unauthenticated());
    return bloc;
  }

  static MockSessionBloc createDefaultSessionBloc({
    SessionBlocState? state,
    GameSessionHandler? handler,
  }) {
    final bloc = MockSessionBloc();
    when(() => bloc.state).thenReturn(state ?? SessionBlocState.initial());
    when(() => bloc.handler).thenReturn(handler ?? webSocketSessionHandler);
    return bloc;
  }

  static MockAppNotificationBloc createDefaultNotificationBloc({
    AppNotificationState? state,
  }) {
    final bloc = MockAppNotificationBloc();
    when(() => bloc.state).thenReturn(state ?? const NotificationIdle());
    return bloc;
  }

  static Map<String, WidgetBuilder> defaultStubRoutes() {
    Widget routeStub(String route) => Scaffold(body: Text('ROUTE:$route'));

    return <String, WidgetBuilder>{
      '/splash': (_) => routeStub('/splash'),
      '/intro': (_) => routeStub('/intro'),
      '/court_entry': (_) => routeStub('/court_entry'),
      '/home': (_) => routeStub('/home'),
      '/create_room': (_) => routeStub('/create_room'),
      '/join_room': (_) => routeStub('/join_room'),
      '/settings': (_) => routeStub('/settings'),
      '/rules': (_) => routeStub('/rules'),
      '/deck': (_) => routeStub('/deck'),
      '/lobby': (_) => routeStub('/lobby'),
      '/session': (_) => routeStub('/session'),
      '/bot_settings': (_) => routeStub('/bot_settings'),
      '/matchmaking': (_) => routeStub('/matchmaking'),
      '/admin': (_) => routeStub('/admin'),
      '/sound_test': (_) => routeStub('/sound_test'),
      '/challenges': (_) => routeStub('/challenges'),
      '/offline_lobby': (_) => routeStub('/offline_lobby'),
      '/leaderboard': (_) => routeStub('/leaderboard'),
      '/friends': (_) => routeStub('/friends'),
    };
  }

  static Widget wrapWithApp({
    required Widget child,
    AuthBloc? authBloc,
    ThemeBloc? themeBloc,
    SessionBloc? sessionBloc,
    AppNotificationBloc? notificationBloc,
    Map<String, WidgetBuilder>? routes,
    List<NavigatorObserver> navigatorObservers = const [],
  }) {
    final effectiveThemeBloc = themeBloc ?? createDefaultThemeBloc();
    final effectiveAuthBloc = authBloc ?? createDefaultAuthBloc();
    final effectiveSessionBloc = sessionBloc ?? createDefaultSessionBloc();
    final effectiveNotificationBloc =
        notificationBloc ?? createDefaultNotificationBloc();

    return MultiBlocProvider(
      providers: [
        BlocProvider<ThemeBloc>.value(value: effectiveThemeBloc),
        BlocProvider<AuthBloc>.value(value: effectiveAuthBloc),
        BlocProvider<SessionBloc>.value(value: effectiveSessionBloc),
        BlocProvider<AppNotificationBloc>.value(
          value: effectiveNotificationBloc,
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.getTheme(AppThemeMode.classic),
        routes: routes ?? defaultStubRoutes(),
        navigatorObservers: navigatorObservers,
        home: child,
      ),
    );
  }
}
