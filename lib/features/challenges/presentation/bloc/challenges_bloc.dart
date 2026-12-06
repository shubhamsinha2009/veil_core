import 'dart:async';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:equatable/equatable.dart';
import '../../domain/models/daily_challenge.dart';
import '../../data/challenges_repository.dart';

// Events
abstract class ChallengesEvent extends Equatable {
  @override
  List<Object?> get props => [];
}

class LoadChallenges extends ChallengesEvent {}

class ClaimChallenge extends ChallengesEvent {
  final String challengeId;
  ClaimChallenge(this.challengeId);
  @override
  List<Object?> get props => [challengeId];
}

class _UpdateChallenges extends ChallengesEvent {
  final List<DailyChallenge> challenges;
  _UpdateChallenges(this.challenges);
  @override
  List<Object?> get props => [challenges];
}

class _LoadTimedOut extends ChallengesEvent {}

class _ChallengeClaimed extends ChallengesEvent {
  final Map<String, dynamic> result;
  _ChallengeClaimed(this.result);
  @override
  List<Object?> get props => [result];
}

// State
abstract class ChallengesState extends Equatable {
  @override
  List<Object?> get props => [];
}

class ChallengesInitial extends ChallengesState {}

class ChallengesLoading extends ChallengesState {}

class ChallengesLoaded extends ChallengesState {
  final List<DailyChallenge> challenges;
  final String? feedback;
  final bool isFeedbackError;
  ChallengesLoaded(
    this.challenges, {
    this.feedback,
    this.isFeedbackError = false,
  });
  @override
  List<Object?> get props => [challenges, feedback, isFeedbackError];
}

class ChallengesError extends ChallengesState {
  final String message;
  ChallengesError(this.message);
  @override
  List<Object?> get props => [message];
}

// Bloc
class ChallengesBloc extends Bloc<ChallengesEvent, ChallengesState> {
  final ChallengesRepository _repository;
  StreamSubscription? _subscription;
  StreamSubscription? _claimSubscription;
  Timer? _loadTimer;

  ChallengesBloc(this._repository) : super(ChallengesInitial()) {
    on<LoadChallenges>(_onLoadChallenges);
    on<ClaimChallenge>(_onClaimChallenge);
    on<_UpdateChallenges>(_onUpdateChallenges);
    on<_LoadTimedOut>(_onLoadTimedOut);
    on<_ChallengeClaimed>(_onChallengeClaimed);

    _subscription = _repository.challengesStream.listen((challenges) {
      add(_UpdateChallenges(challenges));
    });

    _claimSubscription = _repository.claimResultStream.listen((result) {
      add(_ChallengeClaimed(result));
    });
  }

  void _onLoadChallenges(LoadChallenges event, Emitter<ChallengesState> emit) {
    _loadTimer?.cancel();
    if (!_repository.isConnected) {
      emit(
        ChallengesError(
          'Not connected to server. Please check your connection and retry.',
        ),
      );
      return;
    }
    emit(ChallengesLoading());
    _repository.fetchChallenges();
    _loadTimer = Timer(const Duration(seconds: 6), () {
      if (!isClosed && state is ChallengesLoading) {
        add(_LoadTimedOut());
      }
    });
  }

  void _onLoadTimedOut(_LoadTimedOut event, Emitter<ChallengesState> emit) {
    if (state is ChallengesLoading) {
      emit(ChallengesError('Timed out loading challenges. Please try again.'));
    }
  }

  void _onClaimChallenge(ClaimChallenge event, Emitter<ChallengesState> emit) {
    if (!_repository.isConnected) {
      if (state is ChallengesLoaded) {
        final current = state as ChallengesLoaded;
        emit(
          ChallengesLoaded(
            current.challenges,
            feedback: 'Not connected to server.',
            isFeedbackError: true,
          ),
        );
      }
      return;
    }
    _repository.claimReward(event.challengeId);
  }

  void _onChallengeClaimed(
    _ChallengeClaimed event,
    Emitter<ChallengesState> emit,
  ) {
    final success = event.result['success'] as bool? ?? true;
    final reward = event.result['reward'];
    final message =
        event.result['message'] as String? ??
        (success
            ? (reward != null ? 'Claimed +$reward coins!' : 'Reward claimed!')
            : 'Failed to claim reward.');

    if (state is ChallengesLoaded) {
      final current = state as ChallengesLoaded;
      emit(
        ChallengesLoaded(
          current.challenges,
          feedback: message,
          isFeedbackError: !success,
        ),
      );
    }
    if (success && _repository.isConnected) {
      _repository.fetchChallenges();
    }
  }

  void _onUpdateChallenges(
    _UpdateChallenges event,
    Emitter<ChallengesState> emit,
  ) {
    _loadTimer?.cancel();
    emit(ChallengesLoaded(event.challenges));
  }

  @override
  Future<void> close() {
    _loadTimer?.cancel();
    _subscription?.cancel();
    _claimSubscription?.cancel();
    return super.close();
  }
}
