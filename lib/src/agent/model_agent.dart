import 'dart:async';
import 'dart:math';

import 'package:battle_client/src/agent/model_view.dart';
import 'package:battle_client/src/battle_client.dart';
import 'package:battle_client/src/held_view.dart';
import 'package:battle_client/src/ports/clock.dart';
import 'package:battle_client/src/ports/order_model.dart';
import 'package:battle_protocol/battle_protocol.dart';

/// {@template model_order}
/// One order a model gave: [given] as it wrote it, the [order] built from
/// it and the host's [answer], or why it was not sent ([invalid]). An
/// order sent and not answered in time has neither an answer nor a reason.
/// {@endtemplate}
final class ModelOrder {
  /// {@macro model_order}
  const new({required this.given, this.order, this.answer, this.invalid});

  /// The order as the model wrote it.
  final Map<String, Object?> given;

  /// The order sent.
  final Order? order;

  /// The host's answer.
  final CommandAnswer? answer;

  /// Why it was not sent.
  final String? invalid;
}

/// {@template model_decision}
/// One decision of a [ModelAgent], made at [at], [battleTime] in battle
/// time: the [view] its model read,
/// the model's [answer] after [elapsed], or the [error] it gave instead,
/// and its [orders]. [reinforced] tells that the section had no unit on
/// the field and bought its starting units again first.
/// {@endtemplate}
final class ModelDecision {
  /// {@macro model_decision}
  const new({
    required this.at,
    required this.battleTime,
    required this.view,
    required this.elapsed,
    this.answer,
    this.error,
    this.orders = const [],
    this.reinforced = false,
  });

  /// The wall time it started.
  final DateTime at;

  /// The battle time it started.
  final Duration battleTime;

  /// What the model read.
  final String view;

  /// The time the model took.
  final Duration elapsed;

  /// The model's answer.
  final ModelAnswer? answer;

  /// What the model failed with instead.
  final Object? error;

  /// The orders it gave.
  final List<ModelOrder> orders;

  /// Whether the section bought its starting units again first.
  final bool reinforced;
}

/// {@template model_agent}
/// An AI player whose orders come from a language model (next-devs
/// item 4), ported from soul's night trials of 2026-11-29: each [decide]
/// shows the model its section's view as text ([ModelView]) and sends the
/// orders it answers in JSON, with short unit ids mapped back to the
/// host's. A unit's waiting orders and the answers to its last orders are
/// in the next view.
///
/// It checks nothing the host checks (stack decision 8): it only drops
/// what names no unit of its section, no relic, or no place.
/// {@endtemplate}
final class ModelAgent {
  /// {@macro model_agent}
  new({
    required this.client,
    required this.model,
    required ModelRules rules,
    required this.clock,
    this.startingUnits = const [],
    this.maxOrders = 8,
    this.answerTimeout = const Duration(seconds: 15),
    this.metresPerAp = 0.8,
  }) : modelView = ModelView(rules: rules, ids: ShortIds());

  /// Its client.
  final BattleClient client;

  /// Its model.
  final OrderModel model;

  /// What it shows its model.
  final ModelView modelView;

  /// Its wall clock.
  final Clock clock;

  /// The unit types it buys, then deploys, whenever its section has no
  /// unit on the field.
  final List<String> startingUnits;

  /// The most orders it sends from one answer.
  final int maxOrders;

  /// How long it waits for the host's answer to an order.
  final Duration answerTimeout;

  /// How far a move goes for each AP its unit has: a longer move is cut
  /// to that length toward its point, as the interface shows a unit how far
  /// it can go (decision 245). About 1 AP a metre on foot, more on rough
  /// ground: a unit's share halves after a move refused for its AP and
  /// grows back after an accepted one. Null sends moves as given.
  final double? metresPerAp;

  final _reach = <String, double>{};

  final _last = <String>[];

  /// Its team; null before its client signs in.
  String? get team => client.seat?.team;

  /// Deploys its stored commander, buys [startingUnits], then deploys every
  /// other unit its section stores: nothing is bought or deployed while the
  /// commander is away (decision 250).
  Future<void> deploy() async {
    await _deployStored(commander: true);
    for (final type in startingUnits) {
      await _send(BuyUnit(unitType: type), 'buy $type');
    }
    await _deployStored(commander: false);
  }

  Future<void> _deployStored({required bool commander}) async {
    final sectionId = client.seat!.sectionId;
    for (final unit in client.view.units.values.toList()) {
      if (unit.sectionId == sectionId &&
          (unit.unitType == 'commander') == commander &&
          unit.private?.place == UnitPlace.stored) {
        await _send(
          Deploy(unitId: unit.unitId),
          'deploy ${modelView.ids.short(unit.unitId)}',
        );
      }
    }
  }

  /// Asks its model for orders and sends them; null while its client is
  /// not signed in.
  Future<ModelDecision?> decide() async {
    final seat = client.seat;
    if (client.status != ClientStatus.signedIn || seat == null) return null;
    final onField = client.view.units.values.any(
      (unit) =>
          unit.sectionId == seat.sectionId &&
          unit.hp > 0 &&
          unit.private?.place == UnitPlace.deployed,
    );
    final reinforced = !onField && startingUnits.isNotEmpty;
    if (reinforced) await deploy();
    final battleTime = client.battleTime!;
    final text = modelView.text(
      client.view,
      sectionId: seat.sectionId,
      team: seat.team,
      now: battleTime,
      last: List.of(_last),
    );
    final at = clock.now();
    final ModelAnswer answer;
    try {
      answer = await model.orders(
        modelView.system(seat.team),
        text,
        ModelView.answerSchema,
      );
    } on Object catch (error) {
      return ModelDecision(
        at: at,
        battleTime: battleTime,
        view: text,
        elapsed: clock.now().difference(at),
        error: error,
        reinforced: reinforced,
      );
    }
    final elapsed = clock.now().difference(at);
    _last.clear();
    final orders = <ModelOrder>[];
    for (final given in answer.orders.take(maxOrders)) {
      if (given['action'] == 'wait') continue;
      final (order, invalid) = _build(given, seat.sectionId);
      if (order == null) {
        _last.add('${_describe(given)}: not sent, $invalid');
        orders.add(ModelOrder(given: given, invalid: invalid));
        continue;
      }
      orders.add(
        ModelOrder(
          given: given,
          order: order,
          answer: await _sendMove(order, _describe(given, order)),
        ),
      );
    }
    return ModelDecision(
      at: at,
      battleTime: battleTime,
      view: text,
      elapsed: elapsed,
      answer: answer,
      orders: orders,
      reinforced: reinforced,
    );
  }

  /// Sends [order] as [_send] does; a move's answer tunes its unit's reach.
  Future<CommandAnswer?> _sendMove(Order order, String text) async {
    final answer = await _send(order, text);
    final perAp = metresPerAp;
    if (order case Move(:final unitId) when perAp != null && answer != null) {
      final reach = _reach[unitId] ?? perAp;
      _reach[unitId] = answer.accepted
          ? min(perAp, reach * 1.25)
          : answer.refusal == 'not_enough_ap'
          ? max(perAp / 64, reach / 2)
          : reach;
    }
    return answer;
  }

  /// Sends [order], described as [text] in the next view; null when the
  /// host does not answer in time.
  Future<CommandAnswer?> _send(Order order, String text) async {
    if (client.status == ClientStatus.stopped) {
      // The battle ended, or the host refused the client, mid-decision.
      _last.add('$text: not sent, the client stopped');
      return null;
    }
    try {
      final answer = await client.send(order).timeout(answerTimeout);
      _last.add(
        '$text: ${answer.accepted ? 'accepted' : 'refused ${answer.refusal}'}',
      );
      return answer;
    } on TimeoutException {
      _last.add('$text: no answer');
      return null;
    }
  }

  (Order?, String?) _build(Map<String, Object?> given, String sectionId) {
    final name = given['unit'];
    // Some models copy the unit's line: "u1 commander" for u1.
    final unit = name is String
        ? client.view.units[modelView.ids.long(name.trim().split(' ').first)]
        : null;
    if (unit == null || unit.sectionId != sectionId) {
      return (null, 'no unit $name in your section');
    }
    final named = given['target'];
    final target = named is String ? named.trim().split(' ').first : named;
    switch (given['action']) {
      case 'move':
        final x = given['x'];
        final y = given['y'];
        if (x is! num || y is! num) return (null, 'move without x and y');
        final from = unit.position;
        var (toX, toY) = (x.toDouble(), y.toDouble());
        final ap = unit.private?.ap;
        final time = client.battleTime;
        if (metresPerAp != null && from != null && ap != null && time != null) {
          final reach =
              apAt(ap, time).floor() * (_reach[unit.unitId] ?? metresPerAp!);
          final length = sqrt(pow(toX - from.x, 2) + pow(toY - from.y, 2));
          if (length > reach) {
            final share = reach / length;
            toX = from.x + (toX - from.x) * share;
            toY = from.y + (toY - from.y) * share;
          }
        }
        return (
          Move(
            unitId: unit.unitId,
            to: Position.metres(toX, toY, from?.z ?? 0),
          ),
          null,
        );
      case 'fire':
        if (target is! String) return (null, 'fire without a target');
        return (
          Fire(unitId: unit.unitId, targetId: modelView.ids.long(target)),
          null,
        );
      case 'capture':
        if (target is! String || !client.view.relics.containsKey(target)) {
          return (null, 'no relic $target');
        }
        return (Capture(unitId: unit.unitId, relicId: target), null);
      case 'reload':
        return (Reload(unitId: unit.unitId), null);
      default:
        return (null, 'unknown action ${given['action']}');
    }
  }

  static String _describe(Map<String, Object?> given, [Order? sent]) => [
    given['unit'],
    given['action'],
    if (given['x'] != null) '(${given['x']}, ${given['y']})',
    if (given['target'] != null) given['target'],
    if (sent case Move(:final to)
        when given['x'] is num &&
            (to.x - (given['x']! as num)).abs() +
                    (to.y - (given['y']! as num)).abs() >
                1)
      'cut to (${to.x.round()}, ${to.y.round()}) by its AP',
  ].join(' ');
}
