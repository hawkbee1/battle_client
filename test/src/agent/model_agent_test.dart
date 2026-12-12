// The tests run in fake time, where futures complete on flushes, not awaits.

import 'dart:math';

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
const _enemy = 'soldier-fedcba9876543210fedcba9876543210';

ModelAgent _agent(
  FakeAsync async,
  BattleClient client,
  OrderModel model, {
  List<String> startingUnits = const [],
}) => ModelAgent(
  client: client,
  model: model,
  rules: _rules,
  clock: FakeClock(async),
  startingUnits: startingUnits,
);

void main() {
  group(ModelAgent, () {
    test('next-devs item 4 sends the orders its model gives, maps short ids '
        'back to the host ones, and shows the answers in its next view', () {
      fakeAsync((async) {
        final (client, transport) = signedIn(
          async,
          view: viewOf(
            [
              unitAt(_commander, 0, 0, type: 'commander', private: privateOf()),
              unitAt('unit-2', 5, 0, private: privateOf()),
              unitAt(_enemy, 100, 0, section: 's-9', team: 'red'),
            ],
            relics: [
              RelicView(relicId: 'relic-1', position: Position.metres(0, 0, 0)),
            ],
          ),
        );
        final model = ScriptedModel([
          answerOf([
            {'unit': 'u1', 'action': 'fire', 'target': 'u2 soldier'},
            {'unit': 'unit-2 soldier', 'action': 'move', 'x': 10, 'y': 20.5},
            {'unit': 'unit-2', 'action': 'capture', 'target': 'relic-1'},
            {'unit': 'unit-2', 'action': 'reload'},
            {'unit': 'unit-2', 'action': 'wait'},
          ]),
          answerOf(const []),
        ], delay: const Duration(seconds: 9));
        final agent = _agent(async, client, model);

        expect(agent.team, 'blue');
        final decision = drive(async, agent.decide(), [
          transport,
        ], refuse: (order) => order is Reload ? 'full_magazine' : null)!;

        expect(transport.last.commands.map((sent) => sent.command.order), [
          const Fire(unitId: _commander, targetId: _enemy),
          Move(unitId: 'unit-2', to: Position.metres(10, 20.5, 2)),
          const Capture(unitId: 'unit-2', relicId: 'relic-1'),
          const Reload(unitId: 'unit-2'),
        ]);
        expect(decision.elapsed, const Duration(seconds: 9));
        expect(decision.error, isNull);
        expect(decision.reinforced, isFalse);
        expect(decision.orders, hasLength(4));
        expect(decision.orders.last.answer!.refusal, 'full_magazine');
        expect(decision.view, contains('- u1 commander at (0, 0)'));
        expect(decision.view, contains('- u2 soldier at (100, 0)'));
        expect(model.schemas.single, ModelView.answerSchema);
        expect(model.read.single.$1, contains('You are team blue'));

        drive(async, agent.decide(), [transport]);

        expect(
          model.read.last.$2,
          allOf(
            contains('- u1 fire u2 soldier: accepted'),
            contains('- unit-2 soldier move (10, 20.5): accepted'),
            contains('- unit-2 capture relic-1: accepted'),
            contains('- unit-2 reload: refused full_magazine'),
          ),
        );
      });
    });

    test('cuts a move longer than its unit AP pay for to that length toward '
        'its point, and says so in its next view (decision 245)', () {
      fakeAsync((async) {
        final (client, transport) = signedIn(
          async,
          view: viewOf([unitAt('unit-1', 0, 0, private: privateOf())]),
        );
        final model = ScriptedModel([
          answerOf([
            {'unit': 'unit-1', 'action': 'move', 'x': 100, 'y': 0},
          ]),
          answerOf(const []),
        ]);
        final agent = _agent(async, client, model);

        drive(async, agent.decide(), [transport]);
        drive(async, agent.decide(), [transport]);

        expect(
          transport.last.commands.single.command.order,
          Move(unitId: 'unit-1', to: Position.metres(24, 0, 2)),
        );
        expect(
          model.read.last.$2,
          contains(
            '- unit-1 move (100, 0) cut to (24, 0) by its AP: '
            'accepted',
          ),
        );
      });
    });

    test('halves a unit reach after a move refused for its AP and grows it '
        'back after an accepted one', () {
      fakeAsync((async) {
        final (client, transport) = signedIn(
          async,
          view: viewOf([unitAt('unit-1', 0, 0, private: privateOf())]),
        );
        const far = {'unit': 'unit-1', 'action': 'move', 'x': 100, 'y': 0};
        final model = ScriptedModel([
          answerOf(const [far]),
          answerOf(const [far]),
          answerOf(const [far]),
          answerOf(const [
            {'unit': 'unit-1', 'action': 'reload'},
          ]),
        ]);
        final agent = _agent(async, client, model);
        var refuse = true;
        double sentX() =>
            (transport.last.commands.last.command.order as Move).to.x;

        drive(async, agent.decide(), [
          transport,
        ], refuse: (order) => refuse ? 'not_enough_ap' : null);
        expect(sentX(), 24);
        refuse = false;
        drive(async, agent.decide(), [transport], refuse: (_) => null);
        expect(sentX(), 12);
        drive(async, agent.decide(), [transport], refuse: (_) => null);
        expect(sentX(), 15);
        drive(async, agent.decide(), [
          transport,
        ], refuse: (_) => 'full_magazine');
        expect(transport.last.commands.last.command.order, isA<Reload>());
      });
    });

    test('drops an order that names no unit of its section, no relic, no '
        'target or no place, and says why in its next view', () {
      fakeAsync((async) {
        final (client, transport) = signedIn(
          async,
          view: viewOf([
            unitAt('unit-1', 0, 0, private: privateOf()),
            unitAt('ally-1', 0, 0, section: 's-2'),
          ]),
        );
        final model = ScriptedModel([
          answerOf([
            {'unit': 'ally-1', 'action': 'reload'},
            {'unit': 7, 'action': 'reload'},
            {'unit': 'unit-1', 'action': 'move', 'x': 1},
            {'unit': 'unit-1', 'action': 'fire'},
            {'unit': 'unit-1', 'action': 'capture', 'target': 'relic-9'},
            {'unit': 'unit-1', 'action': 'dance'},
          ]),
          answerOf(const []),
        ]);
        final agent = _agent(async, client, model);

        final decision = drive(async, agent.decide(), [transport])!;
        drive(async, agent.decide(), [transport]);

        expect(transport.last.commands, isEmpty);
        expect(decision.orders.map((order) => order.invalid), [
          'no unit ally-1 in your section',
          'no unit 7 in your section',
          'move without x and y',
          'fire without a target',
          'no relic relic-9',
          'unknown action dance',
        ]);
        expect(
          model.read.last.$2,
          contains('- unit-1 move (1, null): not sent, move without x and y'),
        );
      });
    });

    test('sends at most maxOrders orders of one answer, and an order the '
        'host does not answer in time shows as "no answer"', () {
      fakeAsync((async) {
        final (client, transport) = signedIn(
          async,
          view: viewOf([unitAt('unit-1', 0, 0, private: privateOf())]),
        );
        final model = ScriptedModel([
          answerOf([
            for (var i = 0; i < 10; i++) {'unit': 'unit-1', 'action': 'reload'},
          ]),
          answerOf(const []),
        ]);
        final agent = ModelAgent(
          client: client,
          model: model,
          rules: _rules,
          clock: FakeClock(async),
          maxOrders: 2,
          answerTimeout: const Duration(seconds: 3),
        );

        final decision = drive(async, agent.decide(), [
          transport,
        ], silent: (_) => true)!;
        drive(async, agent.decide(), [transport]);

        expect(decision.orders, hasLength(2));
        expect(decision.orders.first.order, const Reload(unitId: 'unit-1'));
        expect(decision.orders.first.answer, isNull);
        expect(model.read.last.$2, contains('- unit-1 reload: no answer'));
      });
    });

    test("gives the model's error and sends nothing when it fails", () {
      fakeAsync((async) {
        final (client, transport) = signedIn(async);
        final error = Exception('ollama down');
        final agent = _agent(async, client, ScriptedModel([error]));

        final decision = drive(async, agent.decide(), [transport])!;

        expect(decision.error, same(error));
        expect(decision.answer, isNull);
        expect(decision.orders, isEmpty);
        expect(transport.last.commands, isEmpty);
      });
    });

    test('after a model error, the next view still holds the answers to '
        'the last orders sent', () {
      fakeAsync((async) {
        final (client, transport) = signedIn(
          async,
          view: viewOf([unitAt('unit-1', 0, 0, private: privateOf())]),
        );
        final model = ScriptedModel([
          answerOf([
            {'unit': 'unit-1', 'action': 'reload'},
          ]),
          Exception('ollama down'),
          answerOf(const []),
        ]);
        final agent = _agent(async, client, model);

        drive(async, agent.decide(), [transport]);
        final failed = drive(async, agent.decide(), [transport])!;
        final next = drive(async, agent.decide(), [transport])!;

        expect(failed.error, isA<Exception>());
        expect(next.error, isNull);
        expect(next.view, contains('- unit-1 reload: accepted'));
      });
    });

    test('sends nothing once its client stopped during the decision', () {
      fakeAsync((async) {
        final (client, transport) = signedIn(
          async,
          view: viewOf([unitAt('unit-1', 0, 0, private: privateOf())]),
        );
        final agent = _agent(
          async,
          client,
          ScriptedModel([
            answerOf([
              {'unit': 'unit-1', 'action': 'reload'},
            ]),
          ], delay: const Duration(seconds: 9)),
        );

        final deciding = agent.decide();
        async.elapse(const Duration(seconds: 1));
        transport.last.deliver(const Goodbye(GoodbyeReason.battleEnded));
        final decision = drive(async, deciding, [transport])!;

        expect(client.status, ClientStatus.stopped);
        expect(decision.orders.single.order, const Reload(unitId: 'unit-1'));
        expect(decision.orders.single.answer, isNull);
        expect(transport.last.commands, isEmpty);
      });
    });

    test('deploys its commander first, then buys its starting units and '
        'deploys its other stored ones, when its section has no unit on '
        'the field (decision 250)', () {
      fakeAsync((async) {
        final (client, transport) = signedIn(
          async,
          view: viewOf([
            unitAt(
              'unit-1',
              0,
              0,
              onField: false,
              private: privateOf(place: UnitPlace.stored),
            ),
            unitAt(
              _commander,
              0,
              0,
              type: 'commander',
              onField: false,
              private: privateOf(place: UnitPlace.stored),
            ),
          ]),
        );
        final agent = _agent(
          async,
          client,
          ScriptedModel([answerOf(const [])]),
          startingUnits: ['soldier', 'scout'],
        );

        final decision = drive(async, agent.decide(), [transport])!;

        expect(decision.reinforced, isTrue);
        expect(transport.last.commands.map((sent) => sent.command.order), [
          const Deploy(unitId: _commander),
          const BuyUnit(unitType: 'soldier'),
          const BuyUnit(unitType: 'scout'),
          const Deploy(unitId: 'unit-1'),
        ]);
      });
    });

    test('decides nothing while its client is not signed in', () {
      fakeAsync((async) {
        final client = BattleClient(
          battleId: 'b-1',
          transport: FakeTransport(),
          address: (_) async => Uri.parse('ws://h/v1/socket'),
          credential: () async => const Credential.apiKey('btk_x'),
          clock: FakeClock(async),
          random: Random(1),
        );
        final model = ScriptedModel(const []);
        final agent = _agent(async, client, model);

        expect(agent.team, isNull);
        expect(drive(async, agent.decide(), const []), isNull);
        expect(model.read, isEmpty);
      });
    });
  });
}
