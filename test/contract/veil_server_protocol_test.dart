import 'dart:convert';
import 'package:bloc_test/bloc_test.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/core/constants/sound_assets.dart';
import 'package:veil_core/core/data/repositories/auth_repository.dart';
import 'package:veil_core/core/di/service_locator.dart';
import 'package:veil_core/core/engine/data/handlers/websocket_session_handler.dart';
import 'package:veil_core/core/engine/domain/models/game_move.dart';
import 'package:veil_core/core/engine/domain/models/room_event.dart';
import 'package:veil_core/core/engine/domain/models/session_enums.dart';
import 'package:veil_core/core/engine/domain/models/session_state.dart';
import 'package:veil_core/core/engine/domain/models/unit.dart';
import 'package:veil_core/core/error/failure.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_bloc.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_event.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_state.dart';
import 'package:veil_core/core/services/audio/audio_service_interface.dart';
import 'package:veil_core/features/auth/domain/models/user_stats.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockAudioService extends Mock implements AudioService {}

class MockUser extends Mock implements User {}

class MockAppNotificationBloc
    extends MockBloc<AppNotificationEvent, AppNotificationState>
    implements AppNotificationBloc {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockAuthRepository mockAuthRepository;
  late MockAudioService mockAudioService;
  late MockUser mockUser;
  late MockAppNotificationBloc mockNotificationBloc;
  late WebSocketSessionHandler handler;

  setUpAll(() async {
    registerFallbackValue(HapticType.light);
    registerFallbackValue(const ShowInfoNotification(''));

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity'),
          (call) async => ['wifi'],
        );

    await AppConfig.initialize(env: 'development', appName: 'Bluff');
    AppConfig.instance.load();

    mockAuthRepository = MockAuthRepository();
    mockAudioService = MockAudioService();
    mockUser = MockUser();
    mockNotificationBloc = MockAppNotificationBloc();

    try {
      sl.authRepository = mockAuthRepository;
    } catch (_) {}
    try {
      sl.audioService = mockAudioService;
    } catch (_) {}
    try {
      sl.notificationBloc = mockNotificationBloc;
    } catch (_) {}
  });

  setUp(() {
    reset(mockAuthRepository);
    reset(mockAudioService);
    reset(mockUser);
    clearInteractions(mockNotificationBloc);

    AppConfig.instance.isAdmin = false;
    AppConfig.instance.adminUids = [];
    AppConfig.instance.enableAdminDashboard = false;
    AppConfig.instance.enableVoiceChat = false;

    when(() => mockUser.uid).thenReturn('user-1');
    when(() => mockUser.displayName).thenReturn('Player One');
    when(() => mockAuthRepository.currentUser).thenReturn(mockUser);

    when(() => mockAudioService.playBgm(any())).thenAnswer((_) async {});
    when(() => mockAudioService.stopBgm()).thenAnswer((_) async {});
    when(() => mockAudioService.playSfx(any())).thenAnswer((_) async {});
    when(() => mockAudioService.triggerHaptic(any())).thenAnswer((_) async {});
    when(() => mockAudioService.playEmojiSound(any())).thenAnswer((_) async {});

    handler = WebSocketSessionHandler();
  });

  tearDown(() async {
    await handler.dispose();
  });

  group('Veil Server Protocol Contract Tests', () {
    test('AUTH_OK sets admin status, parses stats, and guards lobby BGM (#72, #98)', () async {
      final statsUpdates = <UserStats>[];
      final sub = handler.statsStream.listen(statsUpdates.add);

      handler.handleMessage(
        jsonEncode({
          'type': 'AUTH_OK',
          'data': {
            'playerId': 'user-1',
            'isAdmin': true,
            'serverTime': '2026-12-05T18:00:00Z',
            'stats': {
              'userId': 'user-1',
              'name': 'Player One',
              'rank': 'SILVER',
              'wins': 4,
              'losses': 2,
              'coins': 750,
            },
          },
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(handler.connectionStatus, ConnectionStatus.connected);
      expect(AppConfig.instance.isAdmin, isTrue);
      expect(AppConfig.instance.adminUids, contains('user-1'));
      expect(AppConfig.instance.enableAdminDashboard, isTrue);
      expect(handler.lastStats?.coins, 750);
      expect(statsUpdates, hasLength(1));
      verify(() => mockAudioService.playBgm(SoundAssets.lobbyAmbience)).called(1);

      // Simulate active gameplay, then reconnect AUTH_OK without isAdmin
      reset(mockAudioService);
      when(() => mockAudioService.playBgm(any())).thenAnswer((_) async {});
      when(() => mockAudioService.stopBgm()).thenAnswer((_) async {});
      when(() => mockAudioService.playSfx(any())).thenAnswer((_) async {});
      when(() => mockAudioService.triggerHaptic(any())).thenAnswer((_) async {});

      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_STATE',
          'data': {
            'roomId': 'room-uuid-1',
            'phase': 'thinking',
            'participants': [
              {
                'id': 'user-1',
                'sessionId': 'p1',
                'name': 'Player One',
                'cardCount': 5,
                'isActive': true,
                'isDisconnected': false,
              },
            ],
            'myHand': [],
            'pileCount': 0,
            'activePlayerId': 'p1',
          },
        }),
      );

      handler.handleMessage(
        jsonEncode({
          'type': 'AUTH_OK',
          'data': {'userId': 'user-1'},
        }),
      );

      expect(AppConfig.instance.isAdmin, isFalse);
      verifyNever(() => mockAudioService.playBgm(SoundAssets.lobbyAmbience));
      await sub.cancel();
    });

    test('ROOM_CREATED, ROOM_JOINED, ROOM_UPDATE sync roomId, participants, and null opponent id (#69, #76)', () async {
      final roomEvents = <RoomEvent>[];
      final states = <SessionState>[];
      final roomSub = handler.roomEventStream.listen(roomEvents.add);
      final stateSub = handler.sessionStateStream.listen(states.add);

      handler.handleMessage(
        jsonEncode({
          'type': 'ROOM_CREATED',
          'data': {
            'roomCode': 'ABC123',
            'roomId': 'room-uuid-1',
            'roomName': 'VIP Table',
            'hostId': 'user-1',
            'createdAt': 1700000000,
          },
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(handler.currentState.roomId, 'ABC123');
      expect(roomEvents.last, isA<RoomCreated>());

      handler.handleMessage(
        jsonEncode({
          'type': 'ROOM_JOINED',
          'data': {
            'roomCode': 'XYZ789',
            'roomName': 'Private Table',
            'hostId': 'p2',
            'createdAt': 1700000001,
          },
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(handler.currentState.roomId, 'XYZ789');
      expect(roomEvents.last, isA<RoomJoined>());

      handler.handleMessage(
        jsonEncode({
          'type': 'ROOM_UPDATE',
          'data': {
            'roomCode': 'XYZ789',
            'roomName': 'Private Table',
            'hostId': 'p2',
            'playerCount': 2,
            'maxPlayers': 5,
            'bootAmount': 50,
            'isGameStarted': false,
            'createdAt': 1700000001,
            'participants': [
              {
                'id': 'user-1',
                'sessionId': 'p1',
                'name': 'Player One',
                'cardCount': 0,
                'isActive': false,
                'isDisconnected': false,
              },
              {
                'id': null,
                'sessionId': 'p2',
                'name': 'Opponent',
                'cardCount': 0,
                'isActive': false,
                'isDisconnected': false,
              },
            ],
          },
        }),
      );
      await Future<void>.delayed(Duration.zero);

      final updated = roomEvents.last as RoomUpdated;
      expect(updated.participants, hasLength(2));
      expect(updated.participants[0].id, 'me');
      expect(updated.participants[0].isMe, isTrue);
      expect(updated.participants[0].sessionId, 'p1');
      expect(updated.participants[1].id, 'p2');
      expect(updated.participants[1].isMe, isFalse);
      expect(handler.currentState.participants, hasLength(2));
      expect(states.last.participants, hasLength(2));

      handler.leaveRoom('XYZ789');
      expect(handler.currentState.roomId, '000');
      expect(handler.lastMove, isNull);

      await roomSub.cancel();
      await stateSub.cancel();
    });

    test('GAME_STATE maps sessionId winnerId, declaredRank, actualCards, and turnTimeoutSecs (#68, #70, #76, #91)', () {
      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_STATE',
          'data': {
            'roomId': 'room-uuid-1',
            'phase': 'revealing',
            'turnTimeoutSecs': 30,
            'turnStartTime': 1700000010,
            'startTime': 1700000000,
            'pileCount': 2,
            'activePlayerId': 'p1',
            'declaredRank': 'ace',
            'isBluffSuccessful': true,
            'lastEvent': 'bluffRevealed',
            'lastEventId': 'evt-reveal-1',
            'lastEventActorId': 'p1',
            'lastEventCardCount': 2,
            'lastMove': {
              'playerId': 'p2',
              'declaredRank': 'ace',
              'actualCards': [
                {'id': 'c1', 'type': 'spades', 'rank': 'two'},
                {'id': 'c2', 'type': 'hearts', 'rank': 'three'},
              ],
            },
            'participants': [
              {
                'id': 'user-1',
                'sessionId': 'p1',
                'name': 'Player One',
                'cardCount': 4,
                'isActive': true,
                'isDisconnected': false,
              },
              {
                'id': null,
                'sessionId': 'p2',
                'name': 'Rival',
                'cardCount': 3,
                'isActive': false,
                'isDisconnected': false,
              },
            ],
            'myHand': [
              {'id': 'h1', 'type': 'clubs', 'rank': 'king'},
            ],
          },
        }),
      );

      expect(handler.currentState.roomId, 'room-uuid-1');
      expect(handler.currentState.turnTimerS, 30);
      expect(handler.currentState.activeParticipantId, 'me');
      expect(handler.currentState.currentRank, UnitRank.ace);
      expect(handler.isRevealingBluff, isTrue);
      expect(handler.lastBluffWinnerId, 'me');
      expect(handler.lastBluffLoserId, 'p2');
      expect(handler.lastMove, isNotNull);
      expect(handler.lastMove!.playerId, 'p2');
      expect(handler.lastMove!.declaredRank, UnitRank.ace);
      expect(handler.lastMove!.actualUnits, hasLength(2));

      // Finished state with sessionId winnerId maps to 'me'
      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_STATE',
          'data': {
            'roomId': 'room-uuid-1',
            'phase': 'finished',
            'winnerId': 'p1',
            'participants': [
              {
                'id': 'user-1',
                'sessionId': 'p1',
                'name': 'Player One',
                'cardCount': 0,
                'isActive': false,
                'isDisconnected': false,
              },
              {
                'id': null,
                'sessionId': 'p2',
                'name': 'Rival',
                'cardCount': 3,
                'isActive': false,
                'isDisconnected': false,
              },
            ],
            'myHand': [],
            'pileCount': 0,
          },
        }),
      );

      expect(handler.currentState.currentPhase, SessionPhase.finished);
      expect(handler.currentState.winnerId, 'me');
    });

    test('GAME_ACTION PLAY_CARDS/PASS synthesize lastMove without fake cards and deduplicate eventId (#70, #71)', () async {
      final events = <SessionEventType>[];
      final sub = handler.eventStream.listen(events.add);

      // Seed initial state with session IDs
      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_STATE',
          'data': {
            'roomId': 'room-uuid-2',
            'phase': 'thinking',
            'participants': [
              {
                'id': 'user-1',
                'sessionId': 'p1',
                'name': 'Player One',
                'cardCount': 5,
                'isActive': false,
                'isDisconnected': false,
              },
              {
                'id': null,
                'sessionId': 'p2',
                'name': 'Rival',
                'cardCount': 5,
                'isActive': true,
                'isDisconnected': false,
              },
            ],
            'myHand': [],
            'pileCount': 0,
            'activePlayerId': 'p2',
          },
        }),
      );
      await Future<void>.delayed(Duration.zero);
      events.clear();

      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_ACTION',
          'data': {
            'action': 'PLAY_CARDS',
            'eventId': 'evt-play-1',
            'data': {
              'playerId': 'p2',
              'declaredRank': 'queen',
              'count': 3,
              'newPileCount': 3,
              'nextPlayerId': 'p1',
              'turnStartTime': 1700000020,
              'playerNewCardCount': 2,
            },
          },
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        handler.lastMove,
        const GameMove(
          playerId: 'p2',
          declaredRank: UnitRank.queen,
          actualUnits: [],
        ),
      );
      expect(handler.lastCountClaimed, 3);
      expect(handler.currentState.currentRank, UnitRank.queen);
      expect(handler.currentState.activeParticipantId, 'me');
      expect(handler.currentState.pileCount, 3);
      expect(events, [SessionEventType.cardsPlayed]);

      // Matching GAME_STATE with same lastEventId must NOT re-emit cardsPlayed
      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_STATE',
          'data': {
            'roomId': 'room-uuid-2',
            'phase': 'challenging',
            'participants': [
              {
                'id': 'user-1',
                'sessionId': 'p1',
                'name': 'Player One',
                'cardCount': 5,
                'isActive': true,
                'isDisconnected': false,
              },
              {
                'id': null,
                'sessionId': 'p2',
                'name': 'Rival',
                'cardCount': 2,
                'isActive': false,
                'isDisconnected': false,
              },
            ],
            'myHand': [],
            'pileCount': 3,
            'activePlayerId': 'p1',
            'declaredRank': 'queen',
            'lastEvent': 'cardsPlayed',
            'lastEventId': 'evt-play-1',
            'lastEventActorId': 'p2',
            'lastEventCardCount': 3,
          },
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(events, [SessionEventType.cardsPlayed]);

      // PASS action updates active player and emits passed
      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_ACTION',
          'data': {
            'action': 'PASS',
            'data': {
              'eventId': 'evt-pass-1',
              'playerId': 'p1',
              'nextPlayerId': 'p2',
              'turnStartTime': 1700000030,
            },
          },
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(handler.currentState.activeParticipantId, 'p2');
      expect(events, [SessionEventType.cardsPlayed, SessionEventType.passed]);

      await sub.cancel();
    });

    test('GAME_ACTION unwraps CHAT, EMOJI, TYPING and enforces blockUser (#61, #66)', () async {
      final chats = <Map<String, dynamic>>[];
      final chatSub = handler.chatStream.listen(chats.add);

      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_ACTION',
          'data': {
            'action': 'CHAT',
            'data': {
              'senderId': 'p2',
              'senderName': 'Rival',
              'message': 'Nice bluff!',
              'time': 1700000040,
            },
          },
        }),
      );
      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_ACTION',
          'data': {
            'action': 'EMOJI',
            'data': {'senderId': 'p2', 'emojiId': 'laugh'},
          },
        }),
      );
      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_ACTION',
          'data': {
            'action': 'TYPING',
            'data': {'senderId': 'p2', 'isTyping': true},
          },
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(chats.where((m) => m['type'] == 'chat'), hasLength(1));
      expect(chats.where((m) => m['type'] == 'emoji'), hasLength(1));
      expect(handler.typingStatus['p2'], isTrue);
      verify(() => mockAudioService.playEmojiSound('laugh')).called(1);

      // Blocking p2 suppresses subsequent chat/emoji/typing
      handler.blockUser('p2');
      expect(handler.blockedUserIds, contains('p2'));
      chats.clear();

      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_ACTION',
          'data': {
            'action': 'CHAT',
            'data': {
              'senderId': 'p2',
              'senderName': 'Rival',
              'message': 'Blocked msg',
            },
          },
        }),
      );
      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_ACTION',
          'data': {
            'action': 'EMOJI',
            'data': {'senderId': 'p2', 'emojiId': 'angry'},
          },
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(chats, isEmpty);
      verifyNever(() => mockAudioService.playEmojiSound('angry'));

      handler.unblockUser('p2');
      expect(handler.blockedUserIds, isNot(contains('p2')));

      await chatSub.cancel();
    });

    test('VOICE_STATE and SYSTEM_ALERT envelopes are handled safely (#67)', () {
      Map<String, dynamic>? receivedVoice;
      handler.setVoiceCallback((data) => receivedVoice = data);

      // Disabled by default: should log cleanly without invoking callback
      handler.handleMessage(
        jsonEncode({
          'type': 'VOICE_STATE',
          'data': {'speakers': []},
        }),
      );
      expect(receivedVoice, isNull);

      // Enabled: forwards voice state
      AppConfig.instance.enableVoiceChat = true;
      handler.handleMessage(
        jsonEncode({
          'type': 'VOICE_STATE',
          'data': {
            'speakers': ['p1'],
          },
        }),
      );
      expect(receivedVoice, equals({'speakers': ['p1']}));

      handler.handleMessage(
        jsonEncode({
          'type': 'SYSTEM_ALERT',
          'data': {'message': 'Server restarting soon'},
        }),
      );

      if (identical(sl.notificationBloc, mockNotificationBloc)) {
        verify(
          () => mockNotificationBloc.add(
            const ShowInfoNotification('Server restarting soon'),
          ),
        ).called(1);
      }
    });

    test('ERROR emits RoomError for room error codes and ServerFailure for all errors (#96)', () async {
      final errors = <Failure>[];
      final roomEvents = <RoomEvent>[];
      final errSub = handler.errorStream.listen(errors.add);
      final roomSub = handler.roomEventStream.listen(roomEvents.add);

      handler.handleMessage(
        jsonEncode({
          'type': 'ERROR',
          'data': {
            'code': 'INVALID_PASSWORD',
            'message': 'Incorrect password',
          },
        }),
      );
      handler.handleMessage(
        jsonEncode({
          'type': 'ERROR',
          'data': {
            'code': 'INVALID_MOVE',
            'message': 'Not your turn',
          },
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(errors, hasLength(2));
      expect(errors[0], isA<ServerFailure>());
      expect(errors[1], isA<ServerFailure>());
      expect(roomEvents, hasLength(1));
      expect(
        roomEvents.single,
        const RoomError(
          code: 'INVALID_PASSWORD',
          message: 'Incorrect password',
        ),
      );

      await errSub.cancel();
      await roomSub.cancel();
    });

    test('sortHand sorts by rank then suit and reorderHand clamps indices safely (#89)', () {
      handler.handleMessage(
        jsonEncode({
          'type': 'GAME_STATE',
          'data': {
            'phase': 'thinking',
            'participants': [
              {
                'id': 'user-1',
                'sessionId': 'p1',
                'name': 'Player One',
                'cardCount': 3,
                'isActive': true,
                'isDisconnected': false,
              },
            ],
            'myHand': [
              {'id': 'c1', 'type': 'clubs', 'rank': 'ace'},
              {'id': 'c2', 'type': 'hearts', 'rank': 'two'},
              {'id': 'c3', 'type': 'spades', 'rank': 'two'},
            ],
            'pileCount': 0,
            'activePlayerId': 'p1',
          },
        }),
      );

      handler.sortHand();
      expect(
        handler.currentState.myHand.map((u) => u.id).toList(),
        ['c3', 'c2', 'c1'],
      );

      // Drag first item past end of list (newIndex == hand.length)
      handler.reorderHand(0, 3);
      expect(
        handler.currentState.myHand.map((u) => u.id).toList(),
        ['c2', 'c1', 'c3'],
      );

      // Out-of-bounds oldIndex safely no-ops
      handler.reorderHand(-1, 1);
      handler.reorderHand(99, 1);
      expect(
        handler.currentState.myHand.map((u) => u.id).toList(),
        ['c2', 'c1', 'c3'],
      );
    });
  });
}
