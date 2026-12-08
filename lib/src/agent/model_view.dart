import 'dart:math';

import 'package:battle_client/src/held_view.dart';
import 'package:battle_protocol/battle_protocol.dart';

/// {@template short_ids}
/// Short names for long ids, both ways: models copy a 41-character
/// commander id wrong (night trials of 2026-11-29). An id of at most
/// [maxLength] characters keeps its name; a longer one becomes `u1`, `u2`…
/// {@endtemplate}
final class ShortIds {
  /// {@macro short_ids}
  new({this.maxLength = 12});

  /// The longest id kept as it is.
  final int maxLength;

  final _short = <String, String>{};
  final _long = <String, String>{};

  /// The name [id] has in a model's view.
  String short(String id) {
    if (id.length <= maxLength) return id;
    return _short.putIfAbsent(id, () {
      final short = 'u${_short.length + 1}';
      _long[short] = id;
      return short;
    });
  }

  /// The id a model's [name] stands for.
  String long(String name) => _long[name] ?? name;
}

/// {@template model_rules}
/// What a model needs to know of its battle that the section's view does
/// not hold: the map's size and the capture rules (`battle.yaml`
/// `capture`, RELIC-09).
/// {@endtemplate}
final class ModelRules {
  /// {@macro model_rules}
  const new({
    required this.mapWidthM,
    required this.mapHeightM,
    required this.captureRadiusM,
    required this.captureDuration,
  });

  /// The map's width, west to east, in metres.
  final double mapWidthM;

  /// The map's height, north to south, in metres.
  final double mapHeightM;

  /// The capture radius (RELIC-09).
  final double captureRadiusM;

  /// How long a capture lasts once its pot is full (RELIC-09).
  final Duration captureDuration;
}

/// {@template model_view}
/// What a model reads of its section's view, as text: version 3 of the
/// night trials' view, which adds each unit's waiting orders and its
/// team's capture pots (next-devs item 4), and says that y grows south.
/// {@endtemplate}
final class ModelView {
  /// {@macro model_view}
  const new({required this.rules, required this.ids});

  /// The battle's rules.
  final ModelRules rules;

  /// The short names of its ids.
  final ShortIds ids;

  /// The shape of a model's answer: at most one order per unit, each an
  /// action the instructions name.
  static const Map<String, Object?> answerSchema = {
    'type': 'object',
    'properties': {
      'orders': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'unit': {'type': 'string'},
            'action': {
              'type': 'string',
              'enum': ['move', 'fire', 'capture', 'reload', 'wait'],
            },
            'x': {'type': 'number'},
            'y': {'type': 'number'},
            'target': {'type': 'string'},
          },
          'required': ['unit', 'action'],
        },
      },
    },
    'required': ['orders'],
  };

  /// The instructions for team [team].
  String system(String team) {
    final radius = rules.captureRadiusM.round();
    return '''
You command one section in Battle Team, a real-time battle between two teams on a ${_size()} map. You are team $team; other players may command more sections of your team.
Goal: capture the relics and destroy enemy units. A unit spends AP to move (about 1 AP a metre on foot) and to fire; AP come back every second. An order that costs more AP than the unit has is refused, a move as well: a move longer than the unit's AP is refused, and the unit stays. So send a unit at most as far as its AP pay for, toward where it should go, for example a relic, and send it on once its AP have come back.
Answer with JSON only: {"orders": [...]}, at most one order per unit. Each order is one of:
- {"unit": "<your unit id>", "action": "move", "x": <metres>, "y": <metres>}
- {"unit": "<your unit id>", "action": "fire", "target": "<enemy unit id>"}
- {"unit": "<your unit id>", "action": "capture", "target": "<relic id>"} (the unit must stand at the relic)
- {"unit": "<your unit id>", "action": "reload"}
- {"unit": "<your unit id>", "action": "wait"}
A moving unit is shown at its destination, for you and for the enemy, until it arrives.
An accepted shot may wait for the unit's weapon (rate of fire, reload), never for AP: the view lists it under "waiting" with when it runs. Don't send it again; send "wait" for that unit, or another order.
Capturing a relic: a unit within $radius m of it adds AP to your team's pot with each capture order. Once the pot is full, the relic is yours after ${_duration(rules.captureDuration)} with no enemy within $radius m. An enemy within $radius m blocks the capture and empties the pot: clear the enemies near a relic first, or pick another relic. The view shows your team's pot on each relic: while no enemy is near, give a capture order with every unit at the relic until the pot is full, then hold the relic until it is yours.
Use only ids from the view. Read the answers to your last orders: a refused order says why.''';
  }

  /// The view of [view] for the section [sectionId] of [team] at the
  /// battle time [now], ending with the answers to its [last] orders.
  String text(
    HeldView view, {
    required String sectionId,
    required String team,
    required Duration now,
    List<String> last = const [],
  }) {
    final radius = rules.captureRadiusM;
    final mine = [
      for (final unit in view.units.values)
        if (unit.sectionId == sectionId && unit.hp > 0) unit,
    ];
    final allies = [
      for (final unit in view.units.values)
        if (unit.team == team &&
            unit.sectionId != sectionId &&
            unit.hp > 0 &&
            unit.position != null)
          unit,
    ];
    final enemies = [
      for (final unit in view.units.values)
        if (unit.team != team && unit.hp > 0 && unit.position != null) unit,
    ];
    int within(List<UnitView> units, Position relic) => units
        .where(
          (u) => u.position != null && _distance(u.position!, relic) <= radius,
        )
        .length;
    String nearest(UnitView enemy) {
      final distances = [
        for (final unit in mine)
          if (unit.position case final at?) _distance(at, enemy.position!),
      ];
      return distances.isEmpty
          ? 'no unit of yours on the field'
          : '${distances.reduce(min).round()} m from your nearest unit';
    }

    final metres = '${radius.round()} m';
    String relicLine(RelicView relic) {
      final foes = within(enemies, relic.position);
      final blocked = foes > 0 ? ' (capture blocked)' : '';
      return '- ${relic.relicId} at ${_at(relic.position)}, owner '
          '${relic.owner ?? 'none'}, your units within $metres: '
          '${within(mine, relic.position)}, enemies seen within $metres: '
          '$foes$blocked${_pot(relic.capture, now)}';
    }

    String enemyLine(UnitView enemy) =>
        '- ${ids.short(enemy.unitId)} ${enemy.unitType} at '
        '${_at(enemy.position)}, hp ${enemy.hp.round()}/'
        '${enemy.maxHp.round()}, ${nearest(enemy)}';
    String hqLine(HqView hq) =>
        '${hq.team == team ? 'Your' : 'Enemy'} HQ (id hq-${hq.team}) at '
        '${_at(hq.position)}, hp ${hq.hp.round()}/${hq.maxHp.round()}.';
    final allyPlaces = {for (final unit in allies) _at(unit.position)};
    final alliesLine =
        'Allied units (other players of your team): ${allies.length}, at '
        '${allyPlaces.take(8).join(', ')}.';
    final mapLine =
        'Battle time ${now.inMinutes} min. The map is ${_size()}; '
        'x grows east, y grows south.';
    final lines = <String>[
      mapLine,
      'You are team $team.',
      for (final hq in view.hqs.values) hqLine(hq),
      'Your units:',
      for (final unit in mine) '- ${_own(unit, now)}',
      if (allies.isNotEmpty) alliesLine,
      if (enemies.isEmpty) 'Enemies seen: none.' else 'Enemies seen:',
      for (final enemy in enemies.take(15)) enemyLine(enemy),
      'Relics (capture them to win):',
      for (final relic in view.relics.values) relicLine(relic),
      if (last.isNotEmpty) 'Your last orders and their answers:',
      for (final line in last) '- $line',
    ];
    return lines.join('\n');
  }

  String _own(UnitView unit, Duration now) {
    final private = unit.private;
    final waiting = [
      for (final order in private?.waiting ?? const <WaitingOrder>[])
        '${_order(order.order)} in ${_after(order.until, now) ?? 0} s',
    ];
    final unitLine =
        '${ids.short(unit.unitId)} ${unit.unitType} at ${_at(unit.position)}, '
        'hp ${unit.hp.round()}/${unit.maxHp.round()}';
    final parts = [
      unitLine,
      if (private != null)
        'AP ${_ap(private.ap, now)}/${private.ap.max.round()}',
      'weapon ${unit.weapon ?? 'none'}',
      if (private != null) 'rounds ${private.rounds}',
      if (_after(private == null ? null : unit.movingUntil, now) case final s?)
        'MOVING there, arrives in $s s',
      if (_after(private?.busyUntil, now) case final s?) 'busy for $s s',
      if (waiting.isNotEmpty) 'waiting: ${waiting.join('; ')}',
    ];
    return parts.join(', ');
  }

  /// [order] as a model would have written it.
  String _order(UnitOrder order) => switch (order) {
    Move(:final to) => 'move to ${_at(to)}',
    Fire(:final targetId) => 'fire at ${ids.short(targetId)}',
    Capture(:final relicId) => 'capture $relicId',
    Reload() => 'reload',
    Observe() => 'observe',
    _ => 'another order',
  };

  String _pot(CaptureView? capture, Duration now) => switch (capture) {
    null => '',
    CaptureView(:final capturedAt?) =>
      ', your pot is full: the relic is yours in '
          '${_after(capturedAt, now) ?? 0} s',
    CaptureView(:final ap, :final potAp) =>
      ', your pot ${ap.round()}/${potAp.round()} AP',
  };

  String _size() =>
      '${rules.mapWidthM.round()} x ${rules.mapHeightM.round()} m';

  static int? _after(Duration? until, Duration now) =>
      until == null || until <= now ? null : (until - now).inSeconds;

  static int _ap(ApView ap, Duration now) => apAt(ap, now).floor();

  static String _at(Position? p) =>
      p == null ? 'not on the field' : '(${p.x.round()}, ${p.y.round()})';

  static double _distance(Position a, Position b) =>
      sqrt(pow(a.x - b.x, 2) + pow(a.y - b.y, 2));
}

String _duration(Duration duration) => duration.inSeconds % 60 == 0
    ? '${duration.inMinutes} minutes'
    : '${duration.inSeconds} s';
