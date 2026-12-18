import 'dart:io';

import 'package:battle_client/battle_client.dart';
import 'package:battle_protocol/battle_protocol.dart';
import 'package:battle_rules/battle_rules.dart' show UnitsData;
import 'package:test/test.dart';

import '../helpers/streams.dart';

const _ap = ApView(value: 10, at: Duration(hours: 1), perHour: 4, max: 30);

UnitView _unit(
  String id, {
  String? section = 's-2',
  String team = 'team-2',
  String type = 'soldier',
  double hp = 100,
  Position? position = const Position(100, 200, 0),
  Duration? movingUntil,
  UnitPrivate? private,
}) => UnitView(
  unitId: id,
  unitType: type,
  sectionId: section,
  team: team,
  hp: hp,
  maxHp: 100,
  position: position,
  movingUntil: movingUntil,
  weapon: 'rifle',
  private: private,
);

/// The HQ of [team]: a unit its team owns (decision 265).
UnitView _hq(
  String team, {
  String? id,
  Duration? movingUntil,
  UnitPrivate? private,
}) => _unit(
  id ?? 'hq-$team',
  section: null,
  team: team,
  type: 'hq',
  movingUntil: movingUntil,
  private: private,
);

const _private = UnitPrivate(
  sightRangeM: 60,
  place: UnitPlace.deployed,
  ap: _ap,
  morale: 1,
  rounds: 10,
  xpEarned: 0,
  xpUnspent: 0,
);

const _section = SectionPrivate(money: 100, xp: 0);

Impact _impact(String target, double damage) => Impact(
  targetId: target,
  targetType: 'soldier',
  damage: damage,
  friendly: false,
  result: ImpactResult.damaged,
);

TickUpdate _tick({
  Duration at = const Duration(hours: 2),
  String? weather,
  List<UnitPosition> moved = const [],
  List<UnitView> appeared = const [],
  List<String> gone = const [],
  List<BattleEvent> events = const [],
  List<Burst> bursts = const [],
  List<UnseenHit> unseenHits = const [],
  List<Fired> fired = const [],
  List<UnitView> ownUnits = const [],
  SectionPrivate? section,
  List<RelicView> relics = const [],
}) => TickUpdate(
  at: at,
  weather: weather,
  moved: moved,
  appeared: appeared,
  gone: gone,
  events: events,
  bursts: bursts,
  unseenHits: unseenHits,
  fired: fired,
  ownUnits: ownUnits,
  section: section,
  relics: relics,
);

SectionView _whole({
  List<UnitView>? units,
  List<BattleEvent> world = const [],
  HoldView? hold,
}) => SectionView(
  weather: 'clear',
  at: const Duration(hours: 1),
  section: _section,
  units: units ?? [_unit('own', section: 's-1', private: _private)],
  relics: const [RelicView(relicId: 'r-1', position: Position(5, 5, 0))],
  hold: hold,
  world: world,
);

const _wall = [Cell(1, 2)];

void main() {
  group(HeldView, () {
    group('fed a recorded stream of the host', () {
      for (final name in recordedStreams) {
        test('MAP-08 stack decision 3 $name ends equal to the host view of '
            'that section', () {
          final messages = readStream(name);
          final view = HeldView();
          messages.forEach(view.apply);
          final host = hostViewOf(name);

          expect(messages.first, isA<SectionView>());
          expect(view.isWhole, isTrue);
          expect(view.units, equals({for (final u in host.units) u.unitId: u}));
          expect(view.relics.values, orderedEquals(host.relics));
          expect(view.section, equals(host.section));
          expect(view.weather, equals(host.weather));
          expect(view.hold, equals(host.hold));
          expect(view.world, orderedEquals(host.world));
        });

        test('ECO-04 UNIT-44 M7.7 $name holds the roster the host sent after '
            'its whole view: prices, no commander, no test unit', () {
          final messages = readStream(name);
          final view = HeldView();
          messages.forEach(view.apply);

          expect(messages[1], isA<Roster>());
          final types = view.roster!.units.map((unit) => unit.unitType);
          expect(types, contains('soldier'));
          expect(types, isNot(contains('commander')));
          expect(types, isNot(contains('test_unit')));
          expect(
            view.roster!.weapons.map((weapon) => weapon.weapon),
            contains('rifle'),
          );
        });
      }
    });

    test('holds nothing before a whole view', () {
      final view = HeldView();

      expect(view.isWhole, isFalse);
      expect(view.at, isNull);
      expect(view.units, isEmpty);
      expect(view.weather, isNull);
      expect(() => view.asSectionView, throwsStateError);
    });

    test('MAP-08 a whole view replaces everything', () {
      final view = HeldView()
        ..apply(
          _whole(
            units: [_unit('old')],
            world: const [
              CraterDug(at: Position(1, 1, 1), radiusM: 2, depthM: 1),
            ],
          ),
        )
        ..apply(_whole());

      expect(view.units.keys, equals(['own']));
      expect(view.world, isEmpty);
      expect(view.asSectionView, equals(_whole()));
    });

    test('MAP-31 the weather is the whole view value, an update changes it '
        'only when it carries one', () {
      final view = HeldView()..apply(_whole());
      expect(view.weather, 'clear');

      view.apply(_tick());
      expect(view.weather, 'clear');

      view.apply(_tick(weather: 'fog'));
      expect(view.weather, 'fog');
      expect(view.asSectionView.weather, 'fog');

      view.apply(_whole());
      expect(view.weather, 'clear');
    });

    test('MAP-08 the world version changes with the delta layer and only '
        'then', () {
      final view = HeldView()..apply(_whole());
      final start = view.worldVersion;

      view.apply(_tick());
      expect(view.worldVersion, start);

      view.apply(
        _tick(
          events: const [
            CraterDug(at: Position(1, 1, 1), radiusM: 2, depthM: 1),
          ],
        ),
      );
      final dug = view.worldVersion;
      expect(dug, isNot(start));

      view.apply(_whole());
      expect(view.worldVersion, isNot(dug));
    });

    test('messages other than views change nothing', () {
      final view = HeldView()..apply(_whole());
      final before = view.asSectionView;

      <HostMessage>[
        const SignInAccepted(
          accountId: 'a-1',
          sectionId: 's-1',
          team: 'team-1',
          battleTime: Duration.zero,
        ),
        const SignInRefused(SignInRefusal.noSection),
        const CommandAccepted(requestId: 1, seq: 2),
        const CommandRefused(requestId: 1, reason: 'no_ap'),
        const RelicAlert(at: Duration.zero, relicId: 'r-1', team: 'team-2'),
        const Goodbye(GoodbyeReason.idle),
      ].forEach(view.apply);

      expect(view.asSectionView, equals(before));
    });

    test('ECO-04 COMBAT-27 M7.7 the roster comes after the whole view and '
        'is replaced by the next one; updates and views leave it', () {
      const first = Roster(
        units: [
          RosterUnit(unitType: 'soldier', category: 'soldier', price: 100),
        ],
        weapons: [RosterWeapon(weapon: 'rifle', price: 100)],
      );
      const second = Roster(units: [], weapons: []);
      final view = HeldView();

      expect(view.roster, isNull);
      view
        ..apply(_whole())
        ..apply(first);
      expect(view.roster, equals(first));

      view
        ..apply(_tick())
        ..apply(_whole());
      expect(view.roster, equals(first));

      view.apply(second);
      expect(view.roster, equals(second));
    });

    test('HQ-05 HQ-07 the manager comes with the notice after the roster, '
        'each ManagerChanged replaces it and the views leave it', () {
      final view = HeldView();

      expect(view.manager, isNull);
      view
        ..apply(_whole())
        ..apply(const ManagerNotice(accountId: 'a-1'));
      expect(view.manager, 'a-1');

      view
        ..apply(_tick())
        ..apply(_whole());
      expect(view.manager, 'a-1');

      view.apply(
        _tick(
          events: const [ManagerChanged(team: 'team-1', accountId: 'a-2')],
        ),
      );
      expect(view.manager, 'a-2');

      view.apply(const ManagerNotice());
      expect(view.manager, isNull);
    });

    test('decision 236 moves, units in and out of sight, and relics', () {
      final view = HeldView()
        ..apply(_whole(units: [_unit('a'), _unit('b')]))
        ..apply(
          _tick(
            moved: const [
              UnitPosition('a', Position(7, 8, 9)),
              UnitPosition('unknown', Position(1, 1, 1)),
            ],
            appeared: [_unit('c')],
            gone: const ['b'],
            relics: const [
              RelicView(
                relicId: 'r-1',
                position: Position(6, 6, 0),
                owner: 'team-2',
              ),
            ],
            section: _section,
          ),
        );

      expect(view.at, equals(const Duration(hours: 2)));
      expect(view.units['a']!.position, equals(const Position(7, 8, 9)));
      expect(view.units.keys, unorderedEquals(['a', 'c']));
      expect(view.relics['r-1']!.owner, equals('team-2'));
    });

    test('decision 236 a move seen keeps the time it arrives, and a move '
        'with none ends it', () {
      final view = HeldView()
        ..apply(_whole(units: [_unit('a')]))
        ..apply(
          _tick(
            moved: const [
              UnitPosition(
                'a',
                Position(7, 8, 9),
                movingUntil: Duration(hours: 2, seconds: 30),
              ),
            ],
          ),
        );
      expect(
        view.units['a']!.movingUntil,
        const Duration(hours: 2, seconds: 30),
      );

      view.apply(_tick(moved: const [UnitPosition('a', Position(1, 2, 3))]));

      expect(view.units['a']!.movingUntil, isNull);
      expect(view.units['a']!.position, const Position(1, 2, 3));
    });

    test('COMBAT-57 COMBAT-58 hit points follow hits, bursts, shots of '
        'unknown outcome and unseen hits', () {
      final view = HeldView()
        ..apply(_whole(units: [_unit('a'), _unit('b'), _unit('c'), _unit('d')]))
        ..apply(
          _tick(
            events: [
              Attacked(
                attackerId: 'x',
                sectionId: 's-1',
                weapon: 'rifle',
                hit: true,
                impacts: [_impact('a', 10), _impact('nobody', 10)],
              ),
            ],
            bursts: [
              Burst(
                attackerId: 'x',
                sectionId: 's-1',
                weapon: 'machine_gun',
                shots: 3,
                hits: 1,
                impacts: [_impact('b', 120)],
              ),
            ],
            fired: [
              Fired(
                attackerId: 'x',
                sectionId: 's-1',
                weapon: 'rifle',
                shots: 1,
                impacts: [_impact('c', 5)],
              ),
            ],
            unseenHits: const [
              UnseenHit(targetId: 'd', damage: 7, result: ImpactResult.damaged),
            ],
          ),
        );

      expect(view.units['a']!.hp, equals(90));
      expect(view.units['b']!.hp, equals(0));
      expect(view.units['c']!.hp, equals(95));
      expect(view.units['d']!.hp, equals(93));
    });

    test('a unit sent whole, and its own units, already hold their hits and '
        'heals', () {
      final view = HeldView()
        ..apply(
          _whole(
            units: [_unit('own', section: 's-1', hp: 50, private: _private)],
          ),
        )
        ..apply(
          _tick(
            appeared: [_unit('seen', hp: 60)],
            events: [
              Attacked(
                attackerId: 'x',
                sectionId: 's-3',
                weapon: 'rifle',
                hit: true,
                impacts: [_impact('own', 10), _impact('seen', 10)],
              ),
              const UnitHealed(unitId: 'medic', targetId: 'seen', hp: 99),
            ],
          ),
        );

      expect(view.units['own']!.hp, equals(50));
      expect(view.units['seen']!.hp, equals(60));
    });

    test("heals, HQ-50 the HQ's heals and repairs set the hit points of a "
        'unit it sees', () {
      final view = HeldView()
        ..apply(
          _whole(
            units: [_unit('a', hp: 10), _unit('b', hp: 10), _unit('c', hp: 10)],
          ),
        )
        ..apply(
          _tick(
            events: const [
              UnitHealed(unitId: 'm', targetId: 'a', hp: 40),
              UnitHealed(unitId: 'hq-red', targetId: 'c', hp: 30),
              Repaired(targetId: 'b', hp: 70),
              Repaired(targetId: 'gone', hp: 70),
              UnitStored(unitId: 'a'),
            ],
          ),
        );

      expect(view.units['a']!.hp, equals(40));
      expect(view.units['b']!.hp, equals(70));
      expect(view.units['c']!.hp, equals(30));
      expect(view.units, hasLength(3));
    });

    test('HQ-10 decision 265 a whole view sent after a sign-in during an '
        'HQ move holds the time the HQ arrives', () {
      const arrives = Duration(hours: 5);
      final view = HeldView()
        ..apply(
          _whole(
            units: [
              _unit('own', section: 's-1', private: _private),
              _hq('team-1', movingUntil: arrives, private: _private),
            ],
          ),
        );

      expect(view.units['hq-team-1']!.movingUntil, equals(arrives));
      expect(view.units['hq-team-1']!.sectionId, isNull);
    });

    test('HQ-10 decision 236 the HQ moves as a unit: its move sets where it '
        'goes and when it arrives', () {
      const arrives = Duration(hours: 6);
      final view = HeldView()
        ..apply(_whole(units: [_hq('team-1', private: _private)]))
        ..apply(
          _tick(
            moved: const [
              UnitPosition(
                'hq-team-1',
                Position(300, 400, 0),
                movingUntil: arrives,
              ),
            ],
          ),
        );

      final hq = view.units['hq-team-1']!;
      expect(hq.position, equals(const Position(300, 400, 0)));
      expect(hq.movingUntil, equals(arrives));
    });

    group('hqOf', () {
      final types = UnitsData.parse(
        File('../../apps/battle_team/plan/data/units.yaml').readAsStringSync(),
      );

      test('decision 265 HQ-01 finds the HQ of a team by its components, '
          'not by its ID', () {
        final hq = _hq('team-1', id: 'base-of-team-1');
        final view = HeldView()
          ..apply(
            _whole(
              units: [
                _unit('a', team: 'team-1'),
                hq,
              ],
            ),
          );

        expect(view.hqOf('team-1', types), equals(hq));
        expect(view.hqOf('team-2', types), isNull);
      });

      test('a unit whose type its team does not own, or one the data does not '
          'know, is no HQ', () {
        final view = HeldView()
          ..apply(
            _whole(
              units: [
                _unit('camp', team: 'team-1', type: 'encampment'),
                _unit('x', section: null, team: 'team-1', type: 'unknown'),
              ],
            ),
          );

        expect(view.hqOf('team-1', types), isNull);
      });
    });

    test('HQ-32 a recall is held until the unit is stored or deployed, '
        'gone, or a whole view replaces it', () {
      final own = _unit('own', section: 's-1', private: _private);
      final view = HeldView()
        ..apply(_whole())
        ..apply(
          _tick(
            events: const [
              RecallBegan(unitId: 'own', storedAt: Duration(hours: 8)),
            ],
          ),
        );

      expect(view.recalls, {'own': const Duration(hours: 8)});

      view.apply(_tick(events: const [UnitStored(unitId: 'own')]));
      expect(view.recalls, isEmpty);

      view
        ..apply(
          _tick(
            events: const [
              RecallBegan(unitId: 'own', storedAt: Duration(hours: 9)),
            ],
          ),
        )
        ..apply(
          _tick(
            events: const [UnitDeployed(unitId: 'own', at: Position(0, 0, 0))],
          ),
        );
      expect(view.recalls, isEmpty);

      view
        ..apply(
          _tick(
            events: const [
              RecallBegan(unitId: 'own', storedAt: Duration(hours: 9)),
            ],
          ),
        )
        ..apply(_tick(gone: const ['own']));
      expect(view.recalls, isEmpty);

      view
        ..apply(
          _tick(
            ownUnits: [own],
            events: const [
              RecallBegan(unitId: 'own', storedAt: Duration(hours: 9)),
            ],
          ),
        )
        ..apply(_whole());
      expect(view.recalls, isEmpty);
    });

    test('RELIC-16 the victory countdown starts at the update and resets', () {
      final view = HeldView()
        ..apply(_whole())
        ..apply(
          _tick(
            events: const [
              VictoryHoldStarted(team: 'team-1', winsAt: Duration(hours: 50)),
            ],
          ),
        );

      expect(
        view.hold,
        equals(
          const HoldView(
            team: 'team-1',
            since: Duration(hours: 2),
            winsAt: Duration(hours: 50),
          ),
        ),
      );

      view.apply(_tick(events: const [VictoryHoldReset(team: 'team-1')]));

      expect(view.hold, isNull);
    });

    test('MAP-08 the delta layer in the host order: craters, structures, '
        'damaged objects, destroyed ones', () {
      const crater = CraterDug(at: Position(1, 1, 1), radiusM: 2, depthM: 1);
      const built = StructureBuilt(
        siteId: 'w',
        structure: 'wall',
        cells: _wall,
      );
      const destroyed = ObjectDestroyed(object: 'wall', cells: _wall);
      final view = HeldView()
        ..apply(_whole(world: const [built]))
        ..apply(
          _tick(
            events: const [
              ObjectDamaged(object: 'wall', cells: _wall, hp: 30),
              ObjectDamaged(
                object: 'house',
                cells: [Cell(5, 5, island: 'deck')],
                hp: 9,
              ),
              ObjectDamaged(object: 'wall', cells: _wall, hp: 10),
              crater,
            ],
          ),
        );

      expect(view.world, [
        crater,
        built,
        const ObjectDamaged(object: 'wall', cells: _wall, hp: 10),
        const ObjectDamaged(
          object: 'house',
          cells: [Cell(5, 5, island: 'deck')],
          hp: 9,
        ),
      ]);

      view.apply(_tick(events: const [destroyed]));

      expect(view.world, [
        crater,
        built,
        const ObjectDamaged(
          object: 'house',
          cells: [Cell(5, 5, island: 'deck')],
          hp: 9,
        ),
        destroyed,
      ]);
    });

    test('a whole view whose delta layer holds another event is refused', () {
      expect(
        () => HeldView().apply(_whole(world: const [UnitStored(unitId: 'a')])),
        throwsArgumentError,
      );
    });
  });

  group('apAt', () {
    test('COMBAT-02 AP recovers at its rate from its last value', () {
      expect(apAt(_ap, const Duration(hours: 1)), equals(10));
      expect(apAt(_ap, const Duration(hours: 3, minutes: 30)), equals(20));
    });

    test('COMBAT-02 AP stops at its maximum', () {
      expect(apAt(_ap, const Duration(hours: 100)), equals(30));
    });

    test(
      'COMBAT-02 before its time, what the pool can spare, never below 0',
      () {
        expect(apAt(_ap, const Duration(minutes: 30)), equals(8));
        expect(apAt(_ap, Duration.zero), equals(6));
        expect(
          apAt(
            const ApView(value: 1, at: Duration(hours: 5), perHour: 4, max: 30),
            Duration.zero,
          ),
          equals(0),
        );
      },
    );
  });
}
