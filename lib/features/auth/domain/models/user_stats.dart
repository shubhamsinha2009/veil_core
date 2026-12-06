import 'package:equatable/equatable.dart';

class UserStats extends Equatable {
  final String userId;
  final String name;
  final int gamesPlayed;
  final int wins;
  final int losses;
  final String rank;
  final int coins;
  final String? photoUrl;

  const UserStats({
    required this.userId,
    required this.name,
    this.gamesPlayed = 0,
    this.wins = 0,
    this.losses = 0,
    this.rank = 'Novice',
    this.coins = 1000,
    this.photoUrl,
  });

  factory UserStats.fromJson(Map<String, dynamic> json) {
    return UserStats(
      userId: json['userId'] as String? ?? '',
      name: json['name'] as String? ?? 'Unknown',
      gamesPlayed: json['gamesPlayed'] as int? ?? 0,
      wins: json['wins'] as int? ?? 0,
      losses: json['losses'] as int? ?? 0,
      rank: json['rank'] as String? ?? 'Novice',
      coins: json['coins'] as int? ?? 1000,
      photoUrl: (json['photoUrl'] ?? json['avatarUrl']) as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'userId': userId,
      'name': name,
      'gamesPlayed': gamesPlayed,
      'wins': wins,
      'losses': losses,
      'rank': rank,
      'coins': coins,
      if (photoUrl != null) 'photoUrl': photoUrl,
    };
  }

  double get winRate {
    if (gamesPlayed == 0) return 0.0;
    return (wins / gamesPlayed) * 100;
  }

  @override
  List<Object?> get props => [
    userId,
    name,
    gamesPlayed,
    wins,
    losses,
    rank,
    coins,
    photoUrl,
  ];
}
