import 'package:battle_client/battle_client.dart';
import 'package:battle_protocol/battle_protocol.dart';
import 'package:test/test.dart';

import '../../helpers/model_fakes.dart';

const _now = Duration(minutes: 5);
const _rules = ModelRules(
  mapWidthM: 3000,
  mapHeightM: 2000,
  captureRadiusM: 30,
);
const _commander = 'commander-0123456789abcdef0123456789abcdef';

void main() {
  group(ShortIds, () {
    test('keeps a short id and names a long one u1, u2, both ways', () {
      final ids = ShortIds();

      expect(ids.short('unit-12'), 'unit-12');
      expect(ids.short(_commander), 'u1');
      expect(ids.short('${_commander}x'), 'u2');
      expect(ids.short(_commander), 'u1');
      expect(ids.long('u1'), _commander);
      expect(ids.long('unit-12'), 'unit-12');
    });
  });

  group(ModelView, () {
    late ModelView view;

    setUp(() => view = ModelView(rules: _rules, ids: ShortIds()));

    String text(SectionView whole, {List<String> last = const []}) => view.text(
      HeldView()..apply(whole),
      sectionId: 's-1',
      team: 'blue',
      now: _now,
      last: last,
    );

    group('system', () {
      test("names the team, the map's size and the capture rules", () {
        final system = view.system('blue');

        expect(system, contains('You are team blue'));
        expect(system, contains('3000 x 2000 m map'));
        expect(system, contains('within 30 m'));
        expect(system, contains('makes the relic yours at once'));
        expect(system, isNot(contains('minutes')));
        expect(system, contains('"waiting"'));
      });
    });

    group('text', () {
      test('says that y grows south, and names the HQs, units their team '
          'owns (decision 265)', () {
        final lines = text(
          viewOf([
            unitAt(
              'hq-blue',
              100,
              1900,
              section: null,
              type: 'hq',
              hp: 90,
              private: privateOf(),
            ),
            unitAt('hq-red', 2900, 100, section: null, team: 'red', type: 'hq'),
          ]),
        ).split('\n');

        expect(
          lines.first,
          'Battle time 5 min. The map is 3000 x 2000 m; x grows east, '
          'y grows south.',
        );
        expect(
          lines,
          contains('Your hq (id hq-blue) at (100, 1900), hp 90/100.'),
        );
        expect(
          lines,
          contains('Enemy hq (id hq-red) at (2900, 100), hp 100/100.'),
        );
        expect(lines, contains('Enemies seen: none.'));
        expect(lines, isNot(contains(startsWith('- hq-'))));
        expect(lines.where((line) => line.startsWith('Allied')), isEmpty);
      });

      test('next-devs item 4 shows a unit that moves, is busy, and has '
          'orders waiting for its AP, with short ids', () {
        final lines = text(
          viewOf([
            unitAt(
              _commander,
              10,
              20,
              type: 'commander',
              movingUntil: _now + const Duration(seconds: 40),
              private: privateOf(
                busyUntil: _now + const Duration(seconds: 6),
                waiting: [
                  WaitingOrder(
                    seq: 7,
                    order: const Fire(unitId: _commander, targetId: 'unit-9'),
                    until: _now + const Duration(seconds: 12),
                  ),
                  WaitingOrder(
                    seq: 8,
                    order: Move(
                      unitId: _commander,
                      to: Position.metres(50, 60, 0),
                    ),
                    until: _now + const Duration(seconds: 20),
                  ),
                  const WaitingOrder(
                    seq: 9,
                    order: Capture(unitId: _commander, relicId: 'relic-1'),
                    until: _now,
                  ),
                  const WaitingOrder(
                    seq: 10,
                    order: Reload(unitId: _commander),
                    until: _now,
                  ),
                  const WaitingOrder(
                    seq: 11,
                    order: Observe(unitId: _commander),
                    until: _now,
                  ),
                ],
              ),
            ),
            unitAt('stranger', 0, 0, section: 's-9'),
          ]),
        ).split('\n');

        expect(
          lines,
          contains(
            '- u1 commander at (10, 20), hp 100/100, AP 30/30, weapon rifle, '
            'rounds 10, MOVING there, arrives in 40 s, busy for 6 s, waiting: '
            'fire at unit-9 in 12 s; move to (50, 60) in 20 s; capture '
            'relic-1 in 0 s; reload in 0 s; observe in 0 s',
          ),
        );
        expect(
          lines,
          contains('Allied units (other players of your team): 1, at (0, 0).'),
        );
      });

      test('shows an enemy with the distance to the nearest own unit, and '
          'leaves out the dead', () {
        final lines = text(
          viewOf([
            unitAt('a', 0, 0, private: privateOf()),
            unitAt('b', 300, 400, private: privateOf()),
            unitAt('gone', 0, 0, hp: 0, private: privateOf()),
            unitAt('stored', 0, 0, onField: false, private: privateOf()),
            unitAt('e', 300, 0, section: 's-9', team: 'red'),
            unitAt('dead', 1, 1, section: 's-9', team: 'red', hp: 0),
          ]),
        );

        expect(lines, contains('- e soldier at (300, 0), hp 100/100, 300 m'));
        expect(lines, contains('- stored soldier at not on the field'));
        expect(lines, isNot(contains('gone')));
        expect(lines, isNot(contains('dead')));
      });

      test('shows an enemy seen while no unit of its own is on the field', () {
        final lines = text(
          viewOf([
            unitAt('stored', 0, 0, onField: false, private: privateOf()),
            unitAt('e', 300, 0, section: 's-9', team: 'red'),
          ]),
        );

        expect(
          lines,
          contains(
            '- e soldier at (300, 0), hp 100/100, no unit of yours on the '
            'field',
          ),
        );
      });

      test("Q-REL-17 shows its team's pot on a relic, filling or full, and "
          'an enemy that blocks a capture', () {
        final lines = text(
          viewOf(
            [
              unitAt('a', 1000, 1000, private: privateOf()),
              unitAt('e', 1010, 1000, section: 's-9', team: 'red'),
            ],
            relics: [
              RelicView(
                relicId: 'relic-1',
                position: Position.metres(1000, 1000, 0),
                capture: const CaptureView(ap: 25, potAp: 50),
              ),
              RelicView(
                relicId: 'relic-2',
                position: Position.metres(2000, 1000, 0),
                owner: 'red',
                capture: const CaptureView(ap: 45, potAp: 50),
              ),
              RelicView(relicId: 'relic-3', position: Position.metres(0, 0, 0)),
            ],
          ),
          last: ['a move (1, 2): accepted'],
        ).split('\n');

        const filling =
            '- relic-1 at (1000, 1000), owner none, your units within 30 m: '
            '1, enemies seen within 30 m: 1 (capture blocked), your pot '
            '25/50 AP';
        const almost =
            '- relic-2 at (2000, 1000), owner red, your units within 30 m: 0, '
            'enemies seen within 30 m: 0, your pot 45/50 AP';
        const none =
            '- relic-3 at (0, 0), owner none, your units within 30 m: 0, '
            'enemies seen within 30 m: 0';
        expect(
          lines,
          containsAll([
            filling,
            almost,
            none,
            'Your last orders and their answers:',
            '- a move (1, 2): accepted',
          ]),
        );
      });
    });
  });
}
