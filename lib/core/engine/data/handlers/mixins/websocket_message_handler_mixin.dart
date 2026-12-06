import 'dart:convert';
import '../../../../config/feature_flags.dart';
import '../../../../di/service_locator.dart';
import '../../../../error/failure.dart';
import '../../../../notifications/bloc/app_notification_event.dart';
import '../../../../../../features/auth/domain/models/user_stats.dart';
import '../../../../../../features/challenges/domain/models/daily_challenge.dart';
import '../../../../../../features/profile/domain/models/match_history_item.dart';
import '../../../../../../features/social/domain/models/friend_record.dart';
import '../../../../constants/sound_assets.dart';
import '../../../../services/audio/audio_service_interface.dart';
import '../../../domain/models/game_move.dart';
import '../../../domain/models/participant.dart';
import '../../../domain/models/room_event.dart';
import '../../../domain/models/session_enums.dart';
import '../../../domain/models/session_state.dart';
import '../../../domain/models/unit.dart';
import '../../../../utils/app_logger.dart';
import 'websocket_handler_base.dart';

mixin WebSocketMessageHandlerMixin on WebSocketHandlerBase {
  SessionEventType _lastEventType = SessionEventType.none;
  int _lastEventTimestamp = 0;

  SessionEventType get lastEventType => _lastEventType;
  int get lastEventTimestamp => _lastEventTimestamp;

  bool get _isVoiceChatEnabled {
    try {
      return FeatureFlags.enableVoiceChat;
    } catch (_) {
      return false;
    }
  }

  String? _currentMySessionId() {
    for (final p in currentSessionState.participants) {
      if (p.isMe && p.sessionId != null && p.sessionId!.isNotEmpty) {
        return p.sessionId;
      }
    }
    return null;
  }

  String? _normalizePlayerId(
    String? rawId,
    String? myId, {
    String? mySessionId,
  }) {
    if (rawId == null || rawId.isEmpty) return rawId;
    if (rawId == 'me') return 'me';
    if (myId != null && rawId == myId) return 'me';
    if (mySessionId != null &&
        mySessionId.isNotEmpty &&
        rawId == mySessionId) {
      return 'me';
    }
    return rawId;
  }

  UnitRank? _parseUnitRank(String? rawRank) {
    if (rawRank == null || rawRank.isEmpty) return null;
    final lower = rawRank.toLowerCase();
    for (final r in UnitRank.values) {
      if (r.name == lower) return r;
    }
    return null;
  }

  void handleMessage(dynamic data) {
    lastMessageTime = DateTime.now(); // Reset watchdog

    try {
      final msg = jsonDecode(data as String) as Map<String, dynamic>;
      final type = msg['type'] as String;

      if (type != 'PONG') {
        AppLogger.sessionEvent('📥 [WebSocket] Received: $type');
      }

      if (type == 'PONG') {
        AppLogger.sessionEvent('🏓 [WebSocket] PONG'); // Heartbeat response
        return;
      }

      switch (type) {
        case 'AUTH_OK':
          authTimeoutTimer?.cancel();
          final authData = msg['data'] is Map<String, dynamic>
              ? msg['data'] as Map<String, dynamic>
              : <String, dynamic>{};
          AppLogger.sessionEvent(
            '✅ Auth successful: $authData (ID: $connectionId)',
          );
          connectionStatus = ConnectionStatus.connected;

          if (connectionCompleter != null &&
              !connectionCompleter!.isCompleted) {
            connectionCompleter!.complete();
          }

          onAuthSuccess(authData);
          break;

        case 'STATS_UPDATE':
          if (msg['data'] is Map<String, dynamic>) {
            _processStatsUpdate(msg['data'] as Map<String, dynamic>);
          }
          break;

        case 'AUTH_FAIL':
          _processAuthFail(
            msg['data'] is Map<String, dynamic>
                ? msg['data'] as Map<String, dynamic>
                : <String, dynamic>{},
          );
          break;

        case 'GAME_STATE':
          if (msg['data'] is Map<String, dynamic>) {
            handleGameState(msg['data'] as Map<String, dynamic>);
          }
          break;

        case 'GAME_ACTION':
          if (msg['data'] is Map<String, dynamic>) {
            handleGameAction(msg['data'] as Map<String, dynamic>);
          }
          break;

        case 'ERROR':
          _processError(
            msg['data'] is Map<String, dynamic>
                ? msg['data'] as Map<String, dynamic>
                : <String, dynamic>{},
          );
          break;

        case 'LEADERBOARD_DATA':
          _processLeaderboardData((msg['data'] as List<dynamic>?) ?? []);
          break;

        case 'FRIEND_LIST':
          _processFriendList((msg['data'] as List<dynamic>?) ?? []);
          break;

        case 'ROOM_CREATED':
          if (msg['data'] is Map<String, dynamic>) {
            _processRoomCreated(msg['data'] as Map<String, dynamic>);
          }
          break;

        case 'ROOM_JOINED':
          if (msg['data'] is Map<String, dynamic>) {
            _processRoomJoined(msg['data'] as Map<String, dynamic>);
          }
          break;

        case 'ROOM_UPDATE':
          if (msg['data'] is Map<String, dynamic>) {
            _processRoomUpdate(msg['data'] as Map<String, dynamic>);
          }
          break;

        case 'CHALLENGES_DATA':
          _processChallengesData((msg['data'] as List<dynamic>?) ?? []);
          break;

        case 'CHALLENGE_CLAIM_OK':
          if (msg['data'] is Map<String, dynamic>) {
            _processChallengeClaimOk(msg['data'] as Map<String, dynamic>);
          }
          break;

        case 'CHAT':
          if (msg['data'] is Map<String, dynamic>) {
            _processChat(Map<String, dynamic>.from(msg['data'] as Map));
          }
          break;

        case 'EMOJI':
          if (msg['data'] is Map<String, dynamic>) {
            _processEmoji(Map<String, dynamic>.from(msg['data'] as Map));
          }
          break;

        case 'TYPING':
          if (msg['data'] is Map<String, dynamic>) {
            _processTyping(Map<String, dynamic>.from(msg['data'] as Map));
          }
          break;

        case 'MATCH_HISTORY_DATA':
          _processMatchHistoryData((msg['data'] as List<dynamic>?) ?? []);
          break;

        case 'VOICE_STATE':
          if (msg['data'] is Map<String, dynamic>) {
            final voiceData = Map<String, dynamic>.from(msg['data'] as Map);
            if (_isVoiceChatEnabled) {
              receiveVoiceState(voiceData);
            } else {
              AppLogger.sessionEvent(
                '🎙️ [WebSocket] VOICE_STATE received (voice disabled)',
              );
            }
          }
          break;

        case 'VOICE_SDP':
          if (msg['data'] is Map<String, dynamic>) {
            final sdpData = Map<String, dynamic>.from(msg['data'] as Map);
            if (_isVoiceChatEnabled) {
              handleVoiceSdp(sdpData);
            } else {
              AppLogger.sessionEvent(
                '🎙️ [WebSocket] VOICE_SDP received (voice disabled)',
              );
            }
          }
          break;

        case 'VOICE_ICE':
          if (msg['data'] is Map<String, dynamic>) {
            final iceData = Map<String, dynamic>.from(msg['data'] as Map);
            if (_isVoiceChatEnabled) {
              handleVoiceIce(iceData);
            } else {
              AppLogger.sessionEvent(
                '🎙️ [WebSocket] VOICE_ICE received (voice disabled)',
              );
            }
          }
          break;

        case 'SYSTEM_ALERT':
          _processSystemAlert(msg['data']);
          break;
      }
    } catch (e, stack) {
      AppLogger.sessionError(
        'Error handling WebSocket message',
        exception: e,
        stackTrace: stack,
      );
    }
  }

  // Implementation methods
  void _processStatsUpdate(Map<String, dynamic> data) {
    try {
      final stats = UserStats.fromJson(data);
      lastStats = stats;
      if (!statsController.isClosed) {
        statsController.add(stats);
      }
      AppLogger.info('Stats updated: ${stats.wins} wins, ${stats.rank} rank');
    } catch (e) {
      AppLogger.sessionError('Failed to parse stats update', exception: e);
    }
  }

  void _processAuthFail(Map<String, dynamic> data) {
    AppLogger.warning('Auth failed: $data');
    if (!errorController.isClosed) {
      errorController.add(
        AuthFailure(data['message'] as String? ?? 'Authentication failed', data),
      );
    }
  }

  void _processError(Map<String, dynamic> errorData) {
    final code = errorData['code'] as String? ?? 'SERVER_ERROR';
    final message = errorData['message'] as String? ?? 'Unknown server error';
    AppLogger.sessionError('Server Error [$code]: $message');

    if (!errorController.isClosed) {
      errorController.add(ServerFailure(message, errorData));
    }

    const roomErrorCodes = {
      'ROOM_NOT_FOUND',
      'ACCESS_DENIED',
      'INVALID_PASSWORD',
      'ROOM_FULL',
      'ALREADY_IN_ROOM',
      'INSUFFICIENT_FUNDS',
    };
    if (roomErrorCodes.contains(code) && !roomEventController.isClosed) {
      roomEventController.add(RoomError(code: code, message: message));
    }
  }

  void _processLeaderboardData(List<dynamic> data) {
    try {
      final leaderboard = data
          .map((u) => UserStats.fromJson(u as Map<String, dynamic>))
          .toList();
      if (!leaderboardController.isClosed) {
        leaderboardController.add(leaderboard);
      }
    } catch (e) {
      AppLogger.sessionError('Failed to parse leaderboard', exception: e);
    }
  }

  void _processFriendList(List<dynamic> data) {
    try {
      final friends = data
          .map((f) => FriendRecord.fromJson(f as Map<String, dynamic>))
          .toList();
      currentFriends = friends;
      if (!friendsController.isClosed) {
        friendsController.add(friends);
      }
    } catch (e) {
      AppLogger.sessionError('Failed to parse friend list', exception: e);
    }
  }

  void _processRoomCreated(Map<String, dynamic> data) {
    try {
      final evt = RoomCreated.fromJson(data);
      final resolvedRoomId =
          evt.roomCode.isNotEmpty ? evt.roomCode : evt.roomId;
      if (resolvedRoomId.isNotEmpty) {
        currentSessionState = currentSessionState.copyWith(
          roomId: resolvedRoomId,
          roomCode: evt.roomCode.isNotEmpty ? evt.roomCode : null,
          createdAt: evt.createdAt ?? currentSessionState.createdAt,
        );
        if (!stateStreamController.isClosed) {
          stateStreamController.add(currentSessionState);
        }
      }
      if (!roomEventController.isClosed) {
        roomEventController.add(evt);
      }
    } catch (e) {
      AppLogger.sessionError('Failed to parse ROOM_CREATED', exception: e);
    }
  }

  void _processRoomJoined(Map<String, dynamic> data) {
    try {
      final evt = RoomJoined.fromJson(data);
      if (evt.roomCode.isNotEmpty) {
        currentSessionState = currentSessionState.copyWith(
          roomId: evt.roomCode,
          roomCode: evt.roomCode,
          createdAt: evt.createdAt ?? currentSessionState.createdAt,
        );
        if (!stateStreamController.isClosed) {
          stateStreamController.add(currentSessionState);
        }
      }
      if (!roomEventController.isClosed) {
        roomEventController.add(evt);
      }
    } catch (e) {
      AppLogger.sessionError('Failed to parse ROOM_JOINED', exception: e);
    }
  }

  void _processRoomUpdate(Map<String, dynamic> data) {
    try {
      final currentUserId = sl.authRepository.currentUser?.uid;
      final evt = RoomUpdated.fromJson(data, currentUserId: currentUserId);
      AppLogger.sessionEvent(
        '🏠 [WebSocket] Room Update: ${evt.participants.length} players',
      );
      for (final p in evt.participants) {
        pNames[p.id] = p.name;
      }
      currentSessionState = currentSessionState.copyWith(
        roomId: evt.roomCode.isNotEmpty
            ? evt.roomCode
            : currentSessionState.roomId,
        roomCode: evt.roomCode.isNotEmpty
            ? evt.roomCode
            : currentSessionState.roomCode,
        participants: evt.participants,
        createdAt: evt.createdAt ?? currentSessionState.createdAt,
      );
      if (!stateStreamController.isClosed) {
        stateStreamController.add(currentSessionState);
      }
      if (!roomEventController.isClosed) {
        roomEventController.add(evt);
      }
    } catch (e) {
      AppLogger.sessionError('Failed to parse ROOM_UPDATE', exception: e);
    }
  }

  void _processChallengesData(List<dynamic> data) {
    try {
      final challenges = data
          .map((c) => DailyChallenge.fromJson(c as Map<String, dynamic>))
          .toList();
      if (!challengesController.isClosed) {
        challengesController.add(challenges);
      }
    } catch (e) {
      AppLogger.sessionError('Failed to parse challenges', exception: e);
    }
  }

  void _processChallengeClaimOk(Map<String, dynamic> data) {
    try {
      if (!challengeClaimResultController.isClosed) {
        challengeClaimResultController.add(data);
      }
      sl.audioService.playSfx(SoundAssets.turnAlert);
    } catch (e) {
      AppLogger.sessionError(
        'Failed to parse challenge claim reward',
        exception: e,
      );
    }
  }

  void _processChat(Map<String, dynamic> data) {
    try {
      final senderId = data['senderId'] as String?;
      if (senderId != null && blockedUserIds.contains(senderId)) {
        AppLogger.info('Suppressed chat from blocked user: $senderId');
        return;
      }
      final myId = sl.authRepository.currentUser?.uid;
      final mySessionId = _currentMySessionId();
      if (senderId != null &&
          ((mySessionId != null && senderId == mySessionId) ||
              (myId != null && senderId == myId))) {
        data['senderId'] = 'me';
      }
      data['type'] = 'chat';
      if (!chatController.isClosed) {
        chatController.add(data);
      }
    } catch (e) {
      AppLogger.sessionError('Failed to parse chat message', exception: e);
    }
  }

  void _processEmoji(Map<String, dynamic> data) {
    try {
      final senderId = data['senderId'] as String?;
      if (senderId != null && blockedUserIds.contains(senderId)) {
        AppLogger.info('Suppressed emoji from blocked user: $senderId');
        return;
      }
      final myId = sl.authRepository.currentUser?.uid;
      final mySessionId = _currentMySessionId();
      if (senderId != null &&
          ((mySessionId != null && senderId == mySessionId) ||
              (myId != null && senderId == myId))) {
        data['senderId'] = 'me';
      }
      data['type'] = 'emoji';
      if (!chatController.isClosed) {
        chatController.add(data);
      }
      final emojiId = data['emojiId'] as String?;
      if (emojiId != null && emojiId.isNotEmpty) {
        sl.audioService.playEmojiSound(emojiId);
      }
    } catch (e) {
      AppLogger.sessionError('Failed to parse emoji message', exception: e);
    }
  }

  void _processTyping(Map<String, dynamic> data) {
    try {
      final rawSenderId = data['senderId'] as String?;
      final isTyping = data['isTyping'] as bool? ?? false;
      if (rawSenderId == null || blockedUserIds.contains(rawSenderId)) {
        return;
      }
      final myId = sl.authRepository.currentUser?.uid;
      final normalizedSenderId = _normalizePlayerId(
        rawSenderId,
        myId,
        mySessionId: _currentMySessionId(),
      );
      if (normalizedSenderId == null) return;

      onTypingStatusChanged(normalizedSenderId, isTyping);
    } catch (e) {
      AppLogger.sessionError('Failed to parse typing message', exception: e);
    }
  }

  void _processSystemAlert(dynamic data) {
    try {
      String? message;
      if (data is Map<String, dynamic>) {
        message = data['message'] as String?;
      } else if (data is String) {
        message = data;
      }
      if (message != null && message.trim().isNotEmpty) {
        AppLogger.sessionEvent('📢 [WebSocket] SYSTEM_ALERT: $message');
        try {
          sl.notificationBloc.add(ShowInfoNotification(message));
        } catch (e) {
          AppLogger.warning(
            'Unable to dispatch SYSTEM_ALERT notification: $e',
          );
        }
      }
    } catch (e) {
      AppLogger.sessionError('Failed to parse SYSTEM_ALERT', exception: e);
    }
  }

  void _processMatchHistoryData(List<dynamic> data) {
    try {
      final history = data
          .map(
            (item) => MatchHistoryItem.fromJson(item as Map<String, dynamic>),
          )
          .toList();
      if (!matchHistoryController.isClosed) {
        matchHistoryController.add(history);
      }
    } catch (e) {
      AppLogger.sessionError(
        'Failed to parse match history data',
        exception: e,
      );
    }
  }

  void handleGameState(Map<String, dynamic> stateData) {
    // Standardize logs
    final phaseStr = stateData['phase'] as String? ?? 'lobby';
    final players = (stateData['participants'] as List?)?.length ?? 0;
    AppLogger.sessionEvent(
      '📊 [WebSocket] GAME_STATE: Phase: $phaseStr, Players: $players',
    );

    // Parse participants (Do this EARLY so we can use names & sessionId mapping)
    final myId = sl.authRepository.currentUser?.uid;
    final participantsList = stateData['participants'] as List<dynamic>? ?? [];
    String? mySessionId;
    final participants = participantsList.map((p) {
      final pMap = p as Map<String, dynamic>;
      final pId = pMap['id'] as String?; // Might be null for others
      final sessionId = pMap['sessionId'] as String? ?? '';
      final isMe =
          (pId != null && myId != null && pId == myId) || pId == 'me';
      if (isMe && sessionId.isNotEmpty) {
        mySessionId = sessionId;
      }
      final participantId = isMe ? 'me' : (pId ?? sessionId);
      final participantName = pMap['name'] as String? ?? 'Player';

      // ✅ FIX: Populate pNames map for UI display
      pNames[participantId] = participantName;

      return Participant(
        id: participantId,
        sessionId: sessionId,
        name: participantName,
        avatarUrl: pMap['avatarUrl'] as String?,
        rank: pMap['rank'] as String?,
        unitCount: (pMap['cardCount'] as num?)?.toInt() ?? 0,
        isMe: isMe,
        isActive: pMap['isActive'] as bool? ?? false,
        isDisconnected: pMap['isDisconnected'] as bool? ?? false,
      );
    }).toList();

    // Parse my hand
    final myHandList = stateData['myHand'] as List<dynamic>? ?? [];
    final myHand = myHandList.map((c) {
      final card = c as Map<String, dynamic>;
      return Unit(
        id: card['id'] as String? ?? '',
        type: UnitType.values.firstWhere(
          (t) => t.name == card['type'],
          orElse: () => UnitType.spades,
        ),
        rank: UnitRank.values.firstWhere(
          (r) => r.name == card['rank'],
          orElse: () => UnitRank.two,
        ),
      );
    }).toList();

    // Parse phase
    final phase = SessionPhase.values.firstWhere(
      (p) => p.name == phaseStr,
      orElse: () => SessionPhase.lobby,
    );

    final activeId = stateData['activePlayerId'] as String?;
    final normalizedActiveId = _normalizePlayerId(
      activeId,
      myId,
      mySessionId: mySessionId,
    );

    // Audio Triggers based on State Changes
    final previousPhase = currentSessionState.currentPhase;
    // Detect Turn Start
    if (previousPhase != SessionPhase.thinking &&
        phase == SessionPhase.thinking) {
      if (normalizedActiveId == 'me') {
        try {
          sl.audioService.playSfx(SoundAssets.turnAlert);
          sl.audioService.triggerHaptic(HapticType.heavy);
        } catch (e) {
          AppLogger.sessionError('Audio error (turn alert)', exception: e);
        }
      }
    }
    // Detect Challenge
    if (previousPhase != SessionPhase.challenging &&
        phase == SessionPhase.challenging) {
      try {
        sl.audioService.playSfx(SoundAssets.challenge);
        sl.audioService.triggerHaptic(HapticType.error); // Alert vibration
      } catch (e) {
        AppLogger.sessionError('Audio error (challenge)', exception: e);
      }
    }

    // BGM Lifecycle
    if (previousPhase == SessionPhase.lobby && phase != SessionPhase.lobby) {
      try {
        sl.audioService.stopBgm();
      } catch (e) {
        AppLogger.sessionError('Audio error (stop bgm)', exception: e);
      }
    }
    if (previousPhase != SessionPhase.lobby && phase == SessionPhase.lobby) {
      try {
        sl.audioService.playBgm(SoundAssets.lobbyAmbience);
      } catch (e) {
        AppLogger.error('Audio error (resume bgm)', exception: e);
      }
    }

    // Parse rich event data
    final lastEvent = stateData['lastEvent'] as String?;
    final actorId = stateData['lastEventActorId'] as String?;
    if (lastEvent != null) {
      var logMsg = '🎬 [WebSocket] Last Event: $lastEvent';
      if (actorId != null && actorId.isNotEmpty) {
        final actorName = participants
            .firstWhere(
              (p) => p.sessionId == actorId || p.id == actorId,
              orElse: () => Participant(
                id: 'unknown',
                sessionId: 'unknown',
                name: actorId,
                unitCount: 0,
                isMe: false,
              ),
            )
            .name;

        logMsg += ' by $actorName';
      }
      AppLogger.sessionEvent(logMsg);
    }
    final cardCount = (stateData['lastEventCardCount'] as num?)?.toInt() ?? 0;
    isBluffSuccessful = stateData['isBluffSuccessful'] as bool?;

    // Parse gameLog
    final logData = stateData['gameLog'] as List<dynamic>?;
    if (logData != null) {
      gameLog.clear();
      gameLog.addAll(logData.map((e) => e.toString()));
      AppLogger.sessionEvent(
        '📜 [WebSocket] Game Log History (${gameLog.length} entries):',
      );
      for (final entry in gameLog) {
        AppLogger.info('   - $entry');
      }
    }

    // Map actor IDs to 'me'
    activeEventActorId = _normalizePlayerId(
      actorId,
      myId,
      mySessionId: mySessionId,
    );
    lastCountClaimed = cardCount;
    isRevealingBluff = phase == SessionPhase.revealing;

    final declaredRank = _parseUnitRank(stateData['declaredRank'] as String?);

    // Parse lastMove if present
    final lastMoveData = stateData['lastMove'] as Map<String, dynamic>?;
    if (lastMoveData != null) {
      final movePlayerId = lastMoveData['playerId'] as String? ?? '';
      final declaredRankStr = lastMoveData['declaredRank'] as String?;
      final actualCardsRaw = lastMoveData['actualCards'] as List<dynamic>?;
      final actualUnits = actualCardsRaw != null
          ? actualCardsRaw.map((c) {
              final card = c as Map<String, dynamic>;
              return Unit(
                id: card['id'] as String? ?? '',
                type: UnitType.values.firstWhere(
                  (t) => t.name == card['type'],
                  orElse: () => UnitType.spades,
                ),
                rank: UnitRank.values.firstWhere(
                  (r) => r.name == card['rank'],
                  orElse: () => UnitRank.two,
                ),
              );
            }).toList()
          : const <Unit>[];

      lastMove = GameMove(
        playerId:
            _normalizePlayerId(
              movePlayerId,
              myId,
              mySessionId: mySessionId,
            ) ??
            '',
        declaredRank:
            _parseUnitRank(declaredRankStr) ?? declaredRank ?? UnitRank.two,
        actualUnits: actualUnits,
      );
      lastRankClaimed = lastMove?.declaredRank;
    } else {
      lastMove = null; // Clear it if null
      lastRankClaimed = declaredRank;
    }

    // Populate lastBluffWinnerId / lastBluffLoserId for bluff stats (#71)
    if (phase == SessionPhase.lobby || lastEvent == 'shuffling') {
      lastBluffWinnerId = null;
      lastBluffLoserId = null;
    } else {
      final explicitWinner = stateData['lastBluffWinnerId'] as String?;
      final explicitLoser = stateData['lastBluffLoserId'] as String?;
      if (explicitWinner != null || explicitLoser != null) {
        lastBluffWinnerId = _normalizePlayerId(
          explicitWinner,
          myId,
          mySessionId: mySessionId,
        );
        lastBluffLoserId = _normalizePlayerId(
          explicitLoser,
          myId,
          mySessionId: mySessionId,
        );
      } else if (phase == SessionPhase.revealing && lastMove != null) {
        final challengerId = activeEventActorId;
        final blufferId = lastMove!.playerId;
        if (isBluffSuccessful == true) {
          lastBluffWinnerId = challengerId;
          lastBluffLoserId = blufferId;
        } else if (isBluffSuccessful == false) {
          lastBluffWinnerId = blufferId;
          lastBluffLoserId = challengerId;
        }
      } else if (lastEvent == 'cardsPickedUp') {
        lastBluffLoserId ??= activeEventActorId;
        lastBluffWinnerId ??= normalizedActiveId;
      } else if (lastEvent == 'cardsPlayed' || lastEvent == 'pileDiscarded') {
        lastBluffWinnerId = null;
        lastBluffLoserId = null;
      }
    }

    final incomingRoomId = stateData['roomId'] as String?;
    final resolvedRoomId = (incomingRoomId != null && incomingRoomId.isNotEmpty)
        ? incomingRoomId
        : (currentSessionState.roomId.isNotEmpty &&
                  currentSessionState.roomId != '000'
              ? currentSessionState.roomId
              : '000');

    final rawWinnerId = stateData['winnerId'] as String?;
    final normalizedWinnerId =
        (rawWinnerId == null || rawWinnerId.isEmpty)
            ? null
            : _normalizePlayerId(
                rawWinnerId,
                myId,
                mySessionId: mySessionId,
              );

    final incomingRoomCode = stateData['roomCode'] as String?;
    final resolvedRoomCode =
        (incomingRoomCode != null && incomingRoomCode.isNotEmpty)
        ? incomingRoomCode
        : currentSessionState.roomCode;

    final newState = SessionState(
      roomId: resolvedRoomId,
      roomCode: resolvedRoomCode,
      participants: participants,
      myHand: myHand,
      pileCount: (stateData['pileCount'] as num?)?.toInt() ?? 0,
      currentPhase: phase,
      activeParticipantId:
          participants.any(
            (p) =>
                p.isMe &&
                (p.id == activeId ||
                    p.sessionId == activeId ||
                    (myId != null && activeId == myId)),
          )
          ? 'me'
          : normalizedActiveId,
      currentRank: declaredRank ?? lastMove?.declaredRank,
      startTime: (stateData['startTime'] as num?)?.toInt(),
      turnStartTime: (stateData['turnStartTime'] as num?)?.toInt(),
      turnTimerS:
          (stateData['turnTimeoutSecs'] as num?)?.toInt() ??
          (stateData['turnTimerS'] as num?)?.toInt(),
      isSpectator: stateData['isSpectator'] as bool? ?? false,
      isSyncing: false, // Reset syncing flag on full state sync
      createdAt: (stateData['createdAt'] as num?)?.toInt(),
      winnerId: normalizedWinnerId,
    );

    currentSessionState = newState;
    if (!stateStreamController.isClosed) {
      stateStreamController.add(newState);

      // Log Active Player Name
      String activeName = newState.activeParticipantId ?? 'None';
      if (newState.activeParticipantId != null) {
        if (newState.activeParticipantId == 'me') {
          activeName = 'You';
        } else {
          activeName = participants
              .firstWhere(
                (p) => p.id == newState.activeParticipantId,
                orElse: () => Participant(
                  id: 'unknown',
                  sessionId: 'unknown',
                  name: newState.activeParticipantId!,
                  unitCount: 0,
                  isMe: false,
                ),
              )
              .name;
        }
      }
      AppLogger.sessionEvent('🧑 [WebSocket] Active Player: $activeName');
    }

    // Emit events based on lastEvent from server
    final lastEventId = stateData['lastEventId'] as String?;

    if (lastEvent != null && !eventController.isClosed) {
      if (lastEventId != null && lastEventId == lastProcessedEventId) {
        // Duplicate event, ignore
      } else {
        if (lastEventId != null) {
          lastProcessedEventId = lastEventId;
        }

        switch (lastEvent) {
          case 'cardsPlayed':
            _lastEventType = SessionEventType.cardsPlayed;
            _lastEventTimestamp = DateTime.now().millisecondsSinceEpoch;
            eventController.add(SessionEventType.cardsPlayed);
            break;
          case 'passed':
            _lastEventType = SessionEventType.passed;
            _lastEventTimestamp = DateTime.now().millisecondsSinceEpoch;
            eventController.add(SessionEventType.passed);
            break;
          case 'bluffCalled':
            _lastEventType = SessionEventType.bluffCalled;
            _lastEventTimestamp = DateTime.now().millisecondsSinceEpoch;
            eventController.add(SessionEventType.bluffCalled);
            break;
          case 'bluffRevealed':
            _lastEventType = SessionEventType.bluffRevealed;
            _lastEventTimestamp = DateTime.now().millisecondsSinceEpoch;
            eventController.add(SessionEventType.bluffRevealed);
            break;
          case 'pileDiscarded':
            _lastEventType = SessionEventType.pileDiscarded;
            _lastEventTimestamp = DateTime.now().millisecondsSinceEpoch;
            eventController.add(SessionEventType.pileDiscarded);
            break;
          case 'cardsPickedUp':
            _lastEventType = SessionEventType.cardsPickedUp;
            _lastEventTimestamp = DateTime.now().millisecondsSinceEpoch;
            eventController.add(SessionEventType.cardsPickedUp);
            break;
          case 'shuffling':
            _lastEventType = SessionEventType.shuffling;
            _lastEventTimestamp = DateTime.now().millisecondsSinceEpoch;
            eventController.add(SessionEventType.shuffling);
            break;
        }
      }
    }

    // fallback for phase changes if lastEvent is missing
    if (lastEvent == null) {
      if (phase == SessionPhase.thinking) {
        if (!eventController.isClosed) {
          eventController.add(SessionEventType.turnChanged);
        }
      }
    }
  }

  void handleGameAction(Map<String, dynamic> actionData) {
    try {
      final action = actionData['action'] as String?;
      final data = actionData['data'] is Map<String, dynamic>
          ? actionData['data'] as Map<String, dynamic>
          : <String, dynamic>{};

      if (action == null) return;

      AppLogger.sessionEvent(
        '⚙️ [WebSocket] Game Action: $action | Data: $data',
      );

      final myId = sl.authRepository.currentUser?.uid;
      final mySessionId = _currentMySessionId();
      final eventId =
          (data['eventId'] ?? actionData['eventId']) as String?;

      switch (action) {
        case 'PLAY_CARDS':
          final playerId = data['playerId'] as String?;
          final normalizedPlayerId = _normalizePlayerId(
            playerId,
            myId,
            mySessionId: mySessionId,
          );
          final count = (data['count'] as num?)?.toInt() ?? 0;
          final newPileCount = (data['newPileCount'] as num?)?.toInt() ?? 0;
          final nextPlayerId = data['nextPlayerId'] as String?;
          final normalizedNextPlayerId = _normalizePlayerId(
            nextPlayerId,
            myId,
            mySessionId: mySessionId,
          );
          final turnStartTime = (data['turnStartTime'] as num?)?.toInt();
          final playerNewCardCount =
              (data['playerNewCardCount'] as num?)?.toInt();
          final declaredRank =
              _parseUnitRank(data['declaredRank'] as String?) ??
              currentSessionState.currentRank ??
              lastRankClaimed;

          if (normalizedPlayerId != null && declaredRank != null) {
            lastMove = GameMove(
              playerId: normalizedPlayerId,
              declaredRank: declaredRank,
              actualUnits: const [],
            );
            lastRankClaimed = declaredRank;
          }

          final updatedParticipants = currentSessionState.participants.map((p) {
            final isActor =
                playerId != null &&
                ((p.isMe &&
                        (playerId == myId ||
                            playerId == p.sessionId ||
                            playerId == 'me')) ||
                    (!p.isMe &&
                        (p.id == playerId || p.sessionId == playerId)));
            final isNextActive = normalizedNextPlayerId != null
                ? (p.id == normalizedNextPlayerId ||
                      p.sessionId == nextPlayerId)
                : p.isActive;
            return p.copyWith(
              unitCount: (isActor && playerNewCardCount != null)
                  ? playerNewCardCount
                  : p.unitCount,
              isActive: isNextActive,
            );
          }).toList();

          currentSessionState = currentSessionState.copyWith(
            pileCount: newPileCount,
            activeParticipantId: normalizedNextPlayerId,
            currentPhase: SessionPhase.challenging,
            currentRank: declaredRank,
            turnStartTime: turnStartTime,
            participants: updatedParticipants,
          );

          if (!stateStreamController.isClosed) {
            stateStreamController.add(currentSessionState);
          }

          activeEventActorId = normalizedPlayerId;
          lastCountClaimed = count;

          if (!eventController.isClosed) {
            if (eventId != null && eventId == lastProcessedEventId) {
              // Duplicate event, ignore
            } else {
              if (eventId != null) {
                lastProcessedEventId = eventId;
              }
              _lastEventType = SessionEventType.cardsPlayed;
              _lastEventTimestamp = DateTime.now().millisecondsSinceEpoch;
              eventController.add(SessionEventType.cardsPlayed);
            }
          }
          break;

        case 'PASS':
          final nextPlayerId = data['nextPlayerId'] as String?;
          final normalizedNextPlayerId = _normalizePlayerId(
            nextPlayerId,
            myId,
            mySessionId: mySessionId,
          );
          final turnStartTime = (data['turnStartTime'] as num?)?.toInt();

          final updatedParticipants = currentSessionState.participants.map((p) {
            final isNextActive = normalizedNextPlayerId != null
                ? (p.id == normalizedNextPlayerId ||
                      p.sessionId == nextPlayerId)
                : p.isActive;
            return p.copyWith(isActive: isNextActive);
          }).toList();

          currentSessionState = currentSessionState.copyWith(
            activeParticipantId: normalizedNextPlayerId,
            turnStartTime: turnStartTime,
            participants: updatedParticipants,
          );

          if (!stateStreamController.isClosed) {
            stateStreamController.add(currentSessionState);
          }

          final playerId = data['playerId'] as String?;
          activeEventActorId = _normalizePlayerId(
            playerId,
            myId,
            mySessionId: mySessionId,
          );

          if (!eventController.isClosed) {
            if (eventId != null && eventId == lastProcessedEventId) {
              // Duplicate event, ignore
            } else {
              if (eventId != null) {
                lastProcessedEventId = eventId;
              }
              _lastEventType = SessionEventType.passed;
              _lastEventTimestamp = DateTime.now().millisecondsSinceEpoch;
              eventController.add(SessionEventType.passed);
            }
          }
          break;

        case 'CHAT':
          _processChat(Map<String, dynamic>.from(data));
          break;

        case 'EMOJI':
          _processEmoji(Map<String, dynamic>.from(data));
          break;

        case 'TYPING':
          _processTyping(Map<String, dynamic>.from(data));
          break;

        default:
          AppLogger.warning('Unknown game action: $action');
      }
    } catch (e) {
      AppLogger.sessionError('❌ Error patching game action', exception: e);
    }
  }

  // Abstract methods for bridge to main handler
  void onAuthSuccess(Map<String, dynamic> authData);
  void onTypingStatusChanged(String senderId, bool isTyping);
}
