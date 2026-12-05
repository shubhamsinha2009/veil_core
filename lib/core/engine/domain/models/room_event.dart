import 'package:equatable/equatable.dart';
import 'participant.dart';

abstract class RoomEvent extends Equatable {
  const RoomEvent();

  @override
  List<Object?> get props => [];
}

class RoomCreated extends RoomEvent {
  final String roomCode;
  final String roomId;
  final String roomName;
  final String hostId;
  final int? createdAt;

  const RoomCreated({
    required this.roomCode,
    required this.roomId,
    required this.roomName,
    required this.hostId,
    this.createdAt,
  });

  factory RoomCreated.fromJson(Map<String, dynamic> json) {
    final roomCode = json['roomCode'] as String? ?? '';
    return RoomCreated(
      roomCode: roomCode,
      roomId: json['roomId'] as String? ?? roomCode,
      roomName: json['roomName'] as String? ?? '',
      hostId: json['hostId'] as String? ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [roomCode, roomId, roomName, hostId, createdAt];
}

class RoomJoined extends RoomEvent {
  final String roomCode;
  final String roomName;
  final String hostId;
  final int? createdAt;

  const RoomJoined({
    required this.roomCode,
    required this.roomName,
    required this.hostId,
    this.createdAt,
  });

  factory RoomJoined.fromJson(Map<String, dynamic> json) {
    return RoomJoined(
      roomCode: json['roomCode'] as String? ?? '',
      roomName: json['roomName'] as String? ?? '',
      hostId: json['hostId'] as String? ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [roomCode, roomName, hostId, createdAt];
}

class RoomUpdated extends RoomEvent {
  final String roomCode;
  final String? roomName;
  final String hostId;
  final List<Participant> participants;
  final int playerCount;
  final int maxPlayers;
  final double bootAmount;
  final bool isGameStarted;
  final int? createdAt;

  const RoomUpdated({
    required this.roomCode,
    this.roomName,
    required this.hostId,
    required this.participants,
    required this.playerCount,
    required this.maxPlayers,
    required this.bootAmount,
    required this.isGameStarted,
    this.createdAt,
  });

  factory RoomUpdated.fromJson(
    Map<String, dynamic> json, {
    String? currentUserId,
  }) {
    final participantsList = json['participants'] as List<dynamic>? ?? [];
    final participants = participantsList.map((p) {
      final pMap = p as Map<String, dynamic>;
      final rawId = pMap['id'] as String?;
      final sessionId = pMap['sessionId'] as String? ?? '';
      final pId = rawId ?? sessionId;
      final isMe =
          (rawId != null && currentUserId != null && rawId == currentUserId) ||
          rawId == 'me' ||
          (currentUserId != null && pId == currentUserId);
      return Participant(
        id: isMe ? 'me' : pId,
        sessionId: sessionId,
        name: pMap['name'] as String? ?? 'Player',
        avatarUrl: pMap['avatarUrl'] as String?,
        rank: pMap['rank'] as String?,
        unitCount: (pMap['cardCount'] as num?)?.toInt() ?? 0,
        isMe: isMe,
        isActive: pMap['isActive'] as bool? ?? false,
        isDisconnected: pMap['isDisconnected'] as bool? ?? false,
      );
    }).toList();

    return RoomUpdated(
      roomCode: json['roomCode'] as String? ?? '',
      roomName: json['roomName'] as String?,
      hostId: json['hostId'] as String? ?? '',
      participants: participants,
      playerCount: (json['playerCount'] as num?)?.toInt() ?? participants.length,
      maxPlayers: (json['maxPlayers'] as num?)?.toInt() ?? 5,
      bootAmount: (json['bootAmount'] as num?)?.toDouble() ?? 0.0,
      isGameStarted: json['isGameStarted'] as bool? ?? false,
      createdAt: (json['createdAt'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [
    roomCode,
    roomName,
    hostId,
    participants,
    playerCount,
    maxPlayers,
    bootAmount,
    isGameStarted,
    createdAt,
  ];
}

class RoomError extends RoomEvent {
  final String code;
  final String message;

  const RoomError({required this.code, required this.message});

  @override
  List<Object?> get props => [code, message];
}
