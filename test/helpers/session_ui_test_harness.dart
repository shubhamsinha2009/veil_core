import 'package:bloc_test/bloc_test.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/core/data/repositories/auth_repository.dart';
import 'package:veil_core/core/di/service_locator.dart' as di;
import 'package:veil_core/core/engine/data/handlers/websocket_session_handler.dart';
import 'package:veil_core/core/engine/engine.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_bloc.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_event.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_state.dart';
import 'package:veil_core/core/services/audio/audio_service_interface.dart';
import 'package:veil_core/core/services/storage_service.dart';
import 'package:veil_core/features/session/domain/models/match_stats.dart';
import 'package:veil_core/features/session/presentation/bloc/session_bloc.dart';
import 'package:veil_core/features/session/presentation/bloc/session_event.dart';
import 'package:veil_core/features/session/presentation/bloc/session_state.dart';

class MockSessionBloc extends MockBloc<SessionEvent, SessionBlocState>
    implements SessionBloc {}

class MockAppNotificationBloc
    extends MockBloc<AppNotificationEvent, AppNotificationState>
    implements AppNotificationBloc {}

class MockGameSessionHandler extends Mock implements GameSessionHandler {}

class MockWebSocketSessionHandler extends Mock
    implements WebSocketSessionHandler {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockUser extends Mock implements User {}

class MockStorageService extends Mock implements StorageService {}

class MockAudioService extends Mock implements AudioService {}

final MockAuthRepository testAuthRepository = MockAuthRepository();
final MockStorageService testStorageService = MockStorageService();
final MockAudioService testAudioService = MockAudioService();
final MockGameSessionHandler testGameSessionHandler = MockGameSessionHandler();
final MockWebSocketSessionHandler testWebSocketSessionHandler =
    MockWebSocketSessionHandler();

bool _sessionHarnessInitialized = false;

Future<void> initSessionUiTestHarness() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  if (!_sessionHarnessInitialized) {
    _sessionHarnessInitialized = true;

    registerFallbackValue(const UnitToggled('u1'));
    registerFallbackValue(TurnPassRequested());
    registerFallbackValue(CardsPlayRequested());
    registerFallbackValue(ChallengeRaiseRequested());
    registerFallbackValue(const SendChatMessage(''));
    registerFallbackValue(const SendEmojiMessage(''));
    registerFallbackValue(const SendTypingStatus(false));
    registerFallbackValue(const RankStaged(UnitRank.ace));
    registerFallbackValue(RankSelectionToggleRequested());
    registerFallbackValue(const SessionErrorCleared());
    registerFallbackValue(const SessionResetRequested());
    registerFallbackValue(HandSortRequested());
    registerFallbackValue(const ShowErrorNotification(''));
    registerFallbackValue(const ShowSuccessNotification(''));
    registerFallbackValue(HapticType.light);

    const connectivityChannel = MethodChannel(
      'dev.fluttercommunity.plus/connectivity',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(connectivityChannel, (call) async {
          return ['wifi'];
        });

    const audioGlobalChannel = MethodChannel('xyz.luan/audioplayers.global');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioGlobalChannel, (call) async => null);

    const audioChannel = MethodChannel('xyz.luan/audioplayers');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          audioChannel,
          (call) async => {'playerId': 'test-player-id'},
        );

    const splashChannel = MethodChannel('flutter_native_splash');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(splashChannel, (call) async => null);
  }

  await AppConfig.initialize(
    env: 'development',
    appName: 'Bluff',
    customServerUrl: 'ws://localhost:8080/ws',
    customApiUrl: 'http://localhost:8080/api',
  );
  AppConfig.instance.load();

  try {
    di.sl.authRepository = testAuthRepository;
  } catch (_) {}
  try {
    di.sl.storageService = testStorageService;
  } catch (_) {}
  try {
    di.sl.audioService = testAudioService;
  } catch (_) {}
  try {
    di.sl.gameSessionHandler = testGameSessionHandler;
  } catch (_) {}
  try {
    di.sl.voiceSessionHandler = null;
  } catch (_) {}
  di.sl.webSocketSessionHandler = testWebSocketSessionHandler;

  resetSessionUiTestMocks();
}

void resetSessionUiTestMocks() {
  reset(testAuthRepository);
  reset(testStorageService);
  reset(testAudioService);
  reset(testGameSessionHandler);
  reset(testWebSocketSessionHandler);

  when(() => testAuthRepository.currentUser).thenReturn(null);
  when(() => testStorageService.getBool(any())).thenReturn(null);
  when(() => testAudioService.playSfx(any())).thenAnswer((_) async {});
  when(() => testAudioService.triggerHaptic(any())).thenAnswer((_) async {});

  when(
    () => testGameSessionHandler.startGame(
      playerCount: any(named: 'playerCount'),
      thinkingTimeS: any(named: 'thinkingTimeS'),
    ),
  ).thenAnswer((_) async {});
  when(() => testGameSessionHandler.signalClientReady()).thenReturn(null);
  when(() => testGameSessionHandler.dispose()).thenReturn(null);
  when(() => testWebSocketSessionHandler.signalClientReady()).thenReturn(null);
  when(() => testWebSocketSessionHandler.leaveRoom(any())).thenReturn(null);
  when(
    () => testWebSocketSessionHandler.startPrivateGame(any()),
  ).thenReturn(null);
  when(
    () => testWebSocketSessionHandler.connectionStatusStream,
  ).thenAnswer((_) => const Stream<ConnectionStatus>.empty());
  when(
    () => testWebSocketSessionHandler.connectionStatus,
  ).thenReturn(ConnectionStatus.connected);

  AppConfig.instance.enableVoiceChat = false;
  AppConfig.instance.enableGameChat = false;
}

void setPhoneViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

List<Unit> makeTestHand([int count = 4]) {
  const ranks = [
    UnitRank.ace,
    UnitRank.king,
    UnitRank.queen,
    UnitRank.jack,
    UnitRank.ten,
    UnitRank.nine,
  ];
  const types = UnitType.values;
  return List.generate(count, (i) {
    return Unit(
      id: 'u${i + 1}',
      type: types[i % types.length],
      rank: ranks[i % ranks.length],
    );
  });
}

List<Participant> makeTestParticipants({bool isMyTurn = true}) {
  return [
    Participant(
      id: 'me',
      sessionId: 'me',
      name: 'You',
      avatarUrl: null,
      unitCount: 4,
      isMe: true,
      isActive: isMyTurn,
    ),
    Participant(
      id: 'p2',
      sessionId: 'p2',
      name: 'Alex',
      avatarUrl: null,
      unitCount: 5,
      isMe: false,
      isActive: !isMyTurn,
    ),
  ];
}

SessionBlocState makeSessionBlocState({
  String roomId = 'ROOM42',
  List<Participant>? participants,
  List<Unit>? myHand,
  int pileCount = 0,
  SessionPhase currentPhase = SessionPhase.thinking,
  String? activeParticipantId = 'me',
  String? winnerId,
  bool isSpectator = false,
  List<String> selectedUnitIds = const [],
  UnitRank? stagedRank,
  bool isSelectingRank = false,
  SessionEventType lastEvent = SessionEventType.none,
  GameMove? lastMove,
  Map<String, String> pNames = const {'me': 'You', 'p2': 'Alex'},
  List<String> gameLog = const [],
  List<Map<String, dynamic>> chatMessages = const [],
  Map<String, bool> typingStatus = const {},
  MatchStats matchStats = const MatchStats(),
  DateTime? gameStartTime,
}) {
  return SessionBlocState.initial().copyWith(
    engineState: SessionState(
      roomId: roomId,
      participants: participants ?? makeTestParticipants(),
      myHand: myHand ?? makeTestHand(),
      pileCount: pileCount,
      currentPhase: currentPhase,
      activeParticipantId: activeParticipantId,
      winnerId: winnerId,
      isSpectator: isSpectator,
    ),
    selectedUnitIds: selectedUnitIds,
    stagedRank: stagedRank,
    isSelectingRank: isSelectingRank,
    lastEvent: lastEvent,
    lastMove: lastMove,
    pNames: pNames,
    gameLog: gameLog,
    chatMessages: chatMessages,
    typingStatus: typingStatus,
    matchStats: matchStats,
    gameStartTime: gameStartTime,
  );
}

Widget wrapSessionTestApp({
  required Widget child,
  SessionBloc? sessionBloc,
  AppNotificationBloc? notificationBloc,
  Map<String, WidgetBuilder>? routes,
  NavigatorObserver? navigatorObserver,
}) {
  Widget app = MaterialApp(
    home: child,
    routes: routes ?? const {},
    navigatorObservers: navigatorObserver != null ? [navigatorObserver] : const [],
  );

  if (notificationBloc != null) {
    app = BlocProvider<AppNotificationBloc>.value(
      value: notificationBloc,
      child: app,
    );
  }
  if (sessionBloc != null) {
    app = BlocProvider<SessionBloc>.value(value: sessionBloc, child: app);
  }

  return app;
}
