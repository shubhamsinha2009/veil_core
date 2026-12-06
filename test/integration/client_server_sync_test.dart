import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/data/repositories/auth_repository.dart';
import 'package:veil_core/core/di/service_locator.dart';
import 'package:veil_core/core/engine/data/handlers/websocket_session_handler.dart';
import 'package:veil_core/core/engine/domain/models/session_enums.dart';
import 'package:veil_core/core/engine/domain/models/session_state.dart';
import 'package:veil_core/core/engine/domain/models/unit.dart';
import 'package:veil_core/core/services/audio/audio_service_interface.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockAudioService extends Mock implements AudioService {}

class MockUser extends Mock implements User {}

class _SyncClient {
  final WebSocket socket;
  String? userId;
  String? sessionId;
  String name = 'Player';
  bool inRoom = false;
  List<Map<String, String>> hand = [];

  _SyncClient(this.socket);
}

/// Embedded in-process WebSocket server implementing the `veil_server` JSON
/// protocol (`AUTH` -> `AUTH_OK`, `JOIN_ROOM` -> `GAME_STATE`,
/// `PLAY_CARDS` / `PASS` -> `GAME_STATE` + `GAME_ACTION`, `CHAT` -> `CHAT`).
class _EmbeddedVeilSyncServer {
  final HttpServer _httpServer;
  final List<_SyncClient> _clients = [];

  String _phase = 'lobby';
  String? _activePlayerId;
  int _pileCount = 0;
  int? _startTime;
  Map<String, dynamic>? _lastMove;
  final List<String> _gameLog = [];
  int _eventSeq = 0;

  _EmbeddedVeilSyncServer._(this._httpServer) {
    _httpServer.listen(_handleRequest);
  }

  static Future<_EmbeddedVeilSyncServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _EmbeddedVeilSyncServer._(server);
  }

  String get wsUrl => 'ws://127.0.0.1:${_httpServer.port}/ws';

  Future<void> _handleRequest(HttpRequest request) async {
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final socket = await WebSocketTransformer.upgrade(request);
    final client = _SyncClient(socket);
    _clients.add(client);

    socket.listen(
      (raw) => _handleMessage(client, raw),
      onDone: () => _clients.remove(client),
      onError: (_) => _clients.remove(client),
    );
  }

  void _handleMessage(_SyncClient client, dynamic raw) {
    final msg = jsonDecode(raw as String) as Map<String, dynamic>;
    final type = msg['type'] as String?;
    final data = (msg['data'] as Map?)?.cast<String, dynamic>() ?? const {};

    switch (type) {
      case 'PING':
        _send(client, {'type': 'PONG'});
        break;

      case 'AUTH':
        final token = data['token'] as String? ?? 'mock_player';
        final name = data['name'] as String? ?? 'Player';
        final index = _clients.indexOf(client) + 1;
        client.userId = token == 'token-p1'
            ? 'player-1'
            : (token == 'token-p2' ? 'player-2' : 'player-$index');
        client.sessionId = 'sess-$index';
        client.name = name;

        _send(client, {
          'type': 'AUTH_OK',
          'data': {
            'userId': client.userId,
            'sessionId': client.sessionId,
            'stats': {
              'userId': client.userId,
              'name': client.name,
              'gamesPlayed': 4,
              'wins': 2,
              'losses': 2,
              'rank': 'Ace',
              'coins': 500,
            },
          },
        });
        break;

      case 'JOIN_ROOM':
        client.inRoom = true;
        final roomClients = _roomClients;
        if (roomClients.length >= 2 && _phase == 'lobby') {
          _startMatch(roomClients);
        } else {
          _broadcastGameState();
        }
        break;

      case 'PLAY_CARDS':
        final cardIds = (data['cardIds'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList();
        final declaredRank = data['declaredRank'] as String? ?? 'ace';
        client.hand.removeWhere((card) => cardIds.contains(card['id']));
        _pileCount += cardIds.length;
        _phase = 'challenging';

        final roomClients = _roomClients;
        final nextClient = roomClients.firstWhere(
          (c) => c.userId != client.userId,
          orElse: () => client,
        );
        _activePlayerId = nextClient.userId;
        _lastMove = {
          'playerId': client.userId,
          'declaredRank': declaredRank,
        };
        _gameLog.insert(
          0,
          '${client.name} played ${cardIds.length} ${declaredRank}s',
        );

        final eventId = 'evt-play-${++_eventSeq}';
        _broadcastGameState(
          lastEvent: 'cardsPlayed',
          lastEventActorId: client.userId,
          lastEventCardCount: cardIds.length,
          lastEventId: eventId,
        );
        _broadcast({
          'type': 'GAME_ACTION',
          'data': {
            'action': 'PLAY_CARDS',
            'data': {
              'playerId': client.userId,
              'count': cardIds.length,
              'newPileCount': _pileCount,
              'nextPlayerId': _activePlayerId,
              'turnStartTime': _nowSec,
              'playerNewCardCount': client.hand.length,
            },
          },
        });
        break;

      case 'PASS':
        final roomClients = _roomClients;
        final nextClient = roomClients.firstWhere(
          (c) => c.userId != client.userId,
          orElse: () => client,
        );
        _activePlayerId = nextClient.userId;
        _phase = 'thinking';
        _gameLog.insert(0, '${client.name} passed');

        final eventId = 'evt-pass-${++_eventSeq}';
        _broadcastGameState(
          lastEvent: 'passed',
          lastEventActorId: client.userId,
          lastEventId: eventId,
        );
        _broadcast({
          'type': 'GAME_ACTION',
          'data': {
            'action': 'PASS',
            'data': {
              'playerId': client.userId,
              'nextPlayerId': _activePlayerId,
              'turnStartTime': _nowSec,
            },
          },
        });
        break;

      case 'CHAT':
        final message = data['message'] as String? ?? '';
        _broadcast({
          'type': 'CHAT',
          'data': {
            'senderId': client.userId,
            'senderName': client.name,
            'message': message,
            'time': _nowSec,
          },
        });
        break;
    }
  }

  List<_SyncClient> get _roomClients =>
      _clients.where((c) => c.inRoom && c.userId != null).toList();

  int get _nowSec => DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;

  void _startMatch(List<_SyncClient> roomClients) {
    _phase = 'thinking';
    _pileCount = 0;
    _startTime = _nowSec;
    _lastMove = null;
    _gameLog
      ..clear()
      ..add('Match started with ${roomClients.length} players.');

    roomClients[0].hand = [
      {'id': 'c1', 'type': 'spades', 'rank': 'ace'},
      {'id': 'c2', 'type': 'hearts', 'rank': 'two'},
    ];
    roomClients[1].hand = [
      {'id': 'c3', 'type': 'diamonds', 'rank': 'king'},
      {'id': 'c4', 'type': 'clubs', 'rank': 'three'},
    ];
    _activePlayerId = roomClients[0].userId;

    _broadcastGameState(
      lastEvent: 'shuffling',
      lastEventId: 'evt-start-${++_eventSeq}',
    );
  }

  void _broadcastGameState({
    String? lastEvent,
    String? lastEventActorId,
    int? lastEventCardCount,
    String? lastEventId,
  }) {
    final roomClients = _roomClients;
    final now = _nowSec;

    for (final recipient in roomClients) {
      _send(recipient, {
        'type': 'GAME_STATE',
        'data': {
          'roomId': 'sync-room-1',
          'phase': _phase,
          'participants': roomClients
              .map(
                (p) => {
                  'id': p.userId,
                  'sessionId': p.sessionId,
                  'name': p.name,
                  'avatarUrl': null,
                  'rank': 'Ace',
                  'cardCount': p.hand.length,
                  'isActive': p.userId == _activePlayerId,
                  'isDisconnected': false,
                },
              )
              .toList(),
          'myHand': recipient.hand,
          'pileCount': _pileCount,
          'activePlayerId': _activePlayerId,
          'startTime': _startTime,
          'turnStartTime': now,
          if (_lastMove != null) 'lastMove': _lastMove,
          'lastEvent': ?lastEvent,
          'lastEventActorId': ?lastEventActorId,
          'lastEventCardCount': ?lastEventCardCount,
          'lastEventId': ?lastEventId,
          'gameLog': List<String>.from(_gameLog),
        },
      });
    }
  }

  void _broadcast(Map<String, dynamic> payload) {
    for (final client in _roomClients) {
      _send(client, payload);
    }
  }

  void _send(_SyncClient client, Map<String, dynamic> payload) {
    if (client.socket.readyState == WebSocket.open) {
      client.socket.add(jsonEncode(payload));
    }
  }

  Future<void> close() async {
    for (final client in List<_SyncClient>.from(_clients)) {
      try {
        await client.socket.close();
      } catch (_) {}
    }
    _clients.clear();
    await _httpServer.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late final MockAuthRepository mockAuthRepository;
  late final MockAudioService mockAudioService;
  late final MockUser mockUser;

  setUpAll(() {
    registerFallbackValue(HapticType.light);

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (call) async => ['wifi'],
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      (call) async => null,
    );

    mockAuthRepository = MockAuthRepository();
    mockAudioService = MockAudioService();
    mockUser = MockUser();

    try {
      sl.authRepository = mockAuthRepository;
    } catch (_) {}
    try {
      sl.audioService = mockAudioService;
    } catch (_) {}
  });

  group('Client-Server Synchronization', () {
    late WebSocketSessionHandler client1;
    late WebSocketSessionHandler client2;
    _EmbeddedVeilSyncServer? server;
    late String wsUrl;

    setUp(() async {
      reset(mockAuthRepository);
      reset(mockAudioService);
      reset(mockUser);

      when(() => mockUser.uid).thenReturn('player-1');
      when(() => mockUser.displayName).thenReturn('Player One');
      when(() => mockUser.photoURL).thenReturn(null);
      when(
        () => mockUser.getIdToken(any()),
      ).thenAnswer((_) async => 'token-p1');
      when(() => mockAuthRepository.currentUser).thenReturn(mockUser);

      when(() => mockAudioService.playBgm(any())).thenAnswer((_) async {});
      when(() => mockAudioService.stopBgm()).thenAnswer((_) async {});
      when(() => mockAudioService.playSfx(any())).thenAnswer((_) async {});
      when(
        () => mockAudioService.triggerHaptic(any()),
      ).thenAnswer((_) async {});
      when(
        () => mockAudioService.playEmojiSound(any()),
      ).thenAnswer((_) async {});

      const defineUrl = String.fromEnvironment('VEIL_TEST_WS_URL');
      final envUrl = defineUrl.isNotEmpty
          ? defineUrl
          : Platform.environment['VEIL_TEST_WS_URL'];
      if (envUrl != null && envUrl.isNotEmpty) {
        wsUrl = envUrl;
      } else {
        server = await _EmbeddedVeilSyncServer.start();
        wsUrl = server!.wsUrl;
      }

      client1 = WebSocketSessionHandler();
      client2 = WebSocketSessionHandler();
    });

    tearDown(() async {
      await client1.dispose();
      await client2.dispose();
      await server?.close();
    });

    test(
      'Clients connect, authenticate, and receive synchronized initial GAME_STATE',
      () async {
        final thinkingFuture1 = client1.sessionStateStream.firstWhere(
          (s) =>
              s.currentPhase == SessionPhase.thinking &&
              s.participants.length == 2,
        );
        final thinkingFuture2 = client2.sessionStateStream.firstWhere(
          (s) =>
              s.currentPhase == SessionPhase.thinking &&
              s.participants.length == 2,
        );

        await client1.connect(wsUrl, 'token-p1', displayName: 'Player One');
        await client2.connect(wsUrl, 'token-p2', displayName: 'Player Two');

        expect(client1.connectionStatus, ConnectionStatus.connected);
        expect(client2.connectionStatus, ConnectionStatus.connected);

        client1.joinMatchmaking();
        client2.joinMatchmaking();

        final SessionState state1 = await thinkingFuture1.timeout(
          const Duration(seconds: 5),
        );
        final SessionState state2 = await thinkingFuture2.timeout(
          const Duration(seconds: 5),
        );

        expect(state1.currentPhase, SessionPhase.thinking);
        expect(state2.currentPhase, SessionPhase.thinking);
        expect(state1.participants.length, 2);
        expect(state2.participants.length, 2);
        expect(state1.pileCount, 0);
        expect(state2.pileCount, 0);
        expect(state1.myHand.length, 2);
        expect(state2.myHand.length, 2);
        expect(
          state1.participants.map((p) => p.unitCount).toList(),
          equals([2, 2]),
        );
        expect(
          state2.participants.map((p) => p.unitCount).toList(),
          equals([2, 2]),
        );
        expect(state1.activeParticipantId, 'me');
      },
    );

    test(
      'Message and action broadcasts stay synchronized across both clients',
      () async {
        final initialReady1 = client1.sessionStateStream.firstWhere(
          (s) =>
              s.currentPhase == SessionPhase.thinking &&
              s.participants.length == 2 &&
              s.myHand.isNotEmpty,
        );
        final initialReady2 = client2.sessionStateStream.firstWhere(
          (s) =>
              s.currentPhase == SessionPhase.thinking &&
              s.participants.length == 2 &&
              s.myHand.isNotEmpty,
        );

        await client1.connect(wsUrl, 'token-p1', displayName: 'Player One');
        await client2.connect(wsUrl, 'token-p2', displayName: 'Player Two');

        client1.joinMatchmaking();
        client2.joinMatchmaking();

        final start1 = await initialReady1.timeout(const Duration(seconds: 5));
        await initialReady2.timeout(const Duration(seconds: 5));

        final challengeSync1 = client1.sessionStateStream.firstWhere(
          (s) =>
              s.currentPhase == SessionPhase.challenging && s.pileCount == 1,
        );
        final challengeSync2 = client2.sessionStateStream.firstWhere(
          (s) =>
              s.currentPhase == SessionPhase.challenging && s.pileCount == 1,
        );

        final chatFuture1 = client1.chatStream.firstWhere(
          (m) => m['type'] == 'chat',
        );
        final chatFuture2 = client2.chatStream.firstWhere(
          (m) => m['type'] == 'chat',
        );

        client1.playCards([start1.myHand.first.id], UnitRank.ace);

        final afterPlay1 = await challengeSync1.timeout(
          const Duration(seconds: 5),
        );
        final afterPlay2 = await challengeSync2.timeout(
          const Duration(seconds: 5),
        );

        expect(afterPlay1.currentPhase, SessionPhase.challenging);
        expect(afterPlay2.currentPhase, SessionPhase.challenging);
        expect(afterPlay1.pileCount, 1);
        expect(afterPlay2.pileCount, 1);
        expect(
          afterPlay1.participants.map((p) => p.unitCount).toList(),
          equals([1, 2]),
        );
        expect(
          afterPlay2.participants.map((p) => p.unitCount).toList(),
          equals([1, 2]),
        );
        expect(client1.lastRankClaimed, UnitRank.ace);
        expect(client2.lastRankClaimed, UnitRank.ace);

        client1.sendChatMessage('Synchronized hello!');

        final chat1 = await chatFuture1.timeout(const Duration(seconds: 5));
        final chat2 = await chatFuture2.timeout(const Duration(seconds: 5));

        expect(chat1['message'], 'Synchronized hello!');
        expect(chat2['message'], 'Synchronized hello!');
        expect(chat1['senderId'], chat2['senderId']);
      },
    );
  });
}
