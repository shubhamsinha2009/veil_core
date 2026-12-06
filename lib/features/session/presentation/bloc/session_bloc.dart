import 'dart:async';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/engine/engine.dart' as engine;
import '../../../../core/utils/app_logger.dart';
import 'session_event.dart';
import 'session_state.dart';
import '../../domain/models/match_stats.dart';
import '../../../../core/di/service_locator.dart' as di;
import '../../../../core/engine/data/handlers/websocket_session_handler.dart';
import '../../../../core/error/failure.dart'; // Explicit import ensuring Failure is available

class SessionBloc extends Bloc<SessionEvent, SessionBlocState> {
  engine.GameSessionHandler _handler;
  StreamSubscription? _stateSub;
  StreamSubscription? _eventSub;
  StreamSubscription? _chatSub;
  StreamSubscription? _errorSub;
  StreamSubscription? _statsSub;
  bool _myLastPlayWasBluff = false;
  bool _authoritativeCountsReceived = false;
  bool _manuallyReorderedThisHand = false;
  int? _latestKnownCoins;

  SessionBloc({engine.GameSessionHandler? handler})
    : _handler = handler ?? di.sl.gameSessionHandler,
      super(SessionBlocState.initial()) {
    // Action handlers
    on<SessionStartRequested>(_onStartRequested);
    on<UnitToggled>(_onUnitToggled);
    on<RankStaged>(_onRankStaged);
    on<RankSelectionToggleRequested>(_onRankSelectionToggle);
    on<CardsPlayRequested>(_onCardsPlayRequested);
    on<TurnPassRequested>(_onTurnPassRequested);
    on<ChallengeRaiseRequested>(_onChallengeRaiseRequested);
    on<HandSortRequested>(_onHandSortRequested);
    on<HandReorderRequested>(_onHandReorderRequested);
    on<HandlerSyncRequested>(_onHandlerSync);
    on<SessionStatsUpdated>(_onStatsUpdated);
    on<SessionResetRequested>(_onResetRequested);
    on<SessionHandlerSwapped>(_onHandlerSwapped);
    on<SessionErrorOccurred>(_onErrorOccurred);
    on<SessionErrorCleared>(_onErrorCleared);

    // Chat Event Handlers
    on<ChatStreamUpdated>(_onChatStreamUpdated);
    on<SendChatMessage>(_onSendChatMessage);
    on<SendEmojiMessage>(_onSendEmojiMessage);
    on<SendTypingStatus>(_onSendTypingStatus);
    on<TypingStatusChanged>(_onTypingStatusChanged);

    // Engine update handlers
    on<VisualCardIncrement>((event, emit) {
      if (_authoritativeCountsReceived || state.engineState.myHand.isNotEmpty) {
        return;
      }

      final updatedParticipants = state.engineState.participants.map((p) {
        // Check both ID and SessionID to match either
        if (p.id == event.playerId || p.sessionId == event.playerId) {
          return p.copyWith(unitCount: p.unitCount + 1);
        }
        return p;
      }).toList();

      emit(
        state.copyWith(
          engineState: state.engineState.copyWith(
            participants: updatedParticipants,
          ),
        ),
      );
    });

    on<EngineStateUpdated>((event, emit) {
      var incomingState = event.state;

      // Auto-sort hand when new cards arrive and user preference is enabled
      final prevIds = state.engineState.myHand.map((u) => u.id).toSet();
      final hasNewCards = incomingState.myHand.any(
        (u) => !prevIds.contains(u.id),
      );
      if (hasNewCards) {
        _manuallyReorderedThisHand = false;
      }
      if (_isAutoSortEnabled() &&
          !_manuallyReorderedThisHand &&
          incomingState.myHand.length > 1) {
        final sortedHand = List<engine.Unit>.from(incomingState.myHand)
          ..sort((a, b) {
            final rankCmp = a.rank.index.compareTo(b.rank.index);
            if (rankCmp != 0) return rankCmp;
            return a.type.index.compareTo(b.type.index);
          });
        incomingState = incomingState.copyWith(myHand: sortedHand);
      }

      if (incomingState.currentPhase == engine.SessionPhase.lobby) {
        _authoritativeCountsReceived = false;
      } else if (incomingState.participants.any((p) => p.unitCount > 0) &&
          incomingState.myHand.isNotEmpty) {
        _authoritativeCountsReceived = true;
      }

      final isNewRound = _handler.lastMove == null;
      final hasCards = incomingState.myHand.isNotEmpty;
      final isNowMyTurn = incomingState.activeParticipantId == 'me';
      final wasInRound = state.lastMove != null;
      final phase = incomingState.currentPhase;
      final isActivePlayPhase =
          phase == engine.SessionPhase.thinking ||
          phase == engine.SessionPhase.challenging;
      final shouldClearSelection = !isNowMyTurn || !isActivePlayPhase;

      // Detect round reset transition
      final roundJustReset = wasInRound && isNewRound;

      // Show rank selector when: new round + my turn + have cards + active play phase
      final shouldShowRankSelector =
          !shouldClearSelection &&
          isNewRound &&
          hasCards &&
          !incomingState.isSpectator &&
          !state.isSelectingRank &&
          (roundJustReset || state.stagedRank == null);

      // Compute server clock offset when a new turnStartTime arrives
      int nextServerOffset = state.serverTimeOffsetSeconds;
      if (incomingState.turnStartTime != null &&
          incomingState.turnStartTime != state.engineState.turnStartTime) {
        final localNowSec =
            DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
        final turnDur =
            (incomingState.turnTimerS != null && incomingState.turnTimerS! > 0)
            ? incomingState.turnTimerS!
            : 30;
        final diff = localNowSec - incomingState.turnStartTime!;
        nextServerOffset = (diff < -2 || diff > turnDur) ? diff : 0;
      }

      // Reset match-scoped metrics when back in lobby (singleton SessionBloc reuse)
      final isLobby = phase == engine.SessionPhase.lobby;

      // Seed gameStartTime when active match state arrives (e.g. on rejoin)
      DateTime? nextGameStartTime = isLobby ? null : state.gameStartTime;
      if (!isLobby &&
          nextGameStartTime == null &&
          phase != engine.SessionPhase.finished) {
        nextGameStartTime = incomingState.createdAt != null
            ? DateTime.fromMillisecondsSinceEpoch(
                incomingState.createdAt! * 1000,
              )
            : DateTime.now();
      }

      // Capture pre-match coin baseline when available
      int? nextInitialCoins = isLobby ? null : state.initialCoins;
      if (nextInitialCoins == null &&
          _handler is WebSocketSessionHandler &&
          phase != engine.SessionPhase.finished) {
        nextInitialCoins =
            (_handler as WebSocketSessionHandler).lastStats?.coins ??
            _latestKnownCoins;
      }

      // Freeze match duration and resolve coinsEarned when transitioning to finished
      final justFinished =
          phase == engine.SessionPhase.finished &&
          state.engineState.currentPhase != engine.SessionPhase.finished;
      Duration? nextFinalDuration = isLobby ? null : state.finalMatchDuration;
      var nextMatchStats = state.matchStats;
      int? nextCoinsEarned = isLobby ? null : state.coinsEarned;
      if (justFinished) {
        final frozenDuration = nextGameStartTime != null
            ? DateTime.now().difference(nextGameStartTime)
            : state.matchStats.matchDuration;
        nextFinalDuration = frozenDuration;
        nextMatchStats = state.matchStats.copyWith(
          matchDuration: frozenDuration,
        );
        if (incomingState.isSpectator || _handler is! WebSocketSessionHandler) {
          nextCoinsEarned = 0;
        } else if (nextInitialCoins != null && _latestKnownCoins != null) {
          nextCoinsEarned = _latestKnownCoins! - nextInitialCoins;
        }
      }

      AppLogger.sessionEvent(
        'EngineStateUpdated',
        data: {
          'phase': phase.name,
          'activeId': incomingState.activeParticipantId,
          'isMyTurn': isNowMyTurn,
          'myHandCount': incomingState.myHand.length,
          'shouldShowRankSelector': shouldShowRankSelector,
        },
      );

      SessionBlocState nextState = state.copyWith(
        engineState: incomingState,
        isRevealingBluff: _handler.isRevealingBluff,
        isBluffSuccessful: _handler.isBluffSuccessful, // Sync from handler
        lastMove: _handler.lastMove,
        clearLastMove: _handler.lastMove == null,
        pNames: _handler.pNames,
        gameLog: _handler.gameLog,
        selectedUnitIds: shouldClearSelection
            ? const []
            : state.selectedUnitIds,
        clearStagedRank: shouldClearSelection || shouldShowRankSelector,
        isSelectingRank: shouldClearSelection
            ? false
            : (shouldShowRankSelector ? true : state.isSelectingRank),
        gameStartTime: nextGameStartTime,
        clearGameStartTime: isLobby,
        finalMatchDuration: nextFinalDuration,
        clearFinalMatchDuration: isLobby,
        matchStats: nextMatchStats,
        initialCoins: nextInitialCoins,
        clearInitialCoins: isLobby && nextInitialCoins == null,
        coinsEarned: nextCoinsEarned,
        clearCoinsEarned: isLobby,
        serverTimeOffsetSeconds: nextServerOffset,
      );

      // Check for Turn Change -> "YOUR TURN"
      final previousActiveId = state.engineState.activeParticipantId;
      final newActiveId = incomingState.activeParticipantId;

      emit(nextState);

      if (newActiveId == 'me' && previousActiveId != 'me') {
        _emitEffect(
          emit,
          const SessionShowTurnPopup("YOUR TURN"),
          baseState: nextState,
        );
      }

      // Check for Game End -> "ROUND OVER"
      if (justFinished) {
        _emitEffect(
          emit,
          const SessionShowTurnPopup("ROUND OVER"),
          baseState: nextState,
        );
      }
    });
    on<EngineEventReceived>((event, emit) {
      AppLogger.sessionEvent(
        'EngineEventReceived',
        data: {
          'type': event.type.name,
          'actor': event.actorId,
          'count': event.cardCount,
        },
      );
      final shouldSync = _handler.lastMove != null;
      var updatedStats = state.matchStats;

      switch (event.type) {
        case engine.SessionEventType.cardsPlayed:
          // Check for successful bluff (only when someone ELSE acts after our bluff)
          if (_myLastPlayWasBluff && event.actorId != 'me') {
            updatedStats = updatedStats.copyWith(
              successfulBluffs: state.matchStats.successfulBluffs + 1,
            );
            _myLastPlayWasBluff = false;
          }

          updatedStats = updatedStats.copyWith(
            totalTurns: state.matchStats.totalTurns + 1,
            totalCardsPlayed:
                state.matchStats.totalCardsPlayed + event.cardCount,
          );
          break;

        case engine.SessionEventType.passed:
        case engine.SessionEventType.pileDiscarded:
          // If the round ended (discard) or someone passed, our bluff survived
          if (_myLastPlayWasBluff && event.actorId != 'me') {
            updatedStats = updatedStats.copyWith(
              successfulBluffs: state.matchStats.successfulBluffs + 1,
            );
            _myLastPlayWasBluff = false;
          }
          break;

        case engine.SessionEventType.bluffCalled:
          updatedStats = updatedStats.copyWith(
            totalChallenges: state.matchStats.totalChallenges + 1,
          );
          // If we are being challenged, our bluffing outcome is decided by cardsPickedUp
          if (event.actorId != 'me') {
            if (_handler.lastMove?.playerId == 'me') {
              _myLastPlayWasBluff =
                  false; // Reset pending flag, result handled in PickUp
            }
          }
          _emitEffect(
            emit,
            const SessionShowTurnPopup("CHALLENGE!"),
          ); // Global announcement
          break;

        case engine.SessionEventType.cardsPickedUp:
          // Resolution of a challenge
          final wasBluff = _handler.isBluffSuccessful ?? false;
          final loser = _handler.lastBluffLoserId ?? event.actorId;
          final winner =
              _handler.lastBluffWinnerId ??
              (!wasBluff && _handler.lastMove?.playerId == 'me' ? 'me' : null);
          _myLastPlayWasBluff = false;

          if (winner == 'me') {
            if (wasBluff) {
              // We caught someone!
              updatedStats = updatedStats.copyWith(
                bluffsCaught: state.matchStats.bluffsCaught + 1,
              );
            }
          }

          if (loser == 'me') {
            if (wasBluff) {
              // We were caught bluffing!
              updatedStats = updatedStats.copyWith(
                bluffsCaughtByOthers: state.matchStats.bluffsCaughtByOthers + 1,
              );
            } else {
              // We challenged and it was a false alarm (we lost)
              updatedStats = updatedStats.copyWith(
                falseAlarms: state.matchStats.falseAlarms + 1,
              );
            }
          }
          break;

        case engine.SessionEventType.shuffling:
          updatedStats = const MatchStats();
          _myLastPlayWasBluff = false;
          _authoritativeCountsReceived = false;
          _manuallyReorderedThisHand = false;
          final wsInitialCoins = (_handler is WebSocketSessionHandler)
              ? (_handler as WebSocketSessionHandler).lastStats?.coins ??
                    _latestKnownCoins
              : null;
          emit(
            state.copyWith(
              lastEvent: event.type,
              lastEventActorId: event.actorId,
              lastEventCardCount: event.cardCount,
              lastEventTimestamp: DateTime.now().millisecondsSinceEpoch,
              isRevealingBluff: _handler.isRevealingBluff,
              isBluffSuccessful: _handler.isBluffSuccessful,
              gameLog: _handler.gameLog,
              lastMove: shouldSync ? _handler.lastMove : state.lastMove,
              clearLastMove: false,
              matchStats: updatedStats,
              gameStartTime: DateTime.now(),
              clearFinalMatchDuration: true,
              clearCoinsEarned: true,
              initialCoins: state.initialCoins ?? wsInitialCoins,
            ),
          );
          return;

        default:
          break;
      }

      emit(
        state.copyWith(
          lastEvent: event.type,
          lastEventActorId: event.actorId,
          lastEventCardCount: event.cardCount,
          lastEventTimestamp: DateTime.now().millisecondsSinceEpoch,
          isRevealingBluff: _handler.isRevealingBluff,
          isBluffSuccessful: _handler.isBluffSuccessful,
          gameLog: _handler.gameLog,
          lastMove: shouldSync ? _handler.lastMove : state.lastMove,
          clearLastMove: false,
          matchStats: updatedStats,
        ),
      );
    });

    _initHandler();
    add(const HandlerSyncRequested());
  }

  // Helper to emit effect and then clear it
  void _emitEffect(
    Emitter<SessionBlocState> emit,
    SessionSideEffect effect, {
    SessionBlocState? baseState,
  }) {
    final s = baseState ?? state;
    emit(s.copyWith(effect: () => effect));
    emit(s.copyWith(effect: () => null));
  }

  void _initHandler() {
    _stateSub = _handler.sessionStateStream.listen((newState) {
      if (!isClosed) {
        add(EngineStateUpdated(newState));
      }
    });

    _eventSub = _handler.eventStream.listen((event) {
      if (!isClosed) {
        if (event == engine.SessionEventType.typingStatusChanged) {
          final actorId = _handler.activeEventActorId;
          if (actorId != null) {
            add(
              TypingStatusChanged(
                actorId,
                _handler.typingStatus[actorId] ?? false,
              ),
            );
          }
        } else {
          add(
            EngineEventReceived(
              event,
              _handler.activeEventActorId,
              cardCount: _handler.lastCountClaimed,
            ),
          );
        }
      }
    });

    _chatSub = _handler.chatStream.listen((msg) {
      if (!isClosed) {
        add(ChatStreamUpdated(msg));
      }
    });

    _errorSub = _handler.errorStream.listen((failure) {
      if (!isClosed) {
        add(SessionErrorOccurred(failure));
      }
    });

    _statsSub?.cancel();
    _statsSub = null;
    if (_handler is WebSocketSessionHandler) {
      final wsHandler = _handler as WebSocketSessionHandler;
      _latestKnownCoins = wsHandler.lastStats?.coins;
      _statsSub = wsHandler.statsStream.listen((stats) {
        if (!isClosed) {
          add(SessionStatsUpdated(stats.coins));
        }
      });
    }
  }

  bool _isAutoSortEnabled() {
    try {
      return di.sl.storageService.getBool('pref_auto_sort') ?? true;
    } catch (_) {
      return false;
    }
  }

  // Action Logic
  void _onStartRequested(
    SessionStartRequested event,
    Emitter<SessionBlocState> emit,
  ) {
    _authoritativeCountsReceived = false;
    _manuallyReorderedThisHand = false;
    _myLastPlayWasBluff = false;
    final wsInitialCoins = (_handler is WebSocketSessionHandler)
        ? (_handler as WebSocketSessionHandler).lastStats?.coins ??
              _latestKnownCoins
        : null;
    // Reset state before starting to ensure clean UI
    emit(SessionBlocState.initial().copyWith(initialCoins: wsInitialCoins));

    _handler.startGame(
      playerCount: event.playerCount,
      thinkingTimeS: event.thinkingTimeS,
    );
  }

  void _onResetRequested(
    SessionResetRequested event,
    Emitter<SessionBlocState> emit,
  ) {
    _authoritativeCountsReceived = false;
    _manuallyReorderedThisHand = false;
    _myLastPlayWasBluff = false;
    _latestKnownCoins = null;
    emit(SessionBlocState.initial());
    add(const HandlerSyncRequested());
  }

  void _onUnitToggled(UnitToggled event, Emitter<SessionBlocState> emit) {
    final ids = List<String>.from(state.selectedUnitIds);
    if (ids.contains(event.unitId)) {
      ids.remove(event.unitId);
    } else {
      if (ids.length >= 4) return;
      ids.add(event.unitId);
    }
    emit(
      state.copyWith(
        selectedUnitIds: ids,
        lastEvent: engine.SessionEventType.cardStaged,
        lastEventActorId: 'me',
        lastEventCardCount: 1,
        lastEventTimestamp: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    // Haptic feedback for selection
    _emitEffect(emit, const SessionTriggerHaptic(isLight: true));
  }

  void _onRankStaged(RankStaged event, Emitter<SessionBlocState> emit) {
    emit(state.copyWith(stagedRank: event.rank, isSelectingRank: false));
    _emitEffect(emit, const SessionTriggerHaptic(isLight: true));
  }

  void _onRankSelectionToggle(
    RankSelectionToggleRequested event,
    Emitter<SessionBlocState> emit,
  ) {
    emit(state.copyWith(isSelectingRank: !state.isSelectingRank));
    _emitEffect(emit, const SessionTriggerHaptic(isLight: true));
  }

  void _onCardsPlayRequested(
    CardsPlayRequested event,
    Emitter<SessionBlocState> emit,
  ) {
    if (_handler is WebSocketSessionHandler &&
        (_handler as WebSocketSessionHandler).connectionStatus !=
            engine.ConnectionStatus.connected) {
      _emitEffect(
        emit,
        const SessionShowSnackBar(
          'Cannot play cards while offline',
          isError: true,
        ),
      );
      return;
    }

    final isRoundSet = _handler.lastMove != null;
    final rankToPlay = isRoundSet
        ? _handler.lastMove!.declaredRank
        : state.stagedRank;

    if (rankToPlay == null || state.selectedUnitIds.isEmpty) return;

    // OPTIMISTIC UPDATE: Remove cards from local hand immediately
    final playedIds = List<String>.from(state.selectedUnitIds);
    final currentHand = List<engine.Unit>.from(state.engineState.myHand);

    // Check bluff status BEFORE removing cards
    final playedUnits = currentHand
        .where((u) => playedIds.contains(u.id))
        .toList();
    final isBluff = playedUnits.any((u) => u.rank != rankToPlay);
    _myLastPlayWasBluff = isBluff;

    final updatedHand = currentHand
        .where((u) => !playedIds.contains(u.id))
        .toList();

    final nextState = state.copyWith(
      engineState: state.engineState.copyWith(myHand: updatedHand),
      selectedUnitIds: const [],
      clearStagedRank: true,
      isSelectingRank: false,
    );

    emit(nextState);

    AppLogger.sessionEvent(
      '🎯 Optimistic UI: Removed ${playedIds.length} cards locally. Bluffing: $_myLastPlayWasBluff',
    );

    // Trigger server action
    _handler.playCards(playedIds, rankToPlay);
    _emitEffect(emit, const SessionTriggerHaptic(), baseState: nextState);
  }

  void _onTurnPassRequested(
    TurnPassRequested event,
    Emitter<SessionBlocState> emit,
  ) {
    _handler.passTurn();
    _emitEffect(emit, const SessionTriggerHaptic(isLight: true));
  }

  void _onChallengeRaiseRequested(
    ChallengeRaiseRequested event,
    Emitter<SessionBlocState> emit,
  ) {
    _handler.raiseChallenge();
    _emitEffect(emit, const SessionTriggerHaptic());
  }

  void _onHandSortRequested(
    HandSortRequested event,
    Emitter<SessionBlocState> emit,
  ) {
    _manuallyReorderedThisHand = false;
    _handler.sortHand();
    _emitEffect(emit, const SessionTriggerHaptic(isLight: true));
  }

  void _onHandReorderRequested(
    HandReorderRequested event,
    Emitter<SessionBlocState> emit,
  ) {
    _manuallyReorderedThisHand = true;
    _handler.reorderHand(event.oldIndex, event.newIndex);
    // No haptic for drag reorder usually, or very light
  }

  void _onHandlerSwapped(
    SessionHandlerSwapped event,
    Emitter<SessionBlocState> emit,
  ) {
    // 1. Clean up old handler
    _stateSub?.cancel();
    _eventSub?.cancel();
    _chatSub?.cancel();
    _errorSub?.cancel();
    _statsSub?.cancel();

    // Only dispose if it's NOT the singleton WebSocket handler
    if (_handler is! WebSocketSessionHandler) {
      _handler.dispose();
    }

    // 2. Set new handler
    _handler = event.newHandler;
    _authoritativeCountsReceived = false;
    _manuallyReorderedThisHand = false;
    _myLastPlayWasBluff = false;
    _latestKnownCoins = null;

    // 3. Initialize new handler
    _initHandler();

    // 4. Reset state and sync
    emit(SessionBlocState.initial());
    add(const HandlerSyncRequested());
  }

  void _onHandlerSync(
    HandlerSyncRequested event,
    Emitter<SessionBlocState> emit,
  ) {
    AppLogger.info(
      'HandlerSyncRequested: Syncing SessionBloc state with handler',
    );
    var syncedState = _handler.currentState;
    if (_isAutoSortEnabled() &&
        !_manuallyReorderedThisHand &&
        syncedState.myHand.length > 1) {
      final sortedHand = List<engine.Unit>.from(syncedState.myHand)
        ..sort((a, b) {
          final rankCmp = a.rank.index.compareTo(b.rank.index);
          if (rankCmp != 0) return rankCmp;
          return a.type.index.compareTo(b.type.index);
        });
      syncedState = syncedState.copyWith(myHand: sortedHand);
    }

    final wsInitialCoins = (_handler is WebSocketSessionHandler)
        ? (_handler as WebSocketSessionHandler).lastStats?.coins ??
              _latestKnownCoins
        : null;

    emit(
      state.copyWith(
        engineState: syncedState,
        pNames: _handler.pNames,
        isRevealingBluff: _handler.isRevealingBluff,
        lastMove: _handler.lastMove,
        clearLastMove: _handler.lastMove == null,
        gameLog: _handler.gameLog,
        initialCoins: state.initialCoins ?? wsInitialCoins,
        // SYNC LAST EVENT: Crucial for replaying 'shuffling' if missed
        lastEvent: _handler.lastEventType,
        lastEventTimestamp: _handler.lastEventTimestamp,
        lastEventActorId: _handler.activeEventActorId,
        lastEventCardCount: _handler.lastCountClaimed,
      ),
    );
  }

  void _onStatsUpdated(
    SessionStatsUpdated event,
    Emitter<SessionBlocState> emit,
  ) {
    _latestKnownCoins = event.currentCoins;

    if (state.engineState.isSpectator ||
        _handler is! WebSocketSessionHandler) {
      if (state.engineState.currentPhase == engine.SessionPhase.finished) {
        emit(state.copyWith(coinsEarned: 0));
      }
      return;
    }

    if ((state.initialCoins == null ||
            state.engineState.currentPhase == engine.SessionPhase.lobby) &&
        state.engineState.currentPhase != engine.SessionPhase.finished) {
      emit(state.copyWith(initialCoins: event.currentCoins));
      return;
    }

    if (state.engineState.currentPhase == engine.SessionPhase.finished &&
        state.initialCoins != null) {
      emit(
        state.copyWith(
          coinsEarned: event.currentCoins - state.initialCoins!,
        ),
      );
    }
  }

  // Getters for UI convenience
  engine.GameSessionHandler get handler => _handler;

  @override
  Future<void> close() {
    _stateSub?.cancel();
    _eventSub?.cancel();
    _chatSub?.cancel();
    _errorSub?.cancel();
    _statsSub?.cancel();

    // Only dispose if it's NOT the singleton WebSocket handler
    if (_handler is! WebSocketSessionHandler) {
      _handler.dispose();
    }
    return super.close();
  }

  void _onErrorOccurred(
    SessionErrorOccurred event,
    Emitter<SessionBlocState> emit,
  ) {
    _myLastPlayWasBluff = false;
    final nextState = state.copyWith(failure: event.error);

    // Check for critical errors that require navigation
    if (event.error is ServerFailure) {
      final failure = event.error as ServerFailure;
      if (failure.originalError is Map) {
        final data = failure.originalError as Map;
        if (data['code'] == 'ROOM_CLOSED') {
          _emitEffect(
            emit,
            const SessionNavigateToHome(),
            baseState: nextState,
          );
          return;
        }
      }
    }

    _emitEffect(
      emit,
      SessionShowSnackBar(event.error.message, isError: true),
      baseState: nextState,
    );

    // Rollback for optimistic updates: force re-sync with handler
    add(const HandlerSyncRequested());
  }

  void _onErrorCleared(
    SessionErrorCleared event,
    Emitter<SessionBlocState> emit,
  ) {
    emit(state.copyWith(clearFailure: true));
  }

  // Chat Handlers
  void _onChatStreamUpdated(
    ChatStreamUpdated event,
    Emitter<SessionBlocState> emit,
  ) {
    if (event.message['type'] == 'emoji') {
      // Emoji handling logic...
      add(
        EngineEventReceived(
          engine.SessionEventType.emojiReceived,
          event.message['senderId'] == di.sl.authRepository.currentUser?.uid
              ? 'me'
              : event.message['senderId'],
          cardCount: 0, // Not used for emojis
        ),
      );
    }

    final updatedMessages = List<Map<String, dynamic>>.from(state.chatMessages)
      ..add(event.message);

    // Limit chat history locally
    if (updatedMessages.length > 50) {
      updatedMessages.removeAt(0);
    }

    emit(state.copyWith(chatMessages: updatedMessages));
  }

  void _onSendChatMessage(
    SendChatMessage event,
    Emitter<SessionBlocState> emit,
  ) {
    _handler.sendChatMessage(event.message);
  }

  void _onSendEmojiMessage(
    SendEmojiMessage event,
    Emitter<SessionBlocState> emit,
  ) {
    _handler.sendEmojiMessage(event.emojiId);
  }

  void _onSendTypingStatus(
    SendTypingStatus event,
    Emitter<SessionBlocState> emit,
  ) {
    _handler.setTypingStatus(event.isTyping);
  }

  void _onTypingStatusChanged(
    TypingStatusChanged event,
    Emitter<SessionBlocState> emit,
  ) {
    final updatedTypingStatus = Map<String, bool>.from(state.typingStatus);
    updatedTypingStatus[event.senderId] = event.isTyping;
    emit(state.copyWith(typingStatus: updatedTypingStatus));
  }
}
