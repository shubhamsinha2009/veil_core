import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/colors.dart';
import '../../../../core/engine/data/handlers/websocket_session_handler.dart';
import '../../../../core/notifications/bloc/app_notification_bloc.dart';
import '../../../../core/notifications/bloc/app_notification_event.dart';
import '../../../../features/session/presentation/bloc/session_bloc.dart';
import '../../../../features/session/presentation/bloc/session_event.dart';
import '../../../../features/session/presentation/bloc/session_state.dart';
import '../../../../core/di/service_locator.dart' as di;

class ChatWidget extends StatefulWidget {
  final VoidCallback onClose;

  const ChatWidget({super.key, required this.onClose});

  @override
  State<ChatWidget> createState() => _ChatWidgetState();
}

class _ChatWidgetState extends State<ChatWidget> {
  static const int _maxMessageLength = 200;
  static const String _blockedStorageKey = 'blocked_user_ids';
  static final RegExp _profanityPattern = RegExp(
    r'\b(fuck|shit|bitch|asshole|bastard|dick|cunt|slut|whore|nigger|nigga|faggot|retard)\b',
    caseSensitive: false,
  );

  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final bool _isAutoScrolling = true;
  final Set<String> _blockedUserIds = {};
  Timer? _typingTimer;
  bool _isTyping = false;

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
          _blockedUserIds.addAll(decoded.whereType<String>());
        }
      }
    } catch (_) {}
  }

  Future<void> _saveBlockedUsers() async {
    try {
      await di.sl.storageService.setString(
        _blockedStorageKey,
        jsonEncode(_blockedUserIds.toList()),
      );
    } catch (_) {}
  }

  String _maskProfanity(String input) {
    return input.replaceAllMapped(
      _profanityPattern,
      (m) => '*' * (m.group(0)?.length ?? 3),
    );
  }

  String? _safeCurrentUserId() {
    try {
      return di.sl.authRepository.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  void _notifyUser(String message) {
    try {
      context.read<AppNotificationBloc>().add(ShowInfoNotification(message));
    } catch (_) {}
  }

  Future<void> _reportUser(String targetId, String senderName) async {
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: Text(
          'Report $senderName',
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
        content: const Text(
          'Select a reason for reporting this player:',
          style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('Abusive chat'),
            child: const Text('Abusive Chat'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('Spam'),
            child: const Text('Spam'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
        ],
      ),
    );

    if (reason == null || !mounted) return;

    final bloc = context.read<SessionBloc>();
    final handler = bloc.handler;
    if (handler is WebSocketSessionHandler) {
      handler.sendMessage({
        'type': 'REPORT_USER',
        'data': {
          'targetId': targetId,
          'reason': reason,
          'roomId': bloc.state.engineState.roomId,
        },
      });
    }
    _notifyUser('Reported $senderName');
  }

  void _blockUser(String targetId, String senderName) {
    setState(() {
      _blockedUserIds.add(targetId);
    });
    _saveBlockedUsers();

    final handler = context.read<SessionBloc>().handler;
    if (handler is WebSocketSessionHandler) {
      handler.sendMessage({
        'type': 'BLOCK_USER',
        'data': {'targetId': targetId},
      });
    }
    _notifyUser('Blocked $senderName');
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    _typingTimer?.cancel();
    super.dispose();
  }

  void _onTextChanged(String value) {
    if (!_isTyping && value.trim().isNotEmpty) {
      _isTyping = true;
      context.read<SessionBloc>().add(const SendTypingStatus(true));
    }

    _typingTimer?.cancel();
    _typingTimer = Timer(const Duration(seconds: 2), () {
      if (_isTyping && mounted) {
        _isTyping = false;
        context.read<SessionBloc>().add(const SendTypingStatus(false));
      }
    });

    if (value.trim().isEmpty && _isTyping) {
      _isTyping = false;
      context.read<SessionBloc>().add(const SendTypingStatus(false));
    }
  }

  void _sendMessage() {
    var text = _controller.text.trim();
    if (text.length > _maxMessageLength) {
      text = text.substring(0, _maxMessageLength);
    }
    if (text.isNotEmpty) {
      final sanitized = _maskProfanity(text);
      context.read<SessionBloc>().add(SendChatMessage(sanitized));
      _controller.clear();
      _scrollToBottom();

      // Reset typing status
      if (_isTyping) {
        _isTyping = false;
        _typingTimer?.cancel();
        context.read<SessionBloc>().add(const SendTypingStatus(false));
      }
    }
  }

  void _scrollToBottom() {
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent + 100, // Add explicit offset
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    const bgColor = Color(0xCC0F172A);
    const surfaceColor = Color(0xFF1E293B);
    const textColor = Color(0xFFF1F5F9);
    const hintColor = Color(0xFF94A3B8);

    final screenSize = MediaQuery.sizeOf(context);
    final panelWidth = (screenSize.width - 32).clamp(220.0, 320.0);
    final panelHeight = (screenSize.height * 0.48).clamp(220.0, 400.0);

    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: panelWidth,
          maxHeight: panelHeight,
        ),
        child: Container(
          width: panelWidth,
          height: panelHeight,
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: AppColors.primaryDim.withValues(alpha: 0.5),
            ),
            boxShadow: const [
              BoxShadow(
                color: Colors.black45,
                blurRadius: 10,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            children: [
              // Header
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: surfaceColor,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(16),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Game Chat',
                      style: TextStyle(
                        color: AppColors.primary,
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: textColor, size: 20),
                      onPressed: widget.onClose,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                    ),
                  ],
                ),
              ),

              // Message List
              Expanded(
                child: BlocBuilder<SessionBloc, SessionBlocState>(
                  builder: (context, state) {
                    final myId = _safeCurrentUserId();
                    final messages = state.chatMessages.where((m) {
                      if (m['type'] != 'chat') return false;
                      final senderId = m['senderId'] as String?;
                      if (senderId != null &&
                          _blockedUserIds.contains(senderId)) {
                        return false;
                      }
                      return true;
                    }).toList();

                    final typingUsers = state.typingStatus.entries
                        .where(
                          (e) =>
                              e.value &&
                              e.key != myId &&
                              !_blockedUserIds.contains(e.key),
                        )
                        .map((e) => state.getPlayerName(e.key))
                        .toList();

                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (_isAutoScrolling && mounted) {
                        _scrollToBottom();
                      }
                    });

                    return ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.all(12),
                      itemCount:
                          messages.length + (typingUsers.isNotEmpty ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index == messages.length) {
                          return Padding(
                            padding: const EdgeInsets.only(top: 4, bottom: 8),
                            child: Text(
                              '${typingUsers.join(", ")} ${typingUsers.length > 1 ? "are" : "is"} typing...',
                              style: TextStyle(
                                color: hintColor.withValues(alpha: 0.7),
                                fontSize: 11,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          );
                        }

                        final msg = messages[index];
                        final senderId = msg['senderId'] as String?;
                        final senderName =
                            (msg['senderName'] as String?) ?? 'Unknown';
                        final bool isFromMe =
                            msg['isMe'] == true ||
                            senderId == 'me' ||
                            (myId != null && senderId == myId);
                        final displayMsg = _maskProfanity(
                          (msg['message'] as String?) ?? '',
                        );

                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Column(
                            crossAxisAlignment: isFromMe
                                ? CrossAxisAlignment.end
                                : CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment: isFromMe
                                    ? MainAxisAlignment.end
                                    : MainAxisAlignment.start,
                                children: [
                                  Flexible(
                                    child: Text(
                                      senderName,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: AppColors.primary,
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    _formatTime(msg['time']),
                                    style: const TextStyle(
                                      color: hintColor,
                                      fontSize: 10,
                                    ),
                                  ),
                                  if (!isFromMe &&
                                      senderId != null &&
                                      senderId.isNotEmpty) ...[
                                    const SizedBox(width: 4),
                                    PopupMenuButton<String>(
                                      padding: EdgeInsets.zero,
                                      icon: const Icon(
                                        Icons.more_horiz,
                                        size: 14,
                                        color: hintColor,
                                      ),
                                      color: surfaceColor,
                                      tooltip: 'Player options',
                                      onSelected: (action) {
                                        if (action == 'report') {
                                          _reportUser(senderId, senderName);
                                        } else if (action == 'block') {
                                          _blockUser(senderId, senderName);
                                        }
                                      },
                                      itemBuilder: (context) => const [
                                        PopupMenuItem(
                                          value: 'report',
                                          child: Text(
                                            'Report User',
                                            style: TextStyle(color: textColor),
                                          ),
                                        ),
                                        PopupMenuItem(
                                          value: 'block',
                                          child: Text(
                                            'Block User',
                                            style: TextStyle(
                                              color: Colors.redAccent,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 2),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: isFromMe
                                      ? AppColors.primaryDim
                                      : surfaceColor,
                                  borderRadius: BorderRadius.circular(12)
                                      .copyWith(
                                        topLeft: isFromMe
                                            ? const Radius.circular(12)
                                            : const Radius.circular(2),
                                        bottomRight: isFromMe
                                            ? const Radius.circular(2)
                                            : const Radius.circular(12),
                                      ),
                                ),
                                child: Text(
                                  displayMsg,
                                  style: const TextStyle(
                                    color: textColor,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
              ),

              // Input Area
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: surfaceColor,
                  borderRadius: const BorderRadius.vertical(
                    bottom: Radius.circular(16),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _controller,
                        maxLength: _maxMessageLength,
                        inputFormatters: [
                          LengthLimitingTextInputFormatter(_maxMessageLength),
                        ],
                        style: const TextStyle(color: textColor, fontSize: 14),
                        onChanged: _onTextChanged,
                        onSubmitted: (_) => _sendMessage(),
                        decoration: InputDecoration(
                          hintText: 'Type a message...',
                          hintStyle: const TextStyle(color: hintColor),
                          counterText: '',
                          filled: true,
                          fillColor: bgColor,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(20),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      icon: const Icon(Icons.send, color: AppColors.primary),
                      onPressed: _sendMessage,
                      constraints: const BoxConstraints(),
                      padding: EdgeInsets.zero,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatTime(dynamic timestamp) {
    if (timestamp == null) return '';
    try {
      final dt = DateTime.fromMillisecondsSinceEpoch((timestamp as int) * 1000);
      return DateFormat('HH:mm').format(dt);
    } catch (_) {
      return '';
    }
  }
}
