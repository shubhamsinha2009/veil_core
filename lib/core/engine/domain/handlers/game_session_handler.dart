import 'dart:async';
import '../../../../core/error/failure.dart';
import '../models/session_state.dart';
import '../models/unit.dart';
import '../models/session_enums.dart';
import '../models/game_move.dart';

abstract class GameSessionHandler {
  Stream<SessionState> get sessionStateStream;
  Stream<SessionEventType> get eventStream;
  Stream<Failure> get errorStream;

  // Optional: detailed getters if needed for specialized UI updates
  String? get activeEventActorId;
  SessionEventType get lastEventType;
  int get lastEventTimestamp;
  UnitRank? get lastRankClaimed;
  int get lastCountClaimed;
  List<String> get gameLog;
  String? get lastBluffWinnerId;
  String? get lastBluffLoserId;
  bool? get isBluffSuccessful;
  GameMove? get lastMove;

  // UI Helper Properties (Generic)
  bool get isRevealingBluff;
  Map<String, String> get pNames;
  Map<String, bool> get typingStatus;
  SessionState get currentState;

  Stream<Map<String, dynamic>> get chatStream;

  Future<void> startGame({int playerCount = 5, int thinkingTimeS = 10});
  Future<void> startBotMatch({int playerCount = 5, int thinkingTimeS = 10});

  void playCards(List<String> unitIds, UnitRank declaredRank);
  void passTurn();
  void raiseChallenge();

  void sendChatMessage(String message);
  void sendEmojiMessage(String emojiId);
  void setTypingStatus(bool isTyping);

  /// Signal to server that client UI is ready for game start
  void signalClientReady();

  /// Manual & Auto Sorting
  void sortHand();
  void reorderHand(int oldIndex, int newIndex);
  void resetGameSession();

  void dispose();
}
