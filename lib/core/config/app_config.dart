import 'package:flutter/foundation.dart';
import 'dart:io' show Platform;
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import '../utils/app_logger.dart';

import '../../main_common.dart' show bootStep;

/// Environment-based configuration management
///
/// Usage:
/// 1. Set environment variables before running:
///    flutter run --dart-define=ENV=production --dart-define=SERVER_URL=wss://your-server.com/ws
///
/// 2. Or use .env files with flutter_dotenv package
///
class AppConfig {
  static AppConfig? _instance;

  /// Access global config instance.
  /// Ensure [initialize] is called and awaited before access.
  static AppConfig get instance {
    if (_instance == null) {
      throw StateError(
        'AppConfig must be initialized before use. Call await AppConfig.initialize()',
      );
    }
    return _instance!;
  }

  AppConfig._();

  static Future<void> initialize({
    String? env,
    String? appName,
    String? customServerUrl,
    String? customApiUrl,
  }) async {
    final config = AppConfig._();
    _instance = config; // Set instance immediately
    await config._bootstrap(
      injectedEnv: env,
      injectedAppName: appName,
      customServerUrl: customServerUrl,
      customApiUrl: customApiUrl,
    );
  }

  // Custom Overrides
  String? _customServerUrl;
  String? _customApiUrl;
  FirebaseRemoteConfig? _remoteConfig;

  void attachRemoteConfig(FirebaseRemoteConfig remoteConfig) {
    _remoteConfig = remoteConfig;
  }

  void load() {
    _load();
  }

  // Environment
  late final String environment;
  late final String appName;
  late final bool isProduction;
  late final bool isDevelopment;

  // Server Configuration
  late final String serverUrl;
  late final String apiBaseUrl;

  // Reconnection Settings
  late final int maxReconnectAttempts;
  late final int reconnectBaseDelayMs;

  // Game Settings
  late final int defaultThinkingTimeS;
  late final int defaultPlayerCount;
  late final int maxPlayers;

  // Voice Settings
  late final int voiceTimeoutSeconds;
  late final int voiceSampleRate;

  // Rate Limiting
  late final int maxActionsPerSecond;

  // UI Settings
  late final int animationDurationMs;
  late final int cardDealDelayMs;
  late final int matchmakingDelaySeconds;

  // Development
  late final bool enableLogging;
  late final bool enableDebugMode;
  late List<String> adminUids;
  bool isAdmin = false;

  // Legal & Support
  late final String privacyPolicyUrl;
  late final String termsUrl;
  late final String dataUsageUrl;
  late final String supportEmail;
  late final String gameRulesUrl;

  // Feature Flags (From Remote Config / Server Override)
  late bool enableVoiceChat;
  late bool enableDailyChallenges;
  late bool enableTournaments;
  late bool enableAdminDashboard;
  late bool enablePrivateRooms;
  late bool enableFriendsMatch;
  late bool enableFriendsMatchOffline;
  late bool enableBotPlayers;
  late bool enableInnerCircle;
  late bool enableGlobalRankings;
  late bool enableEliteDecks;
  late bool enableGameChat;

  /// Update configuration from server-side /api/config response
  void updateFromServer(Map<String, dynamic> serverConfig) {
    // Helper to check if a flag is locally overridden
    // Helper to check if a flag is locally overridden
    bool isOverridden(String envKey) => _safeGetEnv(envKey) != null;

    if (serverConfig['enableVoiceChat'] is bool &&
        !isOverridden('ENABLE_VOICE_CHAT')) {
      enableVoiceChat = serverConfig['enableVoiceChat'];
    }
    if (serverConfig['enableDailyChallenges'] is bool &&
        !isOverridden('ENABLE_DAILY_CHALLENGES')) {
      enableDailyChallenges = serverConfig['enableDailyChallenges'];
    }
    if (serverConfig['enableTournaments'] is bool &&
        !isOverridden('ENABLE_TOURNAMENTS')) {
      enableTournaments = serverConfig['enableTournaments'];
    }
    if (serverConfig['enableAdminDashboard'] is bool &&
        !isOverridden('ENABLE_ADMIN_DASHBOARD')) {
      enableAdminDashboard = serverConfig['enableAdminDashboard'];
    }
    if (serverConfig['enableGameChat'] is bool &&
        !isOverridden('ENABLE_GAME_CHAT')) {
      enableGameChat = serverConfig['enableGameChat'];
    }
    if (serverConfig['enablePrivateRooms'] is bool &&
        !isOverridden('ENABLE_PRIVATE_ROOMS')) {
      enablePrivateRooms = serverConfig['enablePrivateRooms'];
    }
    if (serverConfig['enableFriendsMatch'] is bool &&
        !isOverridden('ENABLE_FRIENDS_MATCH')) {
      enableFriendsMatch = serverConfig['enableFriendsMatch'];
    }
    if (serverConfig['enableFriendsMatchOffline'] is bool &&
        !isOverridden('ENABLE_FRIENDS_MATCH_OFFLINE')) {
      enableFriendsMatchOffline = serverConfig['enableFriendsMatchOffline'];
    }
    if (serverConfig['enableBotPlayers'] is bool &&
        !isOverridden('ENABLE_BOT_PLAYERS')) {
      enableBotPlayers = serverConfig['enableBotPlayers'];
    }
    if (serverConfig['enableInnerCircle'] is bool &&
        !isOverridden('ENABLE_INNER_CIRCLE')) {
      enableInnerCircle = serverConfig['enableInnerCircle'];
    }
    if (serverConfig['enableGlobalRankings'] is bool &&
        !isOverridden('ENABLE_GLOBAL_RANKINGS')) {
      enableGlobalRankings = serverConfig['enableGlobalRankings'];
    }
    if (serverConfig['enableEliteDecks'] is bool &&
        !isOverridden('ENABLE_ELITE_DECKS')) {
      enableEliteDecks = serverConfig['enableEliteDecks'];
    }
  }

  /// Manually override admin status for current user (usually from AUTH_OK websocket)
  void setAdminStatus(bool isAdmin, String uid) {
    this.isAdmin = isAdmin;
    if (isAdmin) {
      if (!adminUids.contains(uid)) {
        adminUids = List<String>.from(adminUids)..add(uid);
      }
      enableAdminDashboard = true;
    }
  }

  Future<void> _bootstrap({
    String? injectedEnv,
    String? injectedAppName,
    String? customServerUrl,
    String? customApiUrl,
  }) async {
    // 1. Try to load .env file
    try {
      await dotenv.load(fileName: ".env");
      AppLogger.info('.env file loaded successfully');
    } catch (e) {
      AppLogger.info('No .env file found or failed to load: $e');
    }

    // 2. Set environment & app name (priority: injected > .env > String.fromEnvironment)
    environment =
        injectedEnv ??
        _safeGetEnv('ENV') ??
        const String.fromEnvironment('ENV', defaultValue: 'development');

    appName =
        injectedAppName ??
        _safeGetEnv('APP_NAME') ??
        const String.fromEnvironment('APP_NAME', defaultValue: 'Bluff');

    isProduction = environment == 'production' || environment == 'prod';
    isDevelopment = !isProduction;

    _customServerUrl = customServerUrl;
    _customApiUrl = customApiUrl;
  }

  /// Safely get value from dotenv, returning null if not initialized
  static String? _safeGetEnv(String key) {
    try {
      return dotenv.maybeGet(key);
    } catch (_) {
      return null;
    }
  }

  void _load() {
    // Server Configuration
    bootStep = '4a. Loading Server URLs';
    if (isProduction) {
      serverUrl =
          _customServerUrl ??
          _safeGetEnv('SERVER_URL') ??
          const String.fromEnvironment(
            'SERVER_URL',
            defaultValue: 'wss://bluffzone.duckdns.org/ws',
          );
      apiBaseUrl =
          _customApiUrl ??
          _safeGetEnv('API_URL') ??
          const String.fromEnvironment(
            'API_URL',
            defaultValue: 'https://bluffzone.duckdns.org/api',
          );
    } else {
      var defaultServerUrl =
          _customServerUrl ??
          _safeGetEnv('SERVER_URL') ??
          const String.fromEnvironment(
            'SERVER_URL',
            defaultValue: 'ws://localhost:8080/ws',
          );
      var defaultApiUrl =
          _customApiUrl ??
          _safeGetEnv('API_URL') ??
          const String.fromEnvironment(
            'API_URL',
            defaultValue: 'http://localhost:8080/api',
          );

      // Handle Android Emulator localhost (10.0.2.2)
      if (!kIsWeb && Platform.isAndroid) {
        if (defaultServerUrl.contains('localhost')) {
          defaultServerUrl = defaultServerUrl.replaceFirst(
            'localhost',
            '10.0.2.2',
          );
        }
        if (defaultApiUrl.contains('localhost')) {
          defaultApiUrl = defaultApiUrl.replaceFirst('localhost', '10.0.2.2');
        }
      }

      serverUrl = defaultServerUrl;
      apiBaseUrl = defaultApiUrl;
    }

    // Reconnection Settings
    bootStep = '4b. Loading Reconnection Settings';
    maxReconnectAttempts = _getIntConfig(
      'max_reconnect_attempts',
      'MAX_RECONNECT_ATTEMPTS',
      5,
    );
    reconnectBaseDelayMs = _getIntConfig(
      'reconnect_base_delay_ms',
      'RECONNECT_BASE_DELAY_MS',
      2000,
    );

    // Game Settings
    bootStep = '4c. Loading Game Settings';
    defaultThinkingTimeS = _getIntConfig(
      'default_thinking_time_s',
      'DEFAULT_THINKING_TIME_S',
      10,
    );
    defaultPlayerCount = const int.fromEnvironment(
      'DEFAULT_PLAYER_COUNT',
      defaultValue: 5,
    );
    maxPlayers = _getIntConfig('max_players', 'MAX_PLAYERS', 8);

    // Voice Settings
    bootStep = '4d. Loading Voice Settings';
    voiceTimeoutSeconds = _getIntConfig(
      'voice_timeout_seconds',
      'VOICE_TIMEOUT_SECONDS',
      30,
    );
    voiceSampleRate = const int.fromEnvironment(
      'VOICE_SAMPLE_RATE',
      defaultValue: 48000,
    );

    // Rate Limiting
    bootStep = '4e. Loading Rate Limiting';
    maxActionsPerSecond = _getIntConfig(
      'max_actions_per_second',
      'MAX_ACTIONS_PER_SECOND',
      10,
    );

    // UI Settings
    bootStep = '4f. Loading UI Settings';
    animationDurationMs = const int.fromEnvironment(
      'ANIMATION_DURATION_MS',
      defaultValue: 300,
    );
    cardDealDelayMs = const int.fromEnvironment(
      'CARD_DEAL_DELAY_MS',
      defaultValue: 100,
    );
    matchmakingDelaySeconds = _getIntConfig(
      'matchmaking_delay_seconds',
      'MATCHMAKING_DELAY_SECONDS',
      1,
    );

    // Development
    bootStep = '4g. Loading Development Settings';
    enableLogging = const bool.fromEnvironment(
      'ENABLE_LOGGING',
      defaultValue: kDebugMode,
    );
    enableDebugMode = const bool.fromEnvironment(
      'DEBUG',
      defaultValue: kDebugMode,
    );

    // Admin Configuration
    bootStep = '4h. Loading Admin UIDs';
    adminUids = _getStringListConfig('admin_uids', 'ADMIN_UIDS', []);

    // Legal & Support URLs
    bootStep = '4i. Loading Legal URLs';
    privacyPolicyUrl = _getStringConfig(
      'privacy_policy_url',
      'PRIVACY_POLICY_URL',
      'https://shubhamsinha2009.github.io/veil_core/privacy',
    );
    termsUrl = _getStringConfig(
      'terms_url',
      'TERMS_URL',
      'https://shubhamsinha2009.github.io/veil_core/terms',
    );
    dataUsageUrl = _getStringConfig(
      'data_usage_url',
      'DATA_USAGE_URL',
      'https://shubhamsinha2009.github.io/veil_core/data-usage',
    );
    supportEmail = _getStringConfig(
      'support_email',
      'SUPPORT_EMAIL',
      'support@bluffzone.duckdns.org',
    );
    gameRulesUrl = _getStringConfig(
      'game_rules_url',
      'GAME_RULES_URL',
      'https://shubhamsinha2009.github.io/veil_core/rules',
    );

    // Feature Flags
    bootStep = '4j. Loading Feature Flags';
    enableVoiceChat = _getBoolConfig(
      'enable_voice_chat',
      'ENABLE_VOICE_CHAT',
      false,
    );
    enableDailyChallenges = _getBoolConfig(
      'enable_daily_challenges',
      'ENABLE_DAILY_CHALLENGES',
      false,
    );
    enableTournaments = _getBoolConfig(
      'enable_tournaments',
      'ENABLE_TOURNAMENTS',
      false,
    );
    enableAdminDashboard = _getBoolConfig(
      'enable_admin_dashboard',
      'ENABLE_ADMIN_DASHBOARD',
      false,
    );
    enablePrivateRooms = _getBoolConfig(
      'enable_private_rooms',
      'ENABLE_PRIVATE_ROOMS',
      false,
    );
    enableFriendsMatch = _getBoolConfig(
      'enable_friends_match',
      'ENABLE_FRIENDS_MATCH',
      false,
    );
    enableFriendsMatchOffline = _getBoolConfig(
      'enable_friends_match_offline',
      'ENABLE_FRIENDS_MATCH_OFFLINE',
      false,
    );
    // Forced enabled (Remote Config disabled for this feature)
    enableBotPlayers = true;
    enableInnerCircle = _getBoolConfig(
      'enable_inner_circle',
      'ENABLE_INNER_CIRCLE',
      false,
    );
    enableGlobalRankings = _getBoolConfig(
      'enable_global_rankings',
      'ENABLE_GLOBAL_RANKINGS',
      false,
    );
    enableEliteDecks = _getBoolConfig(
      'enable_elite_decks',
      'ENABLE_ELITE_DECKS',
      false,
    );
    enableGameChat = _getBoolConfig(
      'enable_game_chat',
      'ENABLE_GAME_CHAT',
      false,
    );

    bootStep = '4k. Config Logging';
    if (enableLogging) {
      _logConfig();
    }
  }

  void _logConfig() {
    AppLogger.info('=== AppConfig Loaded ===');
    AppLogger.info('Environment: $environment');
    AppLogger.info('Server URL: $serverUrl');
    AppLogger.info('API Base URL: $apiBaseUrl');
    AppLogger.info('Max Reconnect Attempts: $maxReconnectAttempts');
    AppLogger.info('Debug Mode: $enableDebugMode');
    AppLogger.info('=======================');
  }

  static const Map<String, String> _compileTimeDefines = {
    'ENV': String.fromEnvironment('ENV'),
    'APP_NAME': String.fromEnvironment('APP_NAME'),
    'SERVER_URL': String.fromEnvironment('SERVER_URL'),
    'API_URL': String.fromEnvironment('API_URL'),
    'ADMIN_UIDS': String.fromEnvironment('ADMIN_UIDS'),
    'PRIVACY_POLICY_URL': String.fromEnvironment('PRIVACY_POLICY_URL'),
    'TERMS_URL': String.fromEnvironment('TERMS_URL'),
    'DATA_USAGE_URL': String.fromEnvironment('DATA_USAGE_URL'),
    'SUPPORT_EMAIL': String.fromEnvironment('SUPPORT_EMAIL'),
    'GAME_RULES_URL': String.fromEnvironment('GAME_RULES_URL'),
    'MAX_RECONNECT_ATTEMPTS': String.fromEnvironment('MAX_RECONNECT_ATTEMPTS'),
    'RECONNECT_BASE_DELAY_MS': String.fromEnvironment(
      'RECONNECT_BASE_DELAY_MS',
    ),
    'DEFAULT_THINKING_TIME_S': String.fromEnvironment(
      'DEFAULT_THINKING_TIME_S',
    ),
    'DEFAULT_PLAYER_COUNT': String.fromEnvironment('DEFAULT_PLAYER_COUNT'),
    'MAX_PLAYERS': String.fromEnvironment('MAX_PLAYERS'),
    'VOICE_TIMEOUT_SECONDS': String.fromEnvironment('VOICE_TIMEOUT_SECONDS'),
    'VOICE_SAMPLE_RATE': String.fromEnvironment('VOICE_SAMPLE_RATE'),
    'MAX_ACTIONS_PER_SECOND': String.fromEnvironment('MAX_ACTIONS_PER_SECOND'),
    'ANIMATION_DURATION_MS': String.fromEnvironment('ANIMATION_DURATION_MS'),
    'CARD_DEAL_DELAY_MS': String.fromEnvironment('CARD_DEAL_DELAY_MS'),
    'MATCHMAKING_DELAY_SECONDS': String.fromEnvironment(
      'MATCHMAKING_DELAY_SECONDS',
    ),
    'ENABLE_LOGGING': String.fromEnvironment('ENABLE_LOGGING'),
    'ENABLE_DEBUG_MODE': String.fromEnvironment('ENABLE_DEBUG_MODE'),
    'ENABLE_VOICE_CHAT': String.fromEnvironment('ENABLE_VOICE_CHAT'),
    'ENABLE_DAILY_CHALLENGES': String.fromEnvironment(
      'ENABLE_DAILY_CHALLENGES',
    ),
    'ENABLE_TOURNAMENTS': String.fromEnvironment('ENABLE_TOURNAMENTS'),
    'ENABLE_ADMIN_DASHBOARD': String.fromEnvironment('ENABLE_ADMIN_DASHBOARD'),
    'ENABLE_PRIVATE_ROOMS': String.fromEnvironment('ENABLE_PRIVATE_ROOMS'),
    'ENABLE_FRIENDS_MATCH': String.fromEnvironment('ENABLE_FRIENDS_MATCH'),
    'ENABLE_FRIENDS_MATCH_OFFLINE': String.fromEnvironment(
      'ENABLE_FRIENDS_MATCH_OFFLINE',
    ),
    'ENABLE_INNER_CIRCLE': String.fromEnvironment('ENABLE_INNER_CIRCLE'),
    'ENABLE_GLOBAL_RANKINGS': String.fromEnvironment('ENABLE_GLOBAL_RANKINGS'),
    'ENABLE_ELITE_DECKS': String.fromEnvironment('ENABLE_ELITE_DECKS'),
    'ENABLE_GAME_CHAT': String.fromEnvironment('ENABLE_GAME_CHAT'),
  };

  static String? _getCompileTimeDefine(String envKey) {
    final val = _compileTimeDefines[envKey];
    return (val != null && val.isNotEmpty) ? val : null;
  }

  int _getIntConfig(String rcKey, String envKey, int defaultValue) {
    // 1. Try .env
    final envFileValue = _safeGetEnv(envKey);
    if (envFileValue != null) return int.tryParse(envFileValue) ?? defaultValue;

    // 2. Try Firebase Remote Config
    final rcVal = _remoteConfig?.getValue(rcKey);
    if (rcVal != null && rcVal.source != ValueSource.valueStatic) {
      return rcVal.asInt();
    }

    // 3. Try Environment Variable (Build Time)
    final defineValue = _getCompileTimeDefine(envKey);
    if (defineValue != null) return int.tryParse(defineValue) ?? defaultValue;

    return defaultValue;
  }

  String _getStringConfig(String rcKey, String envKey, String defaultValue) {
    // 1. Try .env
    final envFileValue = _safeGetEnv(envKey);
    if (envFileValue != null) return envFileValue;

    // 2. Try Firebase Remote Config
    final rcVal = _remoteConfig?.getValue(rcKey);
    if (rcVal != null && rcVal.source != ValueSource.valueStatic) {
      final str = rcVal.asString();
      if (str.isNotEmpty) return str;
    }

    // 3. Try Environment Variable (Build Time)
    return _getCompileTimeDefine(envKey) ?? defaultValue;
  }

  bool _getBoolConfig(String rcKey, String envKey, bool defaultValue) {
    // 1. Try .env (Local developer override)
    final envFileValue = _safeGetEnv(envKey);
    if (envFileValue != null) return envFileValue.toLowerCase() == 'true';

    // 2. Try Firebase Remote Config
    final rcVal = _remoteConfig?.getValue(rcKey);
    if (rcVal != null && rcVal.source != ValueSource.valueStatic) {
      return rcVal.asBool();
    }

    // 3. Try Environment Variable (Build-time override)
    final defineValue = _getCompileTimeDefine(envKey);
    if (defineValue != null) return defineValue.toLowerCase() == 'true';

    // 4. Fallback to default
    return defaultValue;
  }

  List<String> _getStringListConfig(
    String rcKey,
    String envKey,
    List<String> defaultValues,
  ) {
    // 1. Try .env
    final envFileValue = _safeGetEnv(envKey);
    if (envFileValue != null) {
      return envFileValue
          .split(',')
          .map((s) => s.trim())
          .where((u) => u.isNotEmpty)
          .toList();
    }

    // 2. Try Firebase Remote Config
    final rcVal = _remoteConfig?.getValue(rcKey);
    if (rcVal != null && rcVal.source != ValueSource.valueStatic) {
      final str = rcVal.asString();
      if (str.isNotEmpty) {
        return str
            .split(',')
            .map((s) => s.trim())
            .where((u) => u.isNotEmpty)
            .toList();
      }
    }

    // 3. Try Environment Variable (Build Time)
    final defineValue = _getCompileTimeDefine(envKey);
    if (defineValue != null) {
      return defineValue
          .split(',')
          .map((s) => s.trim())
          .where((u) => u.isNotEmpty)
          .toList();
    }

    return defaultValues;
  }

  // Helper method to reload config (useful for testing)
  static Future<void> reload() async {
    _instance = null;
    await AppConfig.initialize();
  }
}
