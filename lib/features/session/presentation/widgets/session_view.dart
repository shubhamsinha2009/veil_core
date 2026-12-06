import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/engine/engine.dart' as engine;
import '../../../../core/engine/data/handlers/websocket_session_handler.dart';
import '../../../../core/theme/colors.dart';
import '../../../../core/config/feature_flags.dart';
import '../../../../core/di/service_locator.dart' as di;
import '../../../../core/widgets/connection_status_indicator.dart';
import '../bloc/session_bloc.dart';
import '../bloc/session_state.dart';
import '../utils/session_constants.dart';
import '../widgets/session_top_bar.dart';
import '../widgets/opponent_row.dart';
import '../widgets/game_table_view.dart';
import '../widgets/session_background.dart';
import '../widgets/game_win_overlay.dart';
import '../widgets/bluff_reveal_overlay.dart';
import '../widgets/session_staging_area.dart';
import '../widgets/session_bottom_controls.dart';
import '../widgets/flying_cards_layer.dart';
import '../widgets/floating_emoji_layer.dart';
import '../../../game/presentation/widgets/chat_widget.dart';
import '../../../game/presentation/widgets/emoji_picker.dart';
import '../widgets/rank_selector_modal.dart';
import '../../../voice/presentation/widgets/voice_overlay.dart';
import '../managers/card_animation_manager.dart';
import '../managers/turn_popup_manager.dart';
import '../handlers/navigation_handler.dart';

class SessionView extends StatelessWidget {
  final SessionBlocState state;
  final SessionBlocState visualState;
  final AnimationController entryController;
  final CardAnimationManager cardAnimations;
  final TurnPopupManager turnPopups;
  final NavigationHandler navigation;
  final List<FloatingEmoji> activeEmojis;
  final bool showChat;
  final bool showEmoji;
  final bool isWebSocket;
  final VoidCallback onToggleChat;
  final VoidCallback onToggleEmoji;
  final void Function(bool show) onSetChatVisible;
  final void Function(bool show) onSetEmojiVisible;

  const SessionView({
    super.key,
    required this.state,
    required this.visualState,
    required this.entryController,
    required this.cardAnimations,
    required this.turnPopups,
    required this.navigation,
    required this.activeEmojis,
    required this.showChat,
    required this.showEmoji,
    this.isWebSocket = false,
    required this.onToggleChat,
    required this.onToggleEmoji,
    required this.onSetChatVisible,
    required this.onSetEmojiVisible,
  });

  WebSocketSessionHandler? _resolveWebSocketHandler(BuildContext context) {
    try {
      final handler = context.read<SessionBloc>().handler;
      if (handler is WebSocketSessionHandler) {
        return handler;
      }
    } catch (_) {}

    if (isWebSocket) {
      try {
        return di.sl.webSocketSessionHandler;
      } catch (_) {}
    }
    return null;
  }

  String _resolvePlayAgainRoute(BuildContext context) {
    final wsHandler = _resolveWebSocketHandler(context);
    if (wsHandler == null && !isWebSocket) {
      return '/bot_settings';
    }

    final opponents = state.engineState.participants.where((p) => !p.isMe);
    final isBotBackfillOnly =
        opponents.isNotEmpty &&
        opponents.every(
          (p) =>
              p.id.startsWith('bot_') ||
              p.name.toUpperCase().contains('[BOT]'),
        );
    final roomId = state.engineState.roomId;
    if (isBotBackfillOnly && !roomId.startsWith('pub_')) {
      return '/bot_settings';
    }

    if (roomId.startsWith('pub_') || roomId == 'online') {
      return '/matchmaking';
    }

    return '/home';
  }

  @override
  Widget build(BuildContext context) {
    final showSpectatorView = state.engineState.isSpectator;
    final wsHandler = _resolveWebSocketHandler(context);

    Widget content = Scaffold(
      backgroundColor: const Color(0xFF121212),
      body: Stack(
        children: [
          const SessionBackground(),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isCompactHeight = constraints.maxHeight <= 680;

                return Column(
                  children: [
                    // Top Bar
                    _buildAnimatedEntry(
                      controller: entryController,
                      interval: const Interval(
                        0.0,
                        0.4,
                        curve: Curves.easeOutCubic,
                      ),
                      slideBegin: const Offset(0, -0.5),
                      child: SessionTopBar(
                        state: visualState,
                        onChatTap: onToggleChat,
                      ),
                    ),

                    // Opponents
                    _buildAnimatedEntry(
                      controller: entryController,
                      interval: const Interval(
                        0.1,
                        0.5,
                        curve: Curves.easeOutCubic,
                      ),
                      slideBegin: const Offset(0, -0.2),
                      child: OpponentRow(
                        state: visualState,
                        avatarKeys: cardAnimations.avatarKeys,
                      ),
                    ),
                    SizedBox(height: isCompactHeight ? 4 : 10),

                    // Center Pile
                    Expanded(
                      child: Center(
                        child: Stack(
                          clipBehavior: Clip.none,
                          alignment: Alignment.center,
                          children: [
                            ScaleTransition(
                              scale: CurvedAnimation(
                                parent: entryController,
                                curve: const Interval(
                                  0.2,
                                  0.7,
                                  curve: Curves.elasticOut,
                                ),
                              ),
                              child: GameTableView(
                                state: visualState,
                                pileKey: cardAnimations.pileKey,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(height: isCompactHeight ? 6 : 16),

                    // Feedback Popups
                    turnPopups.buildPopup() ??
                        (showSpectatorView
                            ? const SizedBox.shrink()
                            : _buildAnimatedEntry(
                                controller: entryController,
                                interval: const Interval(
                                  0.4,
                                  0.8,
                                  curve: Curves.easeOutCubic,
                                ),
                                slideBegin: const Offset(0, 0.2),
                                child: SessionStagingArea(
                                  key: cardAnimations.stagingKey,
                                  state: visualState,
                                  myAvatarKey:
                                      cardAnimations.avatarKeys[SessionIds.me]!,
                                ),
                              )),
                    const SizedBox(height: 2),

                    // Bottom Controls
                    if (!showSpectatorView)
                      _buildAnimatedEntry(
                        controller: entryController,
                        interval: const Interval(
                          0.5,
                          1.0,
                          curve: Curves.easeOutCubic,
                        ),
                        slideBegin: const Offset(0, 0.5),
                        child: SessionBottomControls(
                          state: visualState,
                          myAvatarKey:
                              cardAnimations.avatarKeys[SessionIds.me]!,
                        ),
                      )
                    else
                      _buildSpectatorLabel(),
                  ],
                );
              },
            ),
          ),

          if (wsHandler != null)
            Positioned(
              top: 6,
              left: 64,
              right: 64,
              child: SafeArea(
                child: IgnorePointer(
                  child: Center(
                    child: ConnectionStatusIndicator(
                      statusStream: wsHandler.connectionStatusStream,
                      initialStatus: wsHandler.connectionStatus,
                    ),
                  ),
                ),
              ),
            ),

          if (state.isRevealingBluff &&
              state.lastMove != null &&
              state.lastMove!.actualUnits.isNotEmpty)
            Positioned.fill(
              child: BluffRevealOverlay(
                cards: state.lastMove!.actualUnits,
                declaredRank: state.lastMove!.declaredRank,
              ),
            ),

          if (state.engineState.currentPhase == engine.SessionPhase.finished &&
              state.engineState.winnerId != null)
            _buildWinOverlay(context),

          _buildActionLayers(),

          // Voice Overlay
          if (di.sl.voiceSessionHandler != null && FeatureFlags.enableVoiceChat)
            Positioned.fill(
              child: VoiceOverlay(sessionHandler: di.sl.voiceSessionHandler!),
            ),
        ],
      ),
    );

    return Stack(
      children: [
        content,
        if (showChat && FeatureFlags.enableGameChat) _buildChatOverlay(context),
        if (showEmoji && FeatureFlags.enableGameChat)
          _buildEmojiOverlay(context),
        if (!showSpectatorView && FeatureFlags.enableGameChat)
          _buildEmojiToggle(context),

        // Rank Selection Modal
        RankSelectorModal(state: state),
      ],
    );
  }

  Widget _buildAnimatedEntry({
    required AnimationController controller,
    required Interval interval,
    required Offset slideBegin,
    required Widget child,
  }) {
    return SlideTransition(
      position: Tween<Offset>(
        begin: slideBegin,
        end: Offset.zero,
      ).animate(CurvedAnimation(parent: controller, curve: interval)),
      child: FadeTransition(
        opacity: CurvedAnimation(
          parent: controller,
          curve: Interval(interval.begin, interval.end, curve: Curves.easeOut),
        ),
        child: child,
      ),
    );
  }

  Widget _buildSpectatorLabel() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 32.0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.black54,
          borderRadius: BorderRadius.circular(30),
          border: Border.all(color: AppColors.textTertiary),
        ),
        child: const Text(
          'SPECTATING',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontWeight: FontWeight.bold,
            letterSpacing: 2,
          ),
        ),
      ),
    );
  }

  Widget _buildWinOverlay(BuildContext context) {
    final resolvedStats = state.finalMatchDuration != null
        ? state.matchStats.copyWith(matchDuration: state.finalMatchDuration)
        : state.matchStats;
    final resolvedCoins =
        (state.engineState.isSpectator ||
            (_resolveWebSocketHandler(context) == null && !isWebSocket))
        ? 0
        : (state.coinsEarned ?? 0);

    return GameWinOverlay(
      winnerId: state.engineState.winnerId!,
      winnerName: state.getPlayerName(state.engineState.winnerId!),
      coinsEarned: resolvedCoins,
      gameLog: state.gameLog,
      matchStats: resolvedStats,
      onBackToHome: () => navigation.leaveGame('/home'),
      onPlayAgain: () => navigation.leaveGame(_resolvePlayAgainRoute(context)),
    );
  }

  Widget _buildActionLayers() {
    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          children: [
            FlyingCardsLayer(activeAnimations: cardAnimations.flyingCards),
            if (FeatureFlags.enableGameChat)
              FloatingEmojiLayer(activeEmojis: activeEmojis),
          ],
        ),
      ),
    );
  }

  Widget _buildChatOverlay(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    return Positioned(
      bottom: height < 680 ? 72 : 100,
      left: 16,
      child: ChatWidget(onClose: () => onSetChatVisible(false)),
    );
  }

  Widget _buildEmojiOverlay(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    final top = ((height / 2) - 140).clamp(60.0, height);
    return Positioned(
      top: top,
      right: 16,
      child: EmojiPicker(onClose: () => onSetEmojiVisible(false)),
    );
  }

  Widget _buildEmojiToggle(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    return Positioned(
      right: 16,
      top: ((height / 2) - 24).clamp(60.0, height),
      child: FloatingActionButton.small(
        heroTag: 'emoji_btn_fixed',
        backgroundColor: AppColors.surfaceLight,
        onPressed: onToggleEmoji,
        child: const Icon(Icons.emoji_emotions_outlined, color: Colors.white),
      ),
    );
  }
}
