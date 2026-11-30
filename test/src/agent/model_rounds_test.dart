// The tests run in fake time, where futures complete on flushes, not awaits.

import 'dart:async';
import 'dart:math';

import 'package:battle_client/battle_client.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

import '../../helpers/fakes.dart';
import '../../helpers/model_fakes.dart';

const _rules = ModelRules(
  mapWidthM: 1000,
  mapHeightM: 1000,
  captureRadiusM: 30,
  captureDuration: Duration(minutes: 30),
);

void main() {
  group(ModelRounds, () {
    late List<String> decided;

    /// An agent of [section] and [team] that records its decisions.
    ModelAgent agent(
      FakeAsync async,
      String section,
      String team, {
      Duration delay = Duration.zero,
    }) {
      final (client, _) = signedIn(async, section: section, team: team);
      return ModelAgent(
        client: client,
        model: _Recorder(section, decided, delay: delay),
        rules: _rules,
        clock: FakeClock(async),
      );
    }

    setUp(() => decided = []);

    test('next-devs item 4 each agent decides once a round, a team '
        'together, and the team that decides first changes every round', () {
      fakeAsync((async) {
        final rounds = ModelRounds(
          [
            agent(async, 's-red-1', 'red'),
            agent(async, 's-blue-1', 'blue'),
            agent(async, 's-red-2', 'red'),
            agent(async, 's-blue-2', 'blue'),
          ],
          clock: FakeClock(async),
          every: const Duration(seconds: 30),
        );

        final first = drive(async, rounds.play(), const []);
        drive(async, rounds.play(), const []);
        drive(async, rounds.play(), const []);

        expect(decided, [
          ...['s-blue-1', 's-blue-2', 's-red-1', 's-red-2'],
          ...['s-red-1', 's-red-2', 's-blue-1', 's-blue-2'],
          ...['s-blue-1', 's-blue-2', 's-red-1', 's-red-2'],
        ]);
        expect(rounds.rounds, 3);
        expect(first.map((d) => d.$1.team), ['blue', 'blue', 'red', 'red']);
      });
    });

    test('an agent not signed in has no turn to play', () {
      fakeAsync((async) {
        final idle = ModelAgent(
          client: BattleClient(
            battleId: 'b-1',
            transport: FakeTransport(),
            address: (_) async => Uri.parse('ws://h/v1/socket'),
            credential: () async => const Credential.apiKey('btk_x'),
            clock: FakeClock(async),
            random: Random(1),
          ),
          model: _Recorder('idle', decided),
          rules: _rules,
          clock: FakeClock(async),
        );
        final rounds = ModelRounds(
          [idle, agent(async, 's-1', 'blue')],
          clock: FakeClock(async),
          every: Duration.zero,
        );

        expect(rounds.order.first, same(idle));
        expect(drive(async, rounds.play(), const []), hasLength(1));
        expect(decided, ['s-1']);
      });
    });

    test('runs a round at least every [every] until the time given, and '
        'stops after the decision under way', () {
      fakeAsync((async) {
        final clock = FakeClock(async);
        final rounds = ModelRounds(
          [agent(async, 's-1', 'blue'), agent(async, 's-2', 'red')],
          clock: clock,
          every: const Duration(seconds: 30),
        );
        final heard = <int>[];

        unawaited(
          rounds.run(
            clock.now().add(const Duration(seconds: 70)),
            onRound: (decisions) => heard.add(decisions.length),
          ),
        );
        async.elapse(const Duration(minutes: 5));

        expect(rounds.rounds, 3);
        expect(heard, [2, 2, 2]);

        final stopping = ModelRounds(
          [
            agent(async, 's-3', 'blue', delay: const Duration(seconds: 9)),
            agent(async, 's-4', 'red'),
          ],
          clock: clock,
          every: const Duration(seconds: 30),
        );
        unawaited(stopping.run(clock.now().add(const Duration(hours: 1))));
        async.flushMicrotasks();
        stopping.stop();
        async.elapse(const Duration(minutes: 5));

        expect(stopping.rounds, 1);
        expect(decided.where((s) => s == 's-4'), isEmpty);
      });
    });
  });
}

/// A model that records which section decided, and gives no order.
final class _Recorder implements OrderModel {
  new(this.section, this.decided, {this.delay = Duration.zero});

  final String section;
  final List<String> decided;
  final Duration delay;

  @override
  String get name => 'recorder';

  @override
  Future<ModelAnswer> orders(
    String system,
    String view,
    Map<String, Object?> schema,
  ) async {
    decided.add(section);
    await Future<void>.delayed(delay);
    return const ModelAnswer(raw: '{"orders": []}', orders: []);
  }

  @override
  void close() {}
}
