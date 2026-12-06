import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:firebase_auth/firebase_auth.dart';
import '../../domain/models/user_profile.dart';
import '../../domain/models/match_history_item.dart';
import '../../../auth/domain/models/user_stats.dart';
import '../../../../core/engine/data/handlers/websocket_session_handler.dart';
import '../../../../core/config/app_config.dart';

class ProfileRepository {
  final WebSocketSessionHandler _handler;

  ProfileRepository(this._handler);

  /// Get a user's profile by their ID
  Future<UserProfile> getProfile(String userId) async {
    final currentUser = FirebaseAuth.instance.currentUser;
    final isOwnProfile = currentUser?.uid == userId;

    try {
      final token = await currentUser?.getIdToken();
      final url = Uri.parse('${AppConfig.instance.apiBaseUrl}/users/$userId');
      final response = await http
          .get(
            url,
            headers: {
              if (token != null && token.isNotEmpty)
                'Authorization': 'Bearer $token',
            },
          )
          .timeout(const Duration(seconds: 6));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final isFriend = isOwnProfile ? false : await this.isFriend(userId);

        return UserProfile(
          userId: userId,
          name:
              (data['name'] as String?) ??
              (isOwnProfile ? currentUser?.displayName : null) ??
              'Unknown',
          photoUrl:
              (data['photoUrl'] as String?) ??
              (isOwnProfile ? currentUser?.photoURL : null),
          bio: data['bio'],
          stats: UserStats.fromJson(data['stats'] ?? {}),
          isOnline: isOwnProfile ? true : (data['isOnline'] ?? false),
          isFriend: isFriend,
          joinedDate: DateTime.parse(
            data['createdAt'] ?? DateTime.now().toIso8601String(),
          ),
        );
      } else {
        throw Exception('Failed to load profile: ${response.statusCode}');
      }
    } catch (e) {
      if (isOwnProfile && currentUser != null && _handler.lastStats != null) {
        return UserProfile(
          userId: currentUser.uid,
          name: currentUser.displayName ?? 'Player',
          photoUrl: currentUser.photoURL,
          bio: null,
          stats: _handler.lastStats!,
          isOnline: true,
          isFriend: false,
          joinedDate: currentUser.metadata.creationTime ?? DateTime.now(),
        );
      }
      rethrow;
    }
  }

  /// Check if a user is your friend
  Future<bool> isFriend(String userId) async {
    return _handler.currentFriends.any(
      (f) => f.friendId == userId || f.userId == userId,
    );
  }

  /// Add a user as a friend
  Future<void> addFriend(String userId) async {
    _handler.addFriend(userId);
  }

  /// Remove a friend
  Future<void> removeFriend(String userId) async {
    _handler.removeFriend(userId);
  }

  // --- Match History ---

  Stream<List<MatchHistoryItem>> get myMatchHistoryStream =>
      _handler.matchHistoryController.stream;

  Future<void> fetchMyMatchHistory() async {
    _handler.requestMatchHistory();
  }
}
