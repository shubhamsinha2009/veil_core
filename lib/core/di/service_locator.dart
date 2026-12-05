import 'package:shared_preferences/shared_preferences.dart';
import '../config/feature_flags.dart';
import '../data/data.dart';
import '../services/services.dart';
import '../engine/engine.dart';
import '../engine/data/handlers/websocket_session_handler.dart';
import '../repositories/session_repository.dart';
import '../repositories/websocket_session_repository.dart';
import '../services/audio/audio_service_interface.dart';
import '../services/audio/audio_service_impl.dart';
import '../services/system_status_service.dart';
import '../notifications/bloc/app_notification_bloc.dart';
import '../../features/auth/auth.dart';
import '../../features/profile/profile.dart';
import '../../features/challenges/data/challenges_repository.dart';
import '../../features/admin/data/admin_repository.dart';
import '../../features/session/session.dart';
import '../services/notification_service.dart';

class ServiceLocator {
  static final ServiceLocator _instance = ServiceLocator._internal();
  factory ServiceLocator() => _instance;
  ServiceLocator._internal();

  late final NavigationService navigationService;
  late final StorageService storageService;
  late final AuthRepository authRepository;
  late final UserRepository userRepository;
  late final OnboardingRepository onboardingRepository;
  late final SessionRepository sessionRepository;
  late final ProfileRepository profileRepository;
  late final ChallengesRepository challengesRepository;
  late final AdminRepository adminRepository;
  late final GameSessionHandler gameSessionHandler;
  late final VoiceSessionHandler? voiceSessionHandler; // Nullable when disabled
  late final GreetingService greetingService;
  late final SystemStatusService systemStatusService;
  late final AudioService audioService;
  late final AppNotificationBloc notificationBloc;
  late final NotificationService notificationService;
  late final SessionBloc sessionBloc;

  // Explicitly expose WebSocket handler for specialized calls (like updateNickname)
  WebSocketSessionHandler? _webSocketHandler;

  WebSocketSessionHandler get webSocketSessionHandler => _webSocketHandler!;
  set webSocketSessionHandler(WebSocketSessionHandler handler) =>
      _webSocketHandler = handler;

  Future<void> setup() async {
    final prefs = await SharedPreferences.getInstance();

    navigationService = NavigationService();
    storageService = StorageService(prefs);
    greetingService = GreetingService();

    // Initialize the singleton WS handler
    _webSocketHandler = WebSocketSessionHandler();

    // Initialize Repositories
    authRepository = AuthRepository();
    userRepository = UserRepository();
    onboardingRepository = OnboardingRepository(prefs);
    sessionRepository = WebSocketSessionRepository(_webSocketHandler!);
    profileRepository = ProfileRepository(_webSocketHandler!);
    challengesRepository = ChallengesRepository(_webSocketHandler!);
    adminRepository = AdminRepository();

    // All matches (online, friends, and bot) run on the authoritative server engine
    gameSessionHandler = _webSocketHandler!;

    // Conditionally register voice based on feature flag
    if (FeatureFlags.enableVoiceChat) {
      voiceSessionHandler = _webSocketHandler!;
    } else {
      voiceSessionHandler = null; // Voice disabled
    }

    // Initialize Audio Service
    audioService = AudioServiceImpl();
    await audioService.initialize();

    // Initialize Notification Service
    notificationService = NotificationService();

    // Initialize Blocs (depend on services/repositories)
    notificationBloc = AppNotificationBloc();
    sessionBloc = SessionBloc();
  }

  void initializeSystemStatus(AuthBloc authBloc) {
    systemStatusService = SystemStatusService(
      sessionHandler: _webSocketHandler!,
      authBloc: authBloc,
    );
  }

  /// Factory method to retrieve the authoritative server session handler
  GameSessionHandler createSessionHandler({bool online = true}) {
    return _webSocketHandler!;
  }
}

final sl = ServiceLocator();
