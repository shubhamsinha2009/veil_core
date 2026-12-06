import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../auth/auth.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/engine/domain/models/session_enums.dart';
import '../../../../core/engine/data/handlers/websocket_session_handler.dart';
import '../../../../core/theme/colors.dart';
import '../../../../core/theme/bloc/theme_bloc.dart';
import '../../../../core/theme/bloc/theme_state.dart';
import '../../../profile/presentation/screens/profile_view_screen.dart';

class LeaderboardScreen extends StatefulWidget {
  final VoidCallback? onBack;
  const LeaderboardScreen({super.key, this.onBack});

  @override
  State<LeaderboardScreen> createState() => _LeaderboardScreenState();
}

class _LeaderboardScreenState extends State<LeaderboardScreen> {
  late final WebSocketSessionHandler _handler;

  @override
  void initState() {
    super.initState();
    _handler = sl.webSocketSessionHandler;
    _handler.requestLeaderboard();
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ThemeBloc, ThemeState>(
      builder: (context, themeState) {
        final palette = AppColors.getPalette(themeState.mode);

        return Scaffold(
          backgroundColor: palette.background,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            title: Text(
              'GLOBAL RANKINGS',
              style: GoogleFonts.cinzel(
                color: palette.primary,
                fontSize: 20,
                fontWeight: FontWeight.bold,
                letterSpacing: 2,
              ),
            ),
            leading: IconButton(
              icon: Icon(Icons.arrow_back, color: palette.textSecondary),
              onPressed: () {
                if (widget.onBack != null) {
                  widget.onBack!();
                } else {
                  Navigator.pop(context);
                }
              },
            ),
          ),
          body: StreamBuilder<List<UserStats>>(
            stream: _handler.leaderboardStream,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting &&
                  !snapshot.hasData) {
                if (_handler.connectionStatus != ConnectionStatus.connected) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Not connected to server',
                          style: TextStyle(color: palette.textSecondary),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: () => _handler.requestLeaderboard(),
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  );
                }
                return Center(
                  child: CircularProgressIndicator(color: palette.primary),
                );
              }

              if (snapshot.hasError) {
                return Center(
                  child: Text(
                    'Error: ${snapshot.error}',
                    style: TextStyle(color: palette.danger),
                  ),
                );
              }

              final players = snapshot.data ?? [];

              if (players.isEmpty) {
                return Center(
                  child: Text(
                    'No rankings available yet',
                    style: TextStyle(color: palette.textTertiary),
                  ),
                );
              }

              final authState = context.watch<AuthBloc>().state;
              final currentUid = authState is Authenticated
                  ? authState.user.uid
                  : null;
              final ownIndex = currentUid == null
                  ? -1
                  : players.indexWhere((p) => p.userId == currentUid);

              return Column(
                children: [
                  if (currentUid != null)
                    Container(
                      margin: const EdgeInsets.fromLTRB(24, 8, 24, 4),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: palette.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: palette.primary.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'YOUR RANK',
                            style: GoogleFonts.inter(
                              color: palette.primary,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1,
                            ),
                          ),
                          Text(
                            ownIndex >= 0
                                ? '#${ownIndex + 1} (${players[ownIndex].wins} wins)'
                                : 'Outside top ${players.length}',
                            style: GoogleFonts.cinzel(
                              color: palette.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  Expanded(
                    child: RefreshIndicator(
                      onRefresh: () async => _handler.requestLeaderboard(),
                      child: ListView.builder(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 16,
                        ),
                        itemCount: players.length,
                        itemBuilder: (context, index) {
                          final player = players[index];
                          return _buildLeaderboardTile(
                            index + 1,
                            player,
                            palette,
                          );
                        },
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildLeaderboardTile(
    int rank,
    UserStats player,
    AppColorPalette palette,
  ) {
    final bool isTop3 = rank <= 3;
    final Color rankColor = rank == 1
        ? const Color(0xFFFFD700) // Gold
        : rank == 2
        ? const Color(0xFFC0C0C0) // Silver
        : rank == 3
        ? const Color(0xFFCD7F32) // Bronze
        : palette.textTertiary;

    return InkWell(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ProfileViewScreen(userId: player.userId),
          ),
        );
      },
      borderRadius: BorderRadius.circular(16),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: palette.surfaceLight,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isTop3 ? rankColor.withValues(alpha: 0.3) : palette.divider,
            width: isTop3 ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 32,
              child: Text(
                '$rank',
                style: GoogleFonts.cinzel(
                  color: rankColor,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 12),
            CircleAvatar(
              radius: 20,
              backgroundColor: palette.primary.withValues(alpha: 0.1),
              backgroundImage:
                  player.photoUrl != null && player.photoUrl!.isNotEmpty
                  ? NetworkImage(player.photoUrl!)
                  : null,
              onBackgroundImageError:
                  player.photoUrl != null && player.photoUrl!.isNotEmpty
                  ? (_, _) {}
                  : null,
              child: player.photoUrl == null || player.photoUrl!.isEmpty
                  ? Icon(Icons.person, color: palette.primary, size: 20)
                  : null,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    player.name,
                    style: GoogleFonts.inter(
                      color: palette.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    player.rank.toUpperCase(),
                    style: GoogleFonts.inter(
                      color: palette.textTertiary,
                      fontSize: 10,
                      fontWeight: FontWeight.w500,
                      letterSpacing: 0.5,
                    ),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '${player.wins} WINS',
                  style: GoogleFonts.cinzel(
                    color: palette.primary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  '${player.winRate.toStringAsFixed(1)}% WR',
                  style: GoogleFonts.inter(
                    color: palette.textTertiary,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
