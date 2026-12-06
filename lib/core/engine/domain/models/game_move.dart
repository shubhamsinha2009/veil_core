import 'package:equatable/equatable.dart';
import 'unit.dart';

class GameMove extends Equatable {
  final String playerId;
  final UnitRank declaredRank;
  final List<Unit> actualUnits;

  const GameMove({
    required this.playerId,
    required this.declaredRank,
    required this.actualUnits,
  });

  @override
  List<Object?> get props => [playerId, declaredRank, actualUnits];
}
