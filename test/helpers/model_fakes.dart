import 'dart:async';
import 'dart:math';

import 'package:battle_client/battle_client.dart';
import 'package:battle_protocol/battle_protocol.dart';
import 'package:fake_async/fake_async.dart';

import 'fakes.dart';

/// A model that answers each view with the next of its [answers], after
/// [delay]; it records the views it read.
final class ScriptedModel implements OrderModel {
  /// A model named [name].
  new(this.answers, {this.name = 'scripted', this.delay = Duration.zero});

  /// What it answers, in order; an [Exception] is thrown instead.
  final List<Object> answers;

  /// How long it takes.
  final Duration delay;

  @override
  final String name;

  /// The instructions and views it read, in order.
  final read = <(String, String)>[];

  /// The answer shapes it was asked for, in order.
  final schemas = <Map<String, Object?>>[];

  /// Whether it was closed.
  bool closed = false;

  @override
  Future<ModelAnswer> orders(
    String system,
    String view,
    Map<String, Object?> schema,
  ) async {
    read.add((system, view));
    schemas.add(schema);
    await Future<void>.delayed(delay);
    final answer = answers.removeAt(0);
    if (answer is Exception) throw answer;
    return answer as ModelAnswer;
  }

  @override
  void close() => closed = true;
}

/// An answer giving [orders].
ModelAnswer answerOf(List<Map<String, Object?>> orders) =>
    ModelAnswer(raw: '$orders', orders: orders);

/// A private state on the field with full AP.
UnitPrivate privateOf({
  UnitPlace place = UnitPlace.deployed,
  List<WaitingOrder> waiting = const [],
  Duration? busyUntil,
}) => UnitPrivate(
  sightRangeM: 60,
  place: place,
  ap: const ApView(value: 30, at: Duration.zero, perHour: 3600, max: 30),
  morale: 1,
  rounds: 10,
  xpEarned: 0,
  xpUnspent: 0,
  waiting: waiting,
  busyUntil: busyUntil,
);

/// A unit of [section] and [team] at ([x], [y]); its own with [private]. A
/// null [section] makes it a unit its team owns, the HQ (decision 265).
UnitView unitAt(
  String id,
  double x,
  double y, {
  String? section = 's-1',
  String team = 'blue',
  String type = 'soldier',
  UnitPrivate? private,
  bool onField = true,
  double hp = 100,
  Duration? movingUntil,
}) => UnitView(
  unitId: id,
  unitType: type,
  sectionId: section,
  team: team,
  hp: hp,
  maxHp: 100,
  position: onField ? Position.metres(x, y, 2) : null,
  movingUntil: movingUntil,
  weapon: 'rifle',
  private: private,
);

/// The whole view of a section at [at].
SectionView viewOf(
  List<UnitView> units, {
  List<RelicView> relics = const [],
  Duration at = const Duration(minutes: 5),
}) => SectionView(
  at: at,
  weather: 'clear',
  section: const SectionPrivate(money: 1000, xp: 0),
  units: units,
  relics: relics,
  world: const [],
);

/// A signed-in client of section [section] of [team], on its own fake
/// host; [view] is its first whole view.
(BattleClient, FakeTransport) signedIn(
  FakeAsync async, {
  String section = 's-1',
  String team = 'blue',
  SectionView? view,
}) {
  final transport = FakeTransport();
  final client = BattleClient(
    battleId: 'b-1',
    transport: transport,
    address: (_) async => Uri.parse('ws://h/v1/socket'),
    credential: () async => const Credential.apiKey('btk_x'),
    clock: FakeClock(async),
    random: Random(1),
  )..start();
  async.flushMicrotasks();
  transport.last
    ..deliver(
      SignInAccepted(
        accountId: 'a-$section',
        sectionId: section,
        team: team,
        battleTime: const Duration(minutes: 5),
      ),
    )
    ..deliver(view ?? viewOf(const []));
  async.flushMicrotasks();
  return (client, transport);
}

/// Answers every command [transports] got and has not answered, until
/// [future] completes: accepted, or refused with what [refuse] gives;
/// [silent] commands get no answer.
T drive<T>(
  FakeAsync async,
  Future<T> future,
  List<FakeTransport> transports, {
  String? Function(Order order)? refuse,
  bool Function(Order order)? silent,
}) {
  T? result;
  var done = false;
  unawaited(
    future.then((value) {
      result = value;
      done = true;
    }),
  );
  final answered = <SendCommand>{};
  var seq = 100;
  for (var turn = 0; turn < 1000 && !done; turn++) {
    async.flushMicrotasks();
    for (final transport in transports) {
      for (final sent in transport.last.commands) {
        if (!answered.add(sent)) continue;
        final order = sent.command.order;
        if (silent?.call(order) ?? false) continue;
        final reason = refuse?.call(order);
        transport.last.deliver(
          reason == null
              ? CommandAccepted(requestId: sent.requestId, seq: seq++)
              : CommandRefused(requestId: sent.requestId, reason: reason),
        );
      }
    }
    async.elapse(const Duration(seconds: 1));
  }
  if (!done) throw StateError('it did not complete');
  return result as T;
}
