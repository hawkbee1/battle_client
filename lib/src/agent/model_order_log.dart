import 'dart:async';

import 'package:battle_client/src/agent/model_agent.dart';
import 'package:battle_client/src/battle_client.dart';
import 'package:battle_protocol/battle_protocol.dart';

/// {@template model_order_row}
/// One row of the AI-tuning log (next-devs item 4): an order a model gave.
/// The first columns are those of a player's battle log (datetime,
/// section, unit, action, result); the others tune the models: which
/// [model], how long it thought ([timeSpent]), the [order] as sent, with
/// the host's ids, and the tokens. A shot's [result] is its outcome once
/// the section sees it: hit, missed, or refused after its wait.
/// {@endtemplate}
final class ModelOrderRow {
  /// {@macro model_order_row}
  const new({
    required this.datetime,
    required this.battleTime,
    required this.section,
    required this.unit,
    required this.action,
    required this.result,
    required this.model,
    required this.timeSpent,
    required this.order,
    this.unitType,
    this.loadMs = 0,
    this.promptTokens = 0,
    this.answerTokens = 0,
  });

  /// The wall time of the decision.
  final DateTime datetime;

  /// The battle time of the decision.
  final Duration battleTime;

  /// The section.
  final String section;

  /// The unit, by its host id, as the model named it when it names none.
  final String unit;

  /// Its type, when the section knows the unit.
  final String? unitType;

  /// What the model asked.
  final String action;

  /// What came of it.
  final String result;

  /// The model.
  final String model;

  /// The time the model took for the whole decision.
  final Duration timeSpent;

  /// The order as the model wrote it, with the host's ids.
  final Map<String, Object?> order;

  /// The milliseconds spent loading the model.
  final int loadMs;

  /// The tokens of the prompt.
  final int promptTokens;

  /// The tokens of the answer.
  final int answerTokens;

  /// This row with [result] instead.
  ModelOrderRow withResult(String result) => ModelOrderRow(
    datetime: datetime,
    battleTime: battleTime,
    section: section,
    unit: unit,
    unitType: unitType,
    action: action,
    result: result,
    model: model,
    timeSpent: timeSpent,
    order: order,
    loadMs: loadMs,
    promptTokens: promptTokens,
    answerTokens: answerTokens,
  );

  /// The row as JSON, one key per column.
  Map<String, Object?> toJson() => {
    'datetime': datetime.toUtc().toIso8601String(),
    'section': section,
    'unit': unit,
    'action': action,
    'result': result,
    'model': model,
    'time_spent_ms': timeSpent.inMilliseconds,
    'order': order,
    'battle_time_s': battleTime.inMilliseconds / 1000,
    'unit_type': unitType,
    'load_ms': loadMs,
    'prompt_tokens': promptTokens,
    'answer_tokens': answerTokens,
  };
}

/// A shot sent and accepted, waiting for its outcome: the end of its
/// wait, when it waited, or its refusal at that end.
final class _Shot {
  new(this.row, {required this.seq, required this.unitId, required this.after});

  final ModelOrderRow row;
  final int seq;
  final String unitId;
  final Duration after;
  Duration? until;
  String? refusal;
}

/// {@template model_order_log}
/// The AI-tuning log of a [ModelAgent] (next-devs item 4): one row per
/// order of each decision [record]ed, given to [write]. A row is written
/// at once, except for an accepted shot: it waits until the section sees
/// what came of it. That is the unit's first shot from then on, or, for a
/// shot that waited for its weapon, from the end of its wait, or a refusal
/// at the end of its wait. A shot beyond the unit's AP is refused at once
/// (`not_enough_ap`, COMBAT-06): its row is written then. [close] writes
/// the shots still waiting.
///
/// It reads the outcomes from the section's own stream: what the host
/// sends the section, nothing more (decision 237).
/// {@endtemplate}
final class ModelOrderLog {
  /// {@macro model_order_log}
  new(this.agent, this.write);

  /// The agent.
  final ModelAgent agent;

  /// Where its rows go.
  final void Function(ModelOrderRow row) write;

  final _pending = <_Shot>[];
  final _delayed = <int, (Duration, Duration)>{};
  final _refused = <int, (Duration, String)>{};
  final _shots = <(Duration, String, String)>[];
  StreamSubscription<HostMessage>? _listening;

  /// How long what the section heard waits for the order it answers: an
  /// order is recorded once its decision ends, after its first events.
  static const _kept = Duration(minutes: 10);

  /// Starts hearing the section's stream, until [close].
  StreamSubscription<HostMessage> start() =>
      _listening = agent.client.messages.listen(_hear);

  /// Logs the orders of [decision].
  void record(ModelDecision decision) {
    final answer = decision.answer;
    final ids = agent.modelView.ids;
    for (final order in decision.orders) {
      final given = order.given;
      final unit = given['unit'];
      final unitId = unit is String ? ids.long(unit) : '$unit';
      final target = given['target'];
      final row = ModelOrderRow(
        datetime: decision.at,
        battleTime: decision.battleTime,
        section: agent.client.seat!.sectionId,
        unit: unitId,
        unitType: agent.client.view.units[unitId]?.unitType,
        action: '${given['action']}',
        result: '',
        model: agent.model.name,
        timeSpent: decision.elapsed,
        order: {
          ...given,
          'unit': unitId,
          if (target is String) 'target': ids.long(target),
        },
        loadMs: answer?.loadMs ?? 0,
        promptTokens: answer?.promptTokens ?? 0,
        answerTokens: answer?.answerTokens ?? 0,
      );
      switch ((order.order, order.answer)) {
        case (Fire(), CommandAnswer(:final seq?)):
          _pending.add(
            _Shot(row, seq: seq, unitId: unitId, after: decision.battleTime)
              ..until = _delayed.remove(seq)?.$2
              ..refusal = _refused.remove(seq)?.$2,
          );
        case (_, CommandAnswer(:final refusal?)):
          write(row.withResult('refused $refusal'));
        case (_, CommandAnswer()):
          write(row.withResult('accepted'));
        case (_, null) when order.invalid != null:
          write(row.withResult('not sent: ${order.invalid}'));
        case (_, null):
          write(row.withResult('no answer'));
      }
    }
    _resolve();
  }

  /// Stops hearing the section's stream, and writes the shots whose
  /// outcome it has not seen.
  void close() {
    unawaited(_listening?.cancel());
    for (final shot in _pending) {
      write(shot.row.withResult('accepted, outcome not seen'));
    }
    _pending.clear();
  }

  void _hear(HostMessage message) {
    if (message is! TickUpdate) return;
    for (final event in message.events) {
      switch (event) {
        case OrderDelayed(:final seq, :final until):
          if (_shotOf(seq) case final shot?) {
            shot.until = until;
          } else {
            _delayed[seq] = (message.at, until);
          }
        case OrderRefused(:final seq, :final reason):
          if (_shotOf(seq) case final shot?) {
            shot.refusal = reason;
          } else {
            _refused[seq] = (message.at, reason);
          }
        case _:
          break;
      }
    }
    for (final burst in message.bursts) {
      final hit = [
        for (final Impact(:targetId, :damage, :result) in burst.impacts)
          '$targetId -${damage.round()} hp (${result.name})',
      ];
      _shots.add((
        message.at,
        burst.attackerId,
        burst.hits == 0
            ? 'missed'
            : 'hit ${burst.hits}/${burst.shots}: ${hit.join(', ')}',
      ));
    }
    for (final fired in message.fired) {
      _shots.add((message.at, fired.attackerId, 'fired, outcome not seen'));
    }
    final old = message.at - _kept;
    _shots.removeWhere((seen) => seen.$1 < old);
    _delayed.removeWhere((_, heard) => heard.$1 < old);
    _refused.removeWhere((_, heard) => heard.$1 < old);
    _resolve();
  }

  _Shot? _shotOf(int seq) =>
      _pending.where((shot) => shot.seq == seq).firstOrNull;

  void _resolve() {
    for (final shot in List.of(_pending)) {
      final waited = shot.until;
      final prefix = waited == null
          ? ''
          : 'waited ${(waited - shot.after).inSeconds} s, ';
      final String? outcome;
      if (shot.refusal case final reason?) {
        outcome = 'refused $reason';
      } else {
        final from = waited ?? shot.after;
        final index = _shots.indexWhere(
          (seen) => seen.$2 == shot.unitId && seen.$1 >= from,
        );
        outcome = index < 0 ? null : _shots.removeAt(index).$3;
      }
      if (outcome == null) continue;
      _pending.remove(shot);
      write(shot.row.withResult('$prefix$outcome'));
    }
  }
}
