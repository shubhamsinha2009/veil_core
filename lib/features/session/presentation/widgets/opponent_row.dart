import 'package:material_ui/material_ui.dart';
import '../../../../core/utils/app_logger.dart';
import '../bloc/session_state.dart';
import '../utils/session_constants.dart';
import 'participant_avatar.dart';

class OpponentRow extends StatelessWidget {
  final SessionBlocState state;
  final Map<String, GlobalKey> avatarKeys;

  const OpponentRow({super.key, required this.state, required this.avatarKeys});

  List<dynamic> _getOrderedOpponents() {
    final allParticipants = state.engineState.participants;
    final meIndex = allParticipants.indexWhere((p) => p.isMe);

    List<dynamic> opponents;
    if (meIndex == -1) {
      // Spectator or error: just show everyone else
      opponents = allParticipants.where((p) => !p.isMe).toList();
    } else {
      // Circular sort: Start after 'Me', go to end, then wrap around to start
      final afterMe = allParticipants.sublist(meIndex + 1);
      final beforeMe = allParticipants.sublist(0, meIndex);
      opponents = [...afterMe, ...beforeMe];
    }

    // Ensure uniqueness by ID to prevent GlobalKey collisions
    // AND explicitly remove 'me' by ID and isMe flag to prevent conflict with SessionHandView
    final seenIds = <String>{};
    final uniqueOpponents = opponents
        .where((p) => !p.isMe && p.id != SessionIds.me)
        .where((p) => seenIds.add(p.id))
        .toList();

    AppLogger.info(
      'OpponentRow: Ordered ${uniqueOpponents.length} opponents (meIndex: ${meIndex != -1 ? meIndex : "not found"})',
      data: {'ids': uniqueOpponents.map((p) => p.id).toList()},
    );

    return uniqueOpponents;
  }

  @override
  Widget build(BuildContext context) {
    final opponents = _getOrderedOpponents();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: SizedBox(
        height: 104,
        child: opponents.length > 4
            ? SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: opponents.map((p) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: SizedBox(
                        width: 76,
                        child: ParticipantAvatar(
                          key: avatarKeys[p.id],
                          participant: p,
                          size: 56,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              )
            : Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: opponents.map((p) {
                  return Flexible(
                    child: ParticipantAvatar(
                      key: avatarKeys[p.id],
                      participant: p,
                      size: 60,
                    ),
                  );
                }).toList(),
              ),
      ),
    );
  }
}
