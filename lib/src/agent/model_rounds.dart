import 'dart:async';

import 'package:battle_client/src/agent/model_agent.dart';
import 'package:battle_client/src/ports/clock.dart';

/// {@template model_rounds}
/// Several [ModelAgent]s of one battle taking turns in strict rounds: each
/// agent decides once a round, one after another, all the agents of a team
/// together. The team that decides first changes every round, so that
/// deciding first, which gave blue its lead in the night trials of
/// 2026-11-29, goes to each team in turn; a team decides right after its
/// model's last turn, so two models load once a round, not once a player.
/// {@endtemplate}
final class ModelRounds {
  /// {@macro model_rounds}
  new(this.agents, {required this.clock, required this.every});

  /// Its agents.
  final List<ModelAgent> agents;

  /// Its wall clock.
  final Clock clock;

  /// The least time a round lasts.
  final Duration every;

  /// The rounds played.
  int get rounds => _rounds;
  var _rounds = 0;
  var _stopped = false;

  /// The agents in the order they decide in the next round.
  List<ModelAgent> get order {
    final teams = {for (final agent in agents) agent.team}.toList()
      ..sort((a, b) => (a ?? '').compareTo(b ?? ''));
    final first = teams.isEmpty ? 0 : _rounds % teams.length;
    return [
      for (final team in [...teams.skip(first), ...teams.take(first)])
        ...agents.where((agent) => agent.team == team),
    ];
  }

  /// Plays one round; gives each decision with its agent.
  Future<List<(ModelAgent, ModelDecision)>> play() async {
    final decisions = <(ModelAgent, ModelDecision)>[];
    for (final agent in order) {
      if (_stopped) break;
      if (await agent.decide() case final decision?) {
        decisions.add((agent, decision));
      }
    }
    _rounds++;
    return decisions;
  }

  /// Plays rounds until [until] or [stop]; each round lasts at least
  /// [every]. [onRound] hears each round's decisions.
  Future<void> run(
    DateTime until, {
    void Function(List<(ModelAgent, ModelDecision)> decisions)? onRound,
  }) async {
    while (!_stopped && clock.now().isBefore(until)) {
      final start = clock.now();
      final decisions = await play();
      onRound?.call(decisions);
      final rest = start.add(every).difference(clock.now());
      if (!_stopped && rest > Duration.zero) {
        await Future<void>.delayed(rest);
      }
    }
  }

  /// Stops after the decision under way.
  void stop() => _stopped = true;
}
