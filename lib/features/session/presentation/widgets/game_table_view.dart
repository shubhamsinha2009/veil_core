import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/engine/engine.dart' as engine;
import '../bloc/session_bloc.dart';
import '../bloc/session_event.dart';
import '../bloc/session_state.dart';
import 'animated_pile_view.dart';
import 'claim_badge.dart';

class GameTableView extends StatelessWidget {
  final SessionBlocState state;
  final GlobalKey pileKey;

  const GameTableView({super.key, required this.state, required this.pileKey});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double finalWidth = (constraints.maxWidth - 32).clamp(120.0, 600.0);
        final double finalHeight = constraints.maxHeight;

        final isShuffling =
            state.lastEvent == engine.SessionEventType.shuffling;
        final phase = state.engineState.currentPhase;
        final showClaimBadge =
            state.lastMove != null &&
            !state.isRevealingBluff &&
            (phase == engine.SessionPhase.challenging ||
                phase == engine.SessionPhase.thinking);

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16.0),
          child: Stack(
            alignment: Alignment.center,
            children: [
              AnimatedPileView(
                pileKey: pileKey,
                pileCount: state.engineState.pileCount,
                roundStatus: state.roundStatus,
                isShuffling: isShuffling,
                width: finalWidth,
                height: finalHeight,
                onTap: () {
                  if (state.isMyTurn && !state.isRoundSet) {
                    context.read<SessionBloc>().add(
                      RankSelectionToggleRequested(),
                    );
                  }
                },
              ),
              if (showClaimBadge)
                Positioned(
                  bottom: finalHeight < 160 ? 6 : 14,
                  child: IgnorePointer(
                    child: ClaimBadge(
                      lastMove: state.lastMove!,
                      cardCount: state.lastEventCardCount > 0
                          ? state.lastEventCardCount
                          : state.lastMove!.actualUnits.length,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
