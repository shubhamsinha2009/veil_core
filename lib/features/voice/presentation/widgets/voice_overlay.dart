import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/theme/colors.dart';
import '../bloc/voice_bloc.dart';
import '../../../../core/engine/engine.dart';
import '../../../../core/engine/data/handlers/websocket_session_handler.dart';
import '../../../../core/di/service_locator.dart' as di;
import '../../../../core/notifications/bloc/app_notification_bloc.dart';
import '../../../../core/notifications/bloc/app_notification_event.dart';

class VoiceOverlay extends StatefulWidget {
  final VoiceSessionHandler sessionHandler;

  const VoiceOverlay({super.key, required this.sessionHandler});

  @override
  State<VoiceOverlay> createState() => _VoiceOverlayState();
}

class _VoiceOverlayState extends State<VoiceOverlay> {
  static const String _blockedStorageKey = 'blocked_user_ids';
  final Set<String> _mutedSpeakerIds = {};
  final Set<String> _blockedSpeakerIds = {};

  @override
  void initState() {
    super.initState();
    _loadBlockedUsers();
  }

  void _loadBlockedUsers() {
    try {
      final raw = di.sl.storageService.getString(_blockedStorageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _blockedSpeakerIds.addAll(decoded.whereType<String>());
          _mutedSpeakerIds.addAll(_blockedSpeakerIds);
        }
      }
    } catch (_) {}
  }

  Future<void> _saveBlockedUsers() async {
    try {
      await di.sl.storageService.setString(
        _blockedStorageKey,
        jsonEncode(_blockedSpeakerIds.toList()),
      );
    } catch (_) {}
  }

  void _notify(String message) {
    try {
      context.read<AppNotificationBloc>().add(ShowInfoNotification(message));
    } catch (_) {}
  }

  void _toggleMuteSpeaker(String speakerId) {
    setState(() {
      if (_mutedSpeakerIds.contains(speakerId)) {
        _mutedSpeakerIds.remove(speakerId);
      } else {
        _mutedSpeakerIds.add(speakerId);
      }
    });
    final isMuted = _mutedSpeakerIds.contains(speakerId);
    _notify(isMuted ? 'Speaker muted' : 'Speaker unmuted');
  }

  void _blockSpeaker(String speakerId) {
    setState(() {
      _blockedSpeakerIds.add(speakerId);
      _mutedSpeakerIds.add(speakerId);
    });
    _saveBlockedUsers();

    final handler = widget.sessionHandler;
    if (handler is WebSocketSessionHandler) {
      handler.sendMessage({
        'type': 'BLOCK_USER',
        'data': {'targetId': speakerId},
      });
    }
    _notify('Speaker blocked and muted');
  }

  void _reportSpeaker(String speakerId) {
    final handler = widget.sessionHandler;
    if (handler is WebSocketSessionHandler) {
      handler.sendMessage({
        'type': 'REPORT_USER',
        'data': {'targetId': speakerId, 'reason': 'Voice abuse'},
      });
    }
    _notify('Speaker reported');
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<VoiceBloc, VoiceState>(
      listener: (context, state) {
        if (state.failure != null) {
          context.read<AppNotificationBloc>().add(
            ShowErrorNotification(state.failure!.message),
          );
        }
      },
      child: BlocBuilder<VoiceBloc, VoiceState>(
        builder: (context, state) {
          return Stack(
            children: [
              // 1. Queue List (Top Right or custom position)
              if (state.queue.isNotEmpty)
                Positioned(
                  top: 80,
                  right: 16,
                  child: _buildQueueIndicator(state),
                ),

              // 2. Active Speaker Ring / Announcement
              if (state.currentSpeakerId != null)
                Positioned(
                  top: 40,
                  left: 16,
                  right: 16,
                  child: Center(child: _buildSpeakerBanner(state)),
                ),

              // 3. Action Button (Bottom Right FAB style)
              Positioned(
                bottom: 100,
                right: 20,
                child: _buildActionButton(context, state),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildQueueIndicator(VoiceState state) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.surfaceLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            'In Queue: ${state.queue.length}',
            style: const TextStyle(color: Colors.white, fontSize: 12),
          ),
          if (state.myQueuePosition != -1)
            Text(
              'Position: #${state.myQueuePosition + 1}',
              style: const TextStyle(
                color: AppColors.primary,
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSpeakerBanner(VoiceState state) {
    // If it's me speaking
    if (state.isMyTurn) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.primary.withValues(alpha: 0.2),
          borderRadius: BorderRadius.circular(30),
          border: Border.all(color: AppColors.primary),
          boxShadow: [
            BoxShadow(
              color: AppColors.primary.withValues(alpha: 0.4),
              blurRadius: 20,
              spreadRadius: 2,
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.mic, color: AppColors.primary),
            const SizedBox(width: 8),
            Text(
              'SPEAKING (${state.timeRemainingS}s)',
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
          ],
        ),
      );
    }

    // Someone else speaking
    final speakerId = state.currentSpeakerId!;
    final isMuted =
        _mutedSpeakerIds.contains(speakerId) ||
        _blockedSpeakerIds.contains(speakerId);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isMuted ? Colors.redAccent.withValues(alpha: 0.6) : Colors.white12,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isMuted ? Icons.volume_off : Icons.volume_up,
            color: isMuted ? Colors.redAccent : Colors.white70,
            size: 16,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              isMuted
                  ? 'User $speakerId Muted (${state.timeRemainingS}s)'
                  : 'User $speakerId Speaking... (${state.timeRemainingS}s)',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: Icon(
              isMuted ? Icons.volume_off : Icons.volume_mute,
              color: isMuted ? Colors.redAccent : Colors.white70,
              size: 18,
            ),
            tooltip: isMuted ? 'Unmute speaker' : 'Mute speaker',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: () => _toggleMuteSpeaker(speakerId),
          ),
          PopupMenuButton<String>(
            padding: EdgeInsets.zero,
            icon: const Icon(
              Icons.more_vert,
              color: Colors.white70,
              size: 18,
            ),
            color: const Color(0xFF1E293B),
            tooltip: 'Speaker moderation',
            onSelected: (action) {
              if (action == 'mute') {
                _toggleMuteSpeaker(speakerId);
              } else if (action == 'block') {
                _blockSpeaker(speakerId);
              } else if (action == 'report') {
                _reportSpeaker(speakerId);
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'mute',
                child: Text(
                  isMuted ? 'Unmute Speaker' : 'Mute Speaker',
                  style: const TextStyle(color: Colors.white),
                ),
              ),
              const PopupMenuItem(
                value: 'report',
                child: Text(
                  'Report Speaker',
                  style: TextStyle(color: Colors.white),
                ),
              ),
              const PopupMenuItem(
                value: 'block',
                child: Text(
                  'Block Speaker',
                  style: TextStyle(color: Colors.redAccent),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActionButton(BuildContext context, VoiceState state) {
    // If I'm speaking, the button could be "Done" (Release Mic early)
    if (state.isMyTurn) {
      return FloatingActionButton.extended(
        backgroundColor: Colors.red,
        onPressed: () {
          widget.sessionHandler.raiseHand(); // Toggle off
        },
        label: const Text('DONE'),
        icon: const Icon(Icons.mic_off),
      );
    }

    // If I'm queued
    if (state.myQueuePosition != -1) {
      return FloatingActionButton.extended(
        backgroundColor: Colors.orange,
        onPressed: () {
          widget.sessionHandler.raiseHand(); // Toggle off (Cancel)
        },
        label: Text('WAITING #${state.myQueuePosition + 1}'),
        icon: const Icon(Icons.hourglass_empty),
      );
    }

    // Default: Raise Hand
    return FloatingActionButton.extended(
      backgroundColor: AppColors.surfaceLight,
      foregroundColor: AppColors.primary,
      onPressed: () {
        widget.sessionHandler.raiseHand();
      },
      label: const Text('SPEAK'),
      icon: const Icon(Icons.back_hand),
    );
  }
}
