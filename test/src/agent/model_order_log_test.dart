// The tests run in fake time, where futures complete on flushes, not awaits.

import 'dart:async';

import 'package:battle_client/battle_client.dart';
import 'package:battle_protocol/battle_protocol.dart';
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
const _commander = 'commander-0123456789abcdef0123456789abcdef';

Burst _burst(String attacker, {int hits = 1}) => Burst(
  attackerId: attacker,
  sectionId: 's-1',
  weapon: 'rifle',
  shots: 1,
  hits: hits,
  impacts: [
    if (hits > 0)
      const Impact(
        targetId: 'enemy-1',
        targetType: 'soldier',
        damage: 12.4,
        friendly: false,
        result: ImpactResult.damaged,
      ),
  ],
);

void main() {
  group(ModelOrderLog, () {
    late FakeAsync async;
    late FakeTransport transport;
    late ModelAgent agent;
    late ModelOrderLog log;
    late List<ModelOrderRow> rows;

    /// Runs [body] with an agent whose model answers [orders] once.
    void withAgent(List<Map<String, Object?>> orders, void Function() body) =>
        fakeAsync((fake) {
          async = fake;
          final (client, host) = signedIn(
            async,
            view: viewOf([
              unitAt(_commander, 0, 0, type: 'commander', private: privateOf()),
              unitAt('unit-1', 5, 0, private: privateOf()),
              unitAt('enemy-1', 100, 0, section: 's-9', team: 'red'),
            ]),
          );
          transport = host;
          agent = ModelAgent(
            client: client,
            model: ScriptedModel([
              ModelAnswer(
                raw: '$orders',
                orders: orders,
                loadMs: 2000,
                promptTokens: 900,
                answerTokens: 60,
              ),
            ], name: 'gemma4:12b'),
            rules: _rules,
            clock: FakeClock(async),
          );
          rows = [];
          log = ModelOrderLog(agent, rows.add);
          final subscription = log.start();
          body();
          unawaited(subscription.cancel());
        });

    void deliver(TickUpdate update) {
      transport.last.deliver(update);
      async.flushMicrotasks();
    }

    Map<String, String> results() => {
      for (final row in rows) '${row.unit} ${row.action}': row.result,
    };

    test('next-devs item 4 logs each order with its result, the host ids, '
        'the model and its time', () {
      withAgent(
        [
          {'unit': 'u1', 'action': 'fire', 'target': 'enemy-1'},
          {'unit': 'unit-1', 'action': 'move', 'x': 1, 'y': 2},
          {'unit': 'unit-1', 'action': 'capture', 'target': 'relic-9'},
          {'unit': 'unit-1', 'action': 'reload'},
          {'unit': 'nobody', 'action': 'reload'},
        ],
        () {
          final decision = drive(async, agent.decide(), [
            transport,
          ], refuse: (order) => order is Move ? 'no_path' : null)!;
          // The shot shows before the decision is logged.
          deliver(
            TickUpdate(
              at: decision.battleTime + const Duration(seconds: 1),
              bursts: [_burst(_commander)],
            ),
          );
          log.record(decision);

          expect(results(), {
            'unit-1 move': 'refused no_path',
            'unit-1 capture': 'not sent: no relic relic-9',
            'unit-1 reload': 'accepted',
            'nobody reload': 'not sent: no unit nobody in your section',
            '$_commander fire': 'hit 1/1: enemy-1 -12 hp (damaged)',
          });
          final shot = rows.last;
          expect(shot.order, {
            'unit': _commander,
            'action': 'fire',
            'target': 'enemy-1',
          });
          expect(shot.unitType, 'commander');
          expect(shot.toJson(), {
            'datetime': decision.at.toIso8601String(),
            'section': 's-1',
            'unit': _commander,
            'action': 'fire',
            'result': 'hit 1/1: enemy-1 -12 hp (damaged)',
            'model': 'gemma4:12b',
            'time_spent_ms': 0,
            'order': shot.order,
            'battle_time_s': decision.battleTime.inMilliseconds / 1000,
            'unit_type': 'commander',
            'load_ms': 2000,
            'prompt_tokens': 900,
            'answer_tokens': 60,
          });
          expect(rows.first.unitType, 'soldier');
          expect(rows.last.unitType, 'commander');
        },
      );
    });

    test("COMBAT-06 a shot beyond the unit's AP is logged refused at once", () {
      withAgent(
        [
          {'unit': 'u1', 'action': 'fire', 'target': 'enemy-1'},
        ],
        () {
          final decision = drive(async, agent.decide(), [
            transport,
          ], refuse: (order) => order is Fire ? 'not_enough_ap' : null)!;
          log.record(decision);

          expect(results(), {'$_commander fire': 'refused not_enough_ap'});
        },
      );
    });

    test('Q-CBT-41 a shot that waits for its weapon gets the outcome of its '
        'unit first shot after its wait, or the refusal at the end of its '
        'wait', () {
      withAgent(
        [
          {'unit': 'u1', 'action': 'fire', 'target': 'enemy-1'},
          {'unit': 'unit-1', 'action': 'fire', 'target': 'enemy-1'},
        ],
        () {
          final decision = drive(async, agent.decide(), [transport])!;
          final [first, second] = [
            for (final order in decision.orders) order.answer!.seq!,
          ];
          final start = decision.battleTime;
          log.record(decision);
          deliver(
            TickUpdate(
              at: start,
              events: [
                OrderDelayed(
                  seq: first,
                  until: start + const Duration(minutes: 1),
                ),
                OrderDelayed(
                  seq: second,
                  until: start + const Duration(minutes: 2),
                ),
              ],
            ),
          );
          deliver(
            TickUpdate(
              at: start + const Duration(seconds: 30),
              bursts: [_burst(_commander), _burst('unit-1')],
            ),
          );

          expect(rows, isEmpty);

          deliver(
            TickUpdate(
              at: start + const Duration(minutes: 1),
              bursts: [_burst(_commander, hits: 0)],
            ),
          );
          deliver(
            TickUpdate(
              at: start + const Duration(minutes: 2),
              events: [OrderRefused(seq: second, reason: 'not_seen')],
            ),
          );

          expect(results(), {
            '$_commander fire': 'waited 60 s, missed',
            'unit-1 fire': 'waited 120 s, refused not_seen',
          });
        },
      );
    });

    test('a shot whose outcome the section does not see, and one it never '
        'sees, are logged; shots seen long before are forgotten', () {
      withAgent(
        [
          {'unit': 'u1', 'action': 'fire', 'target': 'enemy-1'},
          {'unit': 'unit-1', 'action': 'fire', 'target': 'enemy-1'},
        ],
        () {
          final decision = drive(async, agent.decide(), [transport])!;
          final start = decision.battleTime;
          deliver(TickUpdate(at: start, bursts: [_burst('unit-1')]));
          deliver(
            TickUpdate(
              at: start + const Duration(minutes: 11),
              fired: const [
                Fired(
                  attackerId: _commander,
                  sectionId: 's-1',
                  weapon: 'rifle',
                  shots: 1,
                ),
              ],
            ),
          );
          log.record(decision);
          deliver(const TickUpdate(at: Duration(hours: 1)));
          log.close();

          expect(results(), {
            '$_commander fire': 'fired, outcome not seen',
            'unit-1 fire': 'accepted, outcome not seen',
          });
        },
      );
    });

    test('an order the host does not answer in time is logged as such', () {
      withAgent(
        [
          {'unit': 'unit-1', 'action': 'reload'},
        ],
        () {
          final decision = drive(async, agent.decide(), [
            transport,
          ], silent: (_) => true)!;
          log.record(decision);

          expect(results(), {'unit-1 reload': 'no answer'});
          expect(rows.single.order, {'unit': 'unit-1', 'action': 'reload'});
        },
      );
    });

    test('a wait or a refusal heard before the decision is logged still '
        'reaches its shot', () {
      withAgent(
        [
          {'unit': 'u1', 'action': 'fire', 'target': 'enemy-1'},
          {'unit': 'unit-1', 'action': 'fire', 'target': 'enemy-1'},
        ],
        () {
          final decision = drive(async, agent.decide(), [transport])!;
          final [first, second] = [
            for (final order in decision.orders) order.answer!.seq!,
          ];
          final start = decision.battleTime;
          deliver(
            TickUpdate(
              at: start,
              events: [
                OrderDelayed(
                  seq: first,
                  until: start + const Duration(seconds: 20),
                ),
                OrderRefused(seq: second, reason: 'out_of_range'),
              ],
            ),
          );
          deliver(
            TickUpdate(
              at: start + const Duration(seconds: 20),
              bursts: [_burst(_commander)],
            ),
          );
          log.record(decision);

          expect(results(), {
            '$_commander fire':
                'waited 20 s, hit 1/1: enemy-1 -12 hp (damaged)',
            'unit-1 fire': 'refused out_of_range',
          });
        },
      );
    });

    test('two shots of one unit take its next shots in order, and its '
        'shots from before the decision are not theirs', () {
      withAgent(
        [
          {'unit': 'unit-1', 'action': 'fire', 'target': 'enemy-1'},
          {'unit': 'unit-1', 'action': 'fire', 'target': 'enemy-1'},
        ],
        () {
          final decision = drive(async, agent.decide(), [transport])!;
          final start = decision.battleTime;
          deliver(
            TickUpdate(
              at: start - const Duration(seconds: 5),
              bursts: [_burst('unit-1')],
            ),
          );
          log.record(decision);
          deliver(
            TickUpdate(
              at: start + const Duration(seconds: 1),
              bursts: [_burst('unit-1', hits: 0)],
            ),
          );
          deliver(
            TickUpdate(
              at: start + const Duration(seconds: 2),
              bursts: [_burst('unit-1')],
            ),
          );

          expect(rows.map((row) => row.result), [
            'missed',
            'hit 1/1: enemy-1 -12 hp (damaged)',
          ]);
        },
      );
    });

    test('hears nothing but tick updates, and stops hearing once closed', () {
      withAgent(
        [
          {'unit': 'unit-1', 'action': 'fire', 'target': 'enemy-1'},
        ],
        () {
          final decision = drive(async, agent.decide(), [transport])!;
          log.record(decision);
          transport.last.deliver(const Goodbye(GoodbyeReason.battleEnded));
          async.flushMicrotasks();

          expect(rows, isEmpty);

          log.close();

          expect(rows.single.result, 'accepted, outcome not seen');
        },
      );
    });
  });
}
