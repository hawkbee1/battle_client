import 'dart:io';

import 'package:battle_client/battle_client.dart';
import 'package:battle_protocol/battle_protocol.dart';
import 'package:battle_rules/battle_rules.dart'
    show BattleSettings, CombatData, UnitAction, UnitsData;
import 'package:test/test.dart';

/// The plan's own files, read from the hawkbee checkout (stack decision 7).
String _plan(String file) =>
    File('../../apps/battle_team/plan/data/$file').readAsStringSync();

/// A unit on the field at [x] and [y] metres east and south, with its weapon,
/// [rounds] in the magazine and an AP pool of [ap] AP at hour 1; one its
/// team owns, the HQ, when [teamOwned] (decision 265).
UnitView unit(
  String id, {
  String type = 'soldier',
  String? weapon = 'rifle',
  double x = 100,
  double y = 100,
  int rounds = 10,
  double ap = 30,
  double apMax = 30,
  double apPerHour = 1,
  bool flying = false,
  UnitPlace place = UnitPlace.deployed,
  bool teamOwned = false,
}) => UnitView(
  unitId: id,
  unitType: type,
  sectionId: teamOwned ? null : 's-blue',
  team: 'blue',
  hp: 100,
  maxHp: 100,
  position: place == UnitPlace.deployed ? Position.metres(x, y, 0) : null,
  flying: flying,
  weapon: weapon,
  private: UnitPrivate(
    sightRangeM: 60,
    place: place,
    ap: ApView(
      value: ap,
      at: const Duration(hours: 1),
      perHour: apPerHour,
      max: apMax,
    ),
    morale: 50,
    rounds: rounds,
    xpEarned: 0,
    xpUnspent: 0,
  ),
);

/// An enemy the section sees at [x] and [y] metres: by default 20 m east of
/// [unit], within the rifle's 30 m (decision 266).
UnitView enemy({double x = 120, double y = 100, bool flying = false}) =>
    UnitView(
      unitId: 'r-1',
      unitType: 'soldier',
      sectionId: 's-red',
      team: 'red',
      hp: 100,
      maxHp: 100,
      position: Position.metres(x, y, 0),
      flying: flying,
      weapon: 'rifle',
    );

const _now = Duration(hours: 1);

/// The section's storage place: its HQ.
const _hq = Position(0, 0, 0);

void main() {
  late OrderPreCheck check;

  setUpAll(() {
    final settings = BattleSettings.parse(_plan('battle.yaml'));
    check = OrderPreCheck(
      combat: CombatData.parse(_plan('combat.yaml')),
      units: UnitsData.parse(_plan('units.yaml')),
      storage: settings.storage,
      capture: settings.capture,
    );
  });

  group(OrderPreCheck, () {
    group('fire', () {
      test('COMBAT-11 passes at a seen target within range', () {
        expect(
          check.fire(shooter: unit('u-1'), target: enemy(), time: _now),
          const PreCheckPassed(),
        );
      });

      test('COMBAT-11 a target the section does not see is refused', () {
        expect(
          check.fire(shooter: unit('u-1'), target: null, time: _now),
          const PreCheckRefused(PreCheckRefusal.targetNotSeen),
        );
      });

      test('decision 247 a unit of its own team is never a target', () {
        // Another section's unit, of the same team: an ally.
        final ally = UnitView(
          unitId: 'g-1',
          unitType: 'soldier',
          sectionId: 's-green',
          team: 'blue',
          hp: 100,
          maxHp: 100,
          position: Position.metres(120, 100, 0),
          weapon: 'rifle',
        );
        expect(
          check.fire(shooter: unit('u-1'), target: ally, time: _now),
          const PreCheckRefused(PreCheckRefusal.targetIsFriendly),
        );
        expect(
          check.fire(shooter: unit('u-1'), target: unit('u-2'), time: _now),
          const PreCheckRefused(PreCheckRefusal.targetIsFriendly),
        );
      });

      test('COMBAT-11 a unit that is not on the field is no target', () {
        final stored = unit('r-1', place: UnitPlace.stored);
        expect(
          check.fire(shooter: unit('u-1'), target: stored, time: _now),
          const PreCheckRefused(PreCheckRefusal.targetNotSeen),
        );
      });

      test('COMBAT-11 a target beyond the weapon range is out of range', () {
        // The rifle reaches 30 m.
        final far = enemy(x: 100 + 31);
        expect(
          check.fire(shooter: unit('u-1'), target: far, time: _now),
          const PreCheckRefused(PreCheckRefusal.outOfRange),
        );
        final edge = enemy(x: 100 + 29);
        expect(
          check.fire(shooter: unit('u-1'), target: edge, time: _now),
          const PreCheckPassed(),
        );
      });

      test('COMBAT-11 range is the horizontal distance, height apart', () {
        // 25 m east and 25 m south is 35 m, beyond the rifle's 30 m.
        final diagonal = enemy(x: 100 + 25, y: 100 + 25);
        expect(
          check.fire(shooter: unit('u-1'), target: diagonal, time: _now),
          const PreCheckRefused(PreCheckRefusal.outOfRange),
        );
      });

      test('COMBAT-25 a weapon that cannot hit flying refuses a flier', () {
        // The mortar has an airborne factor of 0; the rifle's is 0.2.
        final gun = unit('u-1', type: 'mortar', weapon: 'mortar');
        expect(
          check.fire(shooter: gun, target: enemy(flying: true), time: _now),
          const PreCheckRefused(PreCheckRefusal.cannotHitFlying),
        );
        expect(
          check.fire(
            shooter: unit('u-1'),
            target: enemy(flying: true),
            time: _now,
          ),
          const PreCheckPassed(),
        );
      });

      test('COMBAT-13 a unit with no weapon cannot fire', () {
        final radio = unit('u-1', type: 'radio', weapon: null);
        expect(
          check.fire(shooter: radio, target: enemy(), time: _now),
          const PreCheckRefused(PreCheckRefusal.noWeapon),
        );
      });

      test('UNIT-38 a unit that is not on the field cannot fire', () {
        final stored = unit('u-1', place: UnitPlace.stored);
        expect(
          check.fire(shooter: stored, target: enemy(), time: _now),
          const PreCheckRefused(PreCheckRefusal.notOnField),
        );
      });

      test('COMBAT-33 an empty magazine must be reloaded first', () {
        expect(
          check.fire(
            shooter: unit('u-1', rounds: 0),
            target: enemy(),
            time: _now,
          ),
          const PreCheckRefused(PreCheckRefusal.emptyMagazine),
        );
      });

      test('COMBAT-04 a shot with the AP passes at once', () {
        expect(
          check.fire(shooter: unit('u-1', ap: 5), target: enemy(), time: _now),
          const PreCheckPassed(),
        );
      });

      test("COMBAT-06 refuses a shot beyond the unit's AP", () {
        // The rifle costs 5 AP; the unit has 0.5.
        expect(
          check.fire(
            shooter: unit('u-1', ap: 0.5),
            target: enemy(),
            time: _now,
          ),
          const PreCheckRefused(PreCheckRefusal.notEnoughAp),
        );
      });

      test('COMBAT-06 accepts the shot once the AP have recovered', () {
        // 0.5 AP at hour 1 and 4.5 h later it is 5.0: nothing to wait for.
        expect(
          check.fire(
            shooter: unit('u-1', ap: 0.5),
            target: enemy(),
            time: const Duration(hours: 5, minutes: 30),
          ),
          const PreCheckPassed(),
        );
      });

      test(
        'COMBAT-06 a shot dearer than the pool can ever hold is refused',
        () {
          // The anti-tank weapon costs 10 AP.
          final shooter = unit('u-1', weapon: 'anti_tank', apMax: 5);
          expect(
            check.fire(shooter: shooter, target: enemy(), time: _now),
            const PreCheckRefused(PreCheckRefusal.notEnoughAp),
          );
        },
      );

      test('a weapon this client does not know is left to the host', () {
        final odd = unit('u-1', weapon: 'death_ray');
        expect(
          check.fire(shooter: odd, target: enemy(), time: _now),
          const PreCheckPassed(),
        );
        // A target is still needed: the section's view is the client's own.
        expect(
          check.fire(shooter: odd, target: null, time: _now),
          const PreCheckRefused(PreCheckRefusal.targetNotSeen),
        );
        expect(check.weaponType('death_ray'), isNull);
        expect(check.weaponType('rifle')?.rangeM, 30);
      });
    });

    group('fire at an HQ, a unit (decision 265)', () {
      UnitView hq({String team = 'red', double x = 120}) => UnitView(
        unitId: 'hq-$team',
        unitType: 'hq',
        sectionId: null,
        team: team,
        hp: 200,
        maxHp: 200,
        position: Position.metres(x, 100, 0),
      );

      test('COMBAT-15 an enemy HQ within range is a target', () {
        expect(
          check.fire(shooter: unit('u-1'), target: hq(), time: _now),
          const PreCheckPassed(),
        );
      });

      test('decision 247 the own team HQ is never a target', () {
        expect(
          check.fire(
            shooter: unit('u-1'),
            target: hq(team: 'blue'),
            time: _now,
          ),
          const PreCheckRefused(PreCheckRefusal.targetIsFriendly),
        );
      });

      test('COMBAT-11 an HQ beyond the weapon range is out of range', () {
        expect(
          check.fire(shooter: unit('u-1'), target: hq(x: 131), time: _now),
          const PreCheckRefused(PreCheckRefusal.outOfRange),
        );
      });
    });

    group('fire at a position', () {
      final gun = unit('u-1', type: 'mortar', weapon: 'mortar');

      test('COMBAT-12 indirect fire aims at a ground position in range', () {
        expect(
          check.fireAtPosition(
            shooter: gun,
            target: Position.metres(100 + 700, 100, 0),
            time: _now,
          ),
          const PreCheckPassed(),
        );
      });

      test('COMBAT-12 a position beyond the range is out of range', () {
        expect(
          check.fireAtPosition(
            shooter: gun,
            target: Position.metres(100 + 801, 100, 0),
            time: _now,
          ),
          const PreCheckRefused(PreCheckRefusal.outOfRange),
        );
      });

      test('COMBAT-12 a direct-fire weapon cannot fire at a position', () {
        expect(
          check.fireAtPosition(
            shooter: unit('u-1'),
            target: Position.metres(150, 100, 0),
            time: _now,
          ),
          const PreCheckRefused(PreCheckRefusal.notIndirect),
        );
      });

      test('COMBAT-55 the explosive charge may aim at a point near it', () {
        final engineer = unit('u-1', type: 'engineer', weapon: 'explosive');
        expect(
          check.fireAtPosition(
            shooter: engineer,
            target: Position.metres(103, 100, 0),
            time: _now,
          ),
          const PreCheckPassed(),
        );
        expect(
          check.fireAtPosition(
            shooter: engineer,
            target: Position.metres(106, 100, 0),
            time: _now,
          ),
          const PreCheckRefused(PreCheckRefusal.outOfRange),
        );
      });

      test('COMBAT-13 a unit with no weapon cannot fire at a position', () {
        expect(
          check.fireAtPosition(
            shooter: unit('u-1', type: 'radio', weapon: null),
            target: Position.metres(150, 100, 0),
            time: _now,
          ),
          const PreCheckRefused(PreCheckRefusal.noWeapon),
        );
      });

      test('a weapon this client does not know is left to the host', () {
        expect(
          check.fireAtPosition(
            shooter: unit('u-1', weapon: 'death_ray'),
            target: Position.metres(150, 100, 0),
            time: _now,
          ),
          const PreCheckPassed(),
        );
      });
    });

    group('fire aimed', () {
      test('COMBAT-14 a weapon whose shots fly is aimed in first person', () {
        expect(
          check.fireAimed(shooter: unit('u-1'), time: _now),
          const PreCheckPassed(),
        );
      });

      test('decision 183 a mortar does not fly: it is not aimed', () {
        expect(
          check.fireAimed(
            shooter: unit('u-1', type: 'mortar', weapon: 'mortar'),
            time: _now,
          ),
          const PreCheckRefused(PreCheckRefusal.notAimed),
        );
      });

      test('COMBAT-13 a unit with no weapon cannot fire aimed', () {
        expect(
          check.fireAimed(
            shooter: unit('u-1', type: 'radio', weapon: null),
            time: _now,
          ),
          const PreCheckRefused(PreCheckRefusal.noWeapon),
        );
      });

      test('COMBAT-33 an empty magazine must be reloaded first', () {
        expect(
          check.fireAimed(shooter: unit('u-1', rounds: 0), time: _now),
          const PreCheckRefused(PreCheckRefusal.emptyMagazine),
        );
      });

      test('a weapon this client does not know is left to the host', () {
        expect(
          check.fireAimed(
            shooter: unit('u-1', weapon: 'death_ray'),
            time: _now,
          ),
          const PreCheckPassed(),
        );
      });
    });

    group('reload', () {
      test('COMBAT-33 an armed unit reloads, with no AP', () {
        expect(check.reload(unit('u-1', ap: 0)), const PreCheckPassed());
      });

      test('COMBAT-13 a unit with no weapon has nothing to reload', () {
        expect(
          check.reload(unit('u-1', type: 'radio', weapon: null)),
          const PreCheckRefused(PreCheckRefusal.noWeapon),
        );
      });

      test('UNIT-38 a unit that is not on the field does not reload', () {
        expect(
          check.reload(unit('u-1', place: UnitPlace.stored)),
          const PreCheckRefused(PreCheckRefusal.notOnField),
        );
      });
    });

    group('shoot', () {
      test('COMBAT-04 an armed unit with a round and the AP can shoot', () {
        expect(
          check.shoot(shooter: unit('u-1'), time: _now),
          const PreCheckPassed(),
        );
      });

      test("COMBAT-06 a shot beyond the unit's AP is refused", () {
        final short = check.weaponType('rifle')!.apPerShot - 0.5;

        expect(
          check.shoot(
            shooter: unit('u-1', ap: short),
            time: _now,
          ),
          const PreCheckRefused(PreCheckRefusal.notEnoughAp),
        );
      });

      test('COMBAT-33 an empty magazine is refused', () {
        expect(
          check.shoot(shooter: unit('u-1', rounds: 0), time: _now),
          const PreCheckRefused(PreCheckRefusal.emptyMagazine),
        );
      });

      test('COMBAT-13 a unit with no weapon, or off the field, is refused', () {
        expect(
          check.shoot(shooter: unit('u-1', weapon: null), time: _now),
          const PreCheckRefused(PreCheckRefusal.noWeapon),
        );
        expect(
          check.shoot(
            shooter: unit('u-1', place: UnitPlace.stored),
            time: _now,
          ),
          const PreCheckRefused(PreCheckRefusal.notOnField),
        );
      });

      test('a weapon this client does not know is left to the host', () {
        expect(
          check.shoot(
            shooter: unit('u-1', weapon: 'ray_gun'),
            time: _now,
          ),
          const PreCheckPassed(),
        );
      });
    });

    group('heal', () {
      /// The section's HQ at the origin, with [ap] AP (decision 265).
      UnitView hq({double ap = 30}) => unit(
        'hq-blue',
        type: 'hq',
        weapon: null,
        x: 0,
        y: 0,
        ap: ap,
        teamOwned: true,
      );

      PreChecked heal(UnitView healer, UnitView target) =>
          check.heal(healer: healer, target: target, time: _now);

      test('HQ-50 the HQ heals a friend within its heal_range_m', () {
        expect(heal(hq(), unit('u-1', x: 20, y: 0)), const PreCheckPassed());
      });

      test('HQ-50 a friend further than its heal_range_m is refused', () {
        expect(
          heal(hq(), unit('u-1', x: 21, y: 0)),
          const PreCheckRefused(PreCheckRefusal.tooFar),
        );
      });

      test('UNIT-35 a medic heals as the HQ does, within its own reach', () {
        final medic = unit('m-1', type: 'medic', weapon: null, x: 0, y: 0);

        expect(heal(medic, unit('u-1', x: 15, y: 0)), const PreCheckPassed());
        expect(
          heal(medic, unit('u-1', x: 16, y: 0)),
          const PreCheckRefused(PreCheckRefusal.tooFar),
        );
      });

      test('HQ-50 an enemy is refused', () {
        expect(
          heal(hq(), enemy(x: 5, y: 0)),
          const PreCheckRefused(PreCheckRefusal.targetNotFriendly),
        );
      });

      test('decision 139 the HQ is never healed', () {
        final medic = unit('m-1', type: 'medic', weapon: null, x: 5, y: 0);

        expect(
          heal(medic, hq()),
          const PreCheckRefused(PreCheckRefusal.targetNotHealable),
        );
      });

      test('UNIT-38 a type that does not list heal is refused', () {
        expect(
          heal(unit('s-1', x: 0, y: 0), unit('u-1', x: 5, y: 0)),
          const PreCheckRefused(PreCheckRefusal.notInActions),
        );
      });

      test('a friend not on the field is refused', () {
        expect(
          heal(hq(), unit('u-1', place: UnitPlace.stored)),
          equals(const PreCheckRefused(PreCheckRefusal.notOnField)),
        );
      });

      test('a healer not on the field is refused', () {
        expect(
          heal(
            unit('m-1', type: 'medic', place: UnitPlace.stored),
            unit('u-1'),
          ),
          equals(const PreCheckRefused(PreCheckRefusal.notOnField)),
        );
      });

      test('HQ-50 decision 245 the HQ pays its heal_ap from its own AP', () {
        expect(
          heal(hq(ap: 9), unit('u-1', x: 5, y: 0)),
          const PreCheckRefused(PreCheckRefusal.notEnoughAp),
        );
        expect(
          heal(hq(ap: 10), unit('u-1', x: 5, y: 0)),
          const PreCheckPassed(),
        );
      });

      test("a healer of a type this client does not know is the host's", () {
        expect(
          heal(unit('x-1', type: 'ufo', x: 0, y: 0), unit('u-1', x: 900)),
          const PreCheckPassed(),
        );
      });
    });

    group('act', () {
      PreChecked act(UnitView unit, UnitAction action) =>
          check.act(unit: unit, action: action, time: _now);

      test('UNIT-38 a unit does the actions its type lists', () {
        expect(act(unit('u-1'), UnitAction.capture), const PreCheckPassed());
        expect(act(unit('u-1'), UnitAction.push), const PreCheckPassed());
        expect(
          act(unit('s-1', type: 'engineer'), UnitAction.repair),
          const PreCheckPassed(),
        );
        expect(
          act(unit('m-1', type: 'medic'), UnitAction.heal),
          const PreCheckPassed(),
        );
        expect(
          act(unit('s-1', type: 'scout'), UnitAction.observe),
          const PreCheckPassed(),
        );
      });

      test('UNIT-38 an action the type does not list is refused', () {
        expect(
          act(unit('u-1'), UnitAction.heal),
          const PreCheckRefused(PreCheckRefusal.notInActions),
        );
        expect(
          act(unit('r-1', type: 'radio'), UnitAction.capture),
          const PreCheckRefused(PreCheckRefusal.notInActions),
        );
      });

      test('UNIT-38 a unit off the field does nothing', () {
        expect(
          act(unit('u-1', place: UnitPlace.stored), UnitAction.capture),
          const PreCheckRefused(PreCheckRefusal.notOnField),
        );
      });

      test("COMBAT-06 an action beyond the unit's AP is refused", () {
        final contribution = check.capture.contributionAp;
        expect(
          act(unit('u-1', ap: contribution - 0.5), UnitAction.capture),
          const PreCheckRefused(PreCheckRefusal.notEnoughAp),
        );
        expect(
          act(unit('u-1', ap: contribution), UnitAction.capture),
          const PreCheckPassed(),
        );
        expect(
          act(
            unit('u-1', ap: check.combat.push.contributionAp - 0.5),
            UnitAction.push,
          ),
          const PreCheckRefused(PreCheckRefusal.notEnoughAp),
        );
        expect(
          act(
            unit(
              's-1',
              type: 'engineer',
              ap: check.combat.actions.repair.ap - 0.5,
            ),
            UnitAction.repair,
          ),
          const PreCheckRefused(PreCheckRefusal.notEnoughAp),
        );
        expect(
          act(unit('m-1', type: 'medic', ap: 0), UnitAction.heal),
          const PreCheckRefused(PreCheckRefusal.notEnoughAp),
        );
        expect(
          act(unit('s-1', type: 'scout', ap: 0), UnitAction.observe),
          const PreCheckRefused(PreCheckRefusal.notEnoughAp),
        );
      });

      test('UNIT-33 a build costs what its structure does: only its state '
          'is checked', () {
        expect(
          act(unit('s-1', type: 'engineer', ap: 0), UnitAction.build),
          const PreCheckPassed(),
        );
      });

      test('a unit type this client does not know is left to the host', () {
        expect(
          act(unit('u-1', type: 'ufo'), UnitAction.capture),
          const PreCheckPassed(),
        );
      });
    });

    group('roleCostAp', () {
      test('COMBAT-06 prices each role action from the plan data', () {
        expect(
          check.roleCostAp(unit('u-1'), UnitAction.capture),
          check.capture.contributionAp,
        );
        expect(
          check.roleCostAp(unit('u-1'), UnitAction.push),
          check.combat.push.contributionAp,
        );
        expect(
          check.roleCostAp(unit('s-1', type: 'engineer'), UnitAction.repair),
          check.combat.actions.repair.ap,
        );
        expect(
          check.roleCostAp(unit('m-1', type: 'medic'), UnitAction.heal),
          check.units.unitTypes['medic']!.heal!.ap,
        );
        expect(
          check.roleCostAp(unit('s-1', type: 'scout'), UnitAction.observe),
          check.units.unitTypes['scout']!.role.observe!.ap,
        );
      });

      test('a build, or a type this client does not know, has no price', () {
        expect(check.roleCostAp(unit('u-1'), UnitAction.build), isNull);
        expect(
          check.roleCostAp(unit('u-1', type: 'ufo'), UnitAction.heal),
          isNull,
        );
        expect(
          check.roleCostAp(unit('u-1', type: 'ufo'), UnitAction.observe),
          isNull,
        );
      });
    });

    test('distanceM is the horizontal distance, height apart', () {
      expect(
        check.distanceM(Position.metres(0, 0, 0), Position.metres(3, 4, 12)),
        5,
      );
    });

    group('swap', () {
      const hq = Position(10000, 10000, 0);

      test('COMBAT-28 swaps at the storage place with a spare weapon', () {
        expect(
          check.swap(
            unit: unit('u-1', x: 105),
            weapon: 'machine_gun',
            stored: const ['machine_gun'],
            storage: hq,
          ),
          const PreCheckPassed(),
        );
      });

      test('COMBAT-28 away from the storage place it is refused', () {
        expect(
          check.swap(
            unit: unit('u-1', x: 150),
            weapon: 'machine_gun',
            stored: const ['machine_gun'],
            storage: hq,
          ),
          const PreCheckRefused(PreCheckRefusal.notAtStorage),
        );
      });

      test('COMBAT-28 a section that sees no storage place cannot swap', () {
        expect(
          check.swap(
            unit: unit('u-1'),
            weapon: 'machine_gun',
            stored: const ['machine_gun'],
            storage: null,
          ),
          const PreCheckRefused(PreCheckRefusal.notAtStorage),
        );
      });

      test('COMBAT-26 a weapon the unit type may not use is refused', () {
        expect(
          check.swap(
            unit: unit('u-1'),
            weapon: 'mortar',
            stored: const ['mortar'],
            storage: hq,
          ),
          const PreCheckRefused(PreCheckRefusal.notAllowed),
        );
      });

      test('decision 151 a weapon the storage does not hold is refused', () {
        expect(
          check.swap(
            unit: unit('u-1'),
            weapon: 'machine_gun',
            stored: const ['rifle'],
            storage: hq,
          ),
          const PreCheckRefused(PreCheckRefusal.notInStorage),
        );
      });

      test('UNIT-38 a unit that is not on the field cannot swap', () {
        expect(
          check.swap(
            unit: unit('u-1', place: UnitPlace.stored),
            weapon: 'machine_gun',
            stored: const ['machine_gun'],
            storage: hq,
          ),
          const PreCheckRefused(PreCheckRefusal.notOnField),
        );
      });

      test('COMBAT-26 lists the spare weapons the unit type may use', () {
        // A soldier uses rifles and machine guns, not mortars.
        expect(
          check.swappable(unit('u-1'), const [
            'rifle',
            'machine_gun',
            'mortar',
            'rifle',
          ]),
          ['machine_gun', 'rifle'],
        );
      });

      test(
        'a unit type this client does not know takes every spare weapon',
        () {
          expect(check.swappable(unit('u-1', type: 'ufo'), const ['rifle']), [
            'rifle',
          ]);
        },
      );
    });

    test('every refusal code is a host refusal code', () {
      expect(
        PreCheckRefusal.values.map((reason) => reason.code),
        everyElement(matches(r'^[a-z]+(_[a-z]+)*$')),
      );
      expect(PreCheckRefusal.outOfRange.code, 'out_of_range');
    });

    test('results compare by what they say', () {
      expect(
        const PreCheckPassed(),
        isNot(const PreCheckRefused(PreCheckRefusal.noWeapon)),
      );
      // Built at run time, so that they are two objects, not one constant.
      // ignore: prefer_const_constructors
      expect(PreCheckPassed().hashCode, PreCheckPassed().hashCode);
      final reason = PreCheckRefusal.values.byName('noWeapon');
      expect(
        PreCheckRefused(reason).hashCode,
        PreCheckRefused(reason).hashCode,
      );
      expect(PreCheckRefused(reason), PreCheckRefused(reason));
      expect(
        const PreCheckRefused(PreCheckRefusal.noWeapon),
        isNot(const PreCheckRefused(PreCheckRefusal.outOfRange)),
      );
    });

    group('store', () {
      StorePlan store(
        UnitView subject, {
        Position? portal = _hq,
        Iterable<UnitView> others = const [],
        Duration? recalledUntil,
      }) => check.store(
        unit: subject,
        portal: portal,
        units: [subject, ...others],
        time: _now,
        recalledUntil: recalledUntil,
      );

      test('HQ-31 a unit within store_radius_m of its portal is stored at '
          'once', () {
        // The radius is 10 m.
        expect(store(unit('u-1', x: 9, y: 0)), const StoredNow());
        expect(store(unit('u-1', x: 10, y: 0)), const StoredNow());
      });

      test('HQ-32 a unit farther is recalled for recall_s', () {
        expect(
          store(unit('u-1', x: 11, y: 0)),
          const RecalledAfter(Duration(hours: 6)),
        );
      });

      test('HQ-32 a portal the section does not see leaves the recall', () {
        expect(
          store(unit('u-1', x: 1, y: 0), portal: null),
          const RecalledAfter(Duration(hours: 6)),
        );
      });

      test('HQ-32 a recall that runs is not ordered again', () {
        expect(
          store(
            unit('u-1', x: 50, y: 0),
            recalledUntil: _now + const Duration(hours: 2),
          ),
          const StoreNotPossible(PreCheckRefusal.alreadyRecalled),
        );
        // An end in the past is no recall.
        expect(
          store(unit('u-1', x: 50, y: 0), recalledUntil: Duration.zero),
          const RecalledAfter(Duration(hours: 6)),
        );
        // Within the radius it is stored at once, recall or not.
        expect(
          store(
            unit('u-1', x: 1, y: 0),
            recalledUntil: _now + const Duration(hours: 2),
          ),
          const StoredNow(),
        );
      });

      test('HQ-30 the guild camp is never stored by order', () {
        expect(
          store(unit('u-1', type: 'encampment', x: 1, y: 0)),
          const StoreNotPossible(PreCheckRefusal.neverStored),
        );
      });

      test('HQ-49 a transport that carries units is not stored', () {
        final passenger = unit('u-2', place: UnitPlace.carried);
        final carried = UnitView(
          unitId: passenger.unitId,
          unitType: passenger.unitType,
          sectionId: passenger.sectionId,
          team: passenger.team,
          hp: 100,
          maxHp: 100,
          private: UnitPrivate(
            sightRangeM: 60,
            place: UnitPlace.carried,
            ap: passenger.private!.ap,
            morale: 50,
            rounds: 0,
            xpEarned: 0,
            xpUnspent: 0,
            transportId: 'u-1',
          ),
        );
        expect(
          store(unit('u-1', x: 1, y: 0), others: [carried]),
          const StoreNotPossible(PreCheckRefusal.carriesUnits),
        );
      });

      test('HQ-31 a unit not on the field is refused', () {
        expect(
          store(unit('u-1', place: UnitPlace.stored)),
          const StoreNotPossible(PreCheckRefusal.notOnField),
        );
      });

      test('store plans compare by what they say', () {
        expect(
          const RecalledAfter(Duration(hours: 1)),
          isNot(const RecalledAfter(Duration(hours: 2))),
        );
        // Built at run time, so that they are two objects, not one constant.
        // ignore: prefer_const_constructors
        expect(StoredNow(), StoredNow());
        expect(const StoredNow(), isNot(const RecalledAfter(Duration.zero)));
        final reason = PreCheckRefusal.values.byName('neverStored');
        expect(StoreNotPossible(reason), StoreNotPossible(reason));
        expect(
          StoreNotPossible(reason).hashCode,
          StoreNotPossible(reason).hashCode,
        );
      });
    });

    group('deploy', () {
      PreChecked deploy(
        UnitView subject, {
        Position? portal = _hq,
        Iterable<UnitView> seen = const [],
        Duration? lockedUntil,
        Duration time = _now,
      }) => check.deploy(
        unit: subject,
        portal: portal,
        seen: seen,
        time: time,
        lockedUntil: lockedUntil,
      );

      test('HQ-33 a stored unit with 10 AP deploys', () {
        expect(
          deploy(unit('u-1', place: UnitPlace.stored)),
          const PreCheckPassed(),
        );
      });

      test('HQ-33 COMBAT-06 a unit short of the deploy AP is refused', () {
        // 4 AP of the 10 it costs.
        expect(
          deploy(unit('u-1', place: UnitPlace.stored, ap: 4)),
          const PreCheckRefused(PreCheckRefusal.notEnoughAp),
        );
        // A recovered pool deploys, an hour later.
        expect(
          deploy(
            unit('u-1', place: UnitPlace.stored, ap: 9),
            time: _now + const Duration(hours: 1),
          ),
          const PreCheckPassed(),
        );
      });

      test('HQ-33 the commander deploys for no AP, with 0 AP', () {
        expect(
          deploy(
            unit('c-1', type: 'commander', place: UnitPlace.stored, ap: 0),
          ),
          equals(const PreCheckPassed()),
        );
      });

      test('HQ-33 a soldier with 9 AP is refused a deployment', () {
        expect(
          deploy(unit('u-1', place: UnitPlace.stored, ap: 9)),
          equals(const PreCheckRefused(PreCheckRefusal.notEnoughAp)),
        );
      });

      group('deployCost', () {
        test('HQ-33 is nothing for the commander (decision 257)', () {
          expect(check.deployCost('commander'), equals(0));
        });

        test('HQ-33 is deploy_ap for any other unit', () {
          expect(check.deployCost('soldier'), equals(10));
        });
      });

      test('HQ-33 a pool that never holds deploy_ap refuses', () {
        expect(
          deploy(unit('u-1', place: UnitPlace.stored, ap: 5, apMax: 5)),
          const PreCheckRefused(PreCheckRefusal.notEnoughAp),
        );
      });

      test('HQ-33 only a stored unit deploys', () {
        expect(
          deploy(unit('u-1')),
          const PreCheckRefused(PreCheckRefusal.notStored),
        );
        expect(
          deploy(enemy()),
          const PreCheckRefused(PreCheckRefusal.notStored),
        );
      });

      test('COMBAT-43 a prisoner is not deployed', () {
        expect(
          deploy(unit('u-1', place: UnitPlace.prisoner)),
          const PreCheckRefused(PreCheckRefusal.isPrisoner),
        );
      });

      test('HQ-35 a locked section does not deploy until the lock ends', () {
        final stored = unit('u-1', place: UnitPlace.stored);
        expect(
          deploy(stored, lockedUntil: _now + const Duration(hours: 1)),
          const PreCheckRefused(PreCheckRefusal.sectionLocked),
        );
        expect(deploy(stored, lockedUntil: _now), const PreCheckPassed());
        expect(
          deploy(stored, lockedUntil: Duration.zero),
          const PreCheckPassed(),
        );
      });

      test('HQ-36 a seen enemy within 20 m of the portal blocks', () {
        final stored = unit('u-1', place: UnitPlace.stored);
        expect(
          deploy(stored, seen: [enemy(x: 20, y: 0)]),
          const PreCheckRefused(PreCheckRefusal.blockedByEnemy),
        );
        expect(
          deploy(stored, seen: [enemy(x: 21, y: 0)]),
          const PreCheckPassed(),
        );
      });

      test('HQ-36 a friend near the portal, or an enemy off the field, '
          'blocks nothing', () {
        final stored = unit('u-1', place: UnitPlace.stored);
        expect(
          deploy(stored, seen: [unit('u-2', x: 5, y: 0)]),
          const PreCheckPassed(),
        );
        expect(
          deploy(stored, seen: [unit('u-2', place: UnitPlace.stored)]),
          const PreCheckPassed(),
        );
      });

      group("with the section's room on the field", () {
        const holding = SectionPrivate(money: 0, xp: 0);
        final stored = unit('u-1', place: UnitPlace.stored);

        /// [field] units on the field, [stored] in storage, with [stored]'s
        /// own unit among them.
        List<UnitView> owned({required int field, int stored = 1}) => [
          for (var i = 0; i < field; i++) unit('f-$i'),
          for (var i = 0; i < stored; i++)
            unit('s-$i', place: UnitPlace.stored),
        ];

        PreChecked deployIn(List<UnitView> own, {Duration? lockedUntil}) =>
            check.deploy(
              unit: stored,
              portal: _hq,
              seen: const [],
              time: _now,
              lockedUntil: lockedUntil,
              section: holding,
              owned: own,
            );

        test('UNIT-39 deploys while the field holds fewer units than the '
            'cap', () {
          expect(deployIn(owned(field: 4)), const PreCheckPassed());
        });

        test('UNIT-39 a field as full as the cap has no room for one more', () {
          expect(
            deployIn(owned(field: 5)),
            const PreCheckRefused(PreCheckRefusal.noRoom),
          );
        });

        test('UNIT-39 the commander deploys whatever the count', () {
          final commander = unit(
            'cmd',
            type: 'commander',
            place: UnitPlace.stored,
          );
          expect(
            check.deploy(
              unit: commander,
              portal: _hq,
              seen: const [],
              time: _now,
              section: holding,
              owned: [...owned(field: 5), commander],
            ),
            const PreCheckPassed(),
          );
        });

        test('decision 252 a section owning all it may still deploys under '
            'its cap', () {
          // Level 1: cap 5, owns at most 10.
          expect(deployIn(owned(field: 4, stored: 6)), const PreCheckPassed());
        });

        test('UNIT-39 a carried unit is on the field, a prisoner is not', () {
          final carried = unit('c-1', place: UnitPlace.carried);
          final captive = unit('p-1', place: UnitPlace.prisoner);

          expect(
            deployIn([...owned(field: 4), carried]),
            const PreCheckRefused(PreCheckRefusal.noRoom),
          );
          expect(
            deployIn([...owned(field: 4), captive]),
            const PreCheckPassed(),
          );
        });

        test('HQ-35 the room is asked before the lock', () {
          expect(
            deployIn(
              owned(field: 5),
              lockedUntil: _now + const Duration(hours: 1),
            ),
            const PreCheckRefused(PreCheckRefusal.noRoom),
          );
          expect(
            deployIn(
              owned(field: 4),
              lockedUntil: _now + const Duration(hours: 1),
            ),
            const PreCheckRefused(PreCheckRefusal.sectionLocked),
          );
        });

        test('a stored unit is still not deployed when it is not stored', () {
          expect(
            check.deploy(
              unit: unit('u-1'),
              portal: _hq,
              seen: const [],
              time: _now,
              section: holding,
              owned: owned(field: 5),
            ),
            const PreCheckRefused(PreCheckRefusal.notStored),
          );
        });
      });

      group('decision 250 the commander', () {
        final stored = unit('u-1', place: UnitPlace.stored);

        PreChecked deployWith(UnitView subject, List<UnitView> owned) =>
            check.deploy(
              unit: subject,
              portal: _hq,
              seen: const [],
              time: _now,
              owned: owned,
            );

        test('no unit deploys while he is stored', () {
          for (final place in [UnitPlace.stored, UnitPlace.prisoner]) {
            expect(
              deployWith(stored, [
                unit('c-1', type: 'commander', place: place),
              ]),
              const PreCheckRefused(PreCheckRefusal.commanderNotDeployed),
              reason: place.name,
            );
          }
        });

        test('units deploy while he is on the field, deployed or carried', () {
          for (final place in [UnitPlace.deployed, UnitPlace.carried]) {
            expect(
              deployWith(stored, [
                unit('c-1', type: 'commander', place: place),
              ]),
              const PreCheckPassed(),
              reason: place.name,
            );
          }
        });

        test('he deploys himself', () {
          final commander = unit(
            'c-1',
            type: 'commander',
            place: UnitPlace.stored,
          );

          expect(deployWith(commander, [commander]), const PreCheckPassed());
        });

        test(
          'a commander the client does not see is for the host to refuse',
          () {
            expect(deployWith(stored, [stored]), const PreCheckPassed());
          },
        );
      });

      test('HQ-39 a portal the section does not see blocks nothing here', () {
        expect(
          deploy(
            unit('u-1', place: UnitPlace.stored),
            portal: null,
            seen: [enemy(x: 1, y: 0)],
          ),
          const PreCheckPassed(),
        );
      });
    });

    group('capture', () {
      RelicView relic({String? owner}) => RelicView(
        relicId: 'relic-1',
        position: Position.metres(100 + check.capture.radiusM, 100, 0),
        owner: owner,
      );

      PreChecked contribute(UnitView unit, {RelicView? at}) => check
          .contributeToCapture(unit: unit, relic: at ?? relic(), time: _now);

      test('RELIC-05 a unit within the radius with the AP adds to the pot', () {
        expect(contribute(unit('u-1')), const PreCheckPassed());
      });

      test("COMBAT-06 refuses a contribution beyond the unit's AP", () {
        final short = check.capture.contributionAp - 0.5;

        expect(
          contribute(unit('u-1', ap: short)),
          const PreCheckRefused(PreCheckRefusal.notEnoughAp),
        );
      });

      test('RELIC-05 a unit outside the radius is refused', () {
        expect(
          contribute(unit('u-1', x: 99)),
          const PreCheckRefused(PreCheckRefusal.outsideRadius),
        );
      });

      test('UNIT-38 a type that does not list capture is refused', () {
        expect(
          contribute(unit('u-1', type: 'radio')),
          const PreCheckRefused(PreCheckRefusal.notInActions),
        );
      });

      test(
        "a relic of the unit's team and a unit off the field are refused",
        () {
          expect(
            contribute(unit('u-1'), at: relic(owner: 'blue')),
            const PreCheckRefused(PreCheckRefusal.alreadyOwned),
          );
          expect(
            contribute(unit('u-1', place: UnitPlace.stored)),
            const PreCheckRefused(PreCheckRefusal.notOnField),
          );
        },
      );

      test('a unit type this client does not know is left to the host', () {
        expect(contribute(unit('u-1', type: 'ufo')), const PreCheckPassed());
      });
    });

    group('capacity', () {
      const fresh = SectionPrivate(money: 0, xp: 0);

      test('UNIT-39 UNIT-40 counts the units on the field, carried ones '
          'included, and in storage, against the cap and what storage '
          'holds', () {
        final capacity = check.capacity(
          section: fresh,
          owned: [
            unit('f-1'),
            unit('f-2'),
            unit('c-1', place: UnitPlace.carried),
            unit('s-1', place: UnitPlace.stored),
            unit('p-1', place: UnitPlace.prisoner),
          ],
        );

        expect(
          capacity,
          const SectionCapacity(
            active: 3,
            activeMax: 5,
            stored: 1,
            storedMax: 10,
          ),
        );
      });

      test('UNIT-15 UNIT-39 a higher commander level raises both maxima', () {
        final top = check.units.progression.commanderLevels.sectionXp.last;

        final capacity = check.capacity(
          section: SectionPrivate(money: 0, xp: top.toDouble()),
          owned: const [],
        );

        expect(capacity.activeMax, greaterThan(5));
        expect(capacity.storedMax, 2 * capacity.activeMax);
      });

      test('HQ-47 the guild camp and a unit the section does not own '
          'count in no number', () {
        final capacity = check.capacity(
          section: fresh,
          owned: [
            unit('f-1'),
            unit('e-1', type: 'encampment'),
            unit('s-1', type: 'encampment', place: UnitPlace.stored),
          ],
        );

        expect((capacity.active, capacity.stored), (1, 0));
      });
    });

    group('buy', () {
      const soldier = RosterUnit(
        unitType: 'soldier',
        category: 'soldier',
        price: 100,
      );
      const rifle = RosterWeapon(weapon: 'rifle', price: 100);

      SectionPrivate section({int money = 500, Duration? lockedUntil}) =>
          SectionPrivate(money: money, xp: 0, lockedUntil: lockedUntil);

      /// [field] units on the field and [stored] in storage.
      List<UnitView> owned({int field = 1, int stored = 0}) => [
        for (var i = 0; i < field; i++) unit('f-$i'),
        for (var i = 0; i < stored; i++) unit('s-$i', place: UnitPlace.stored),
      ];

      PreChecked buy(
        RosterUnit type, {
        SectionPrivate? holding,
        Iterable<UnitView>? own,
        Position? portal = _hq,
        Iterable<UnitView> seen = const [],
      }) => check.buyUnit(
        unit: type,
        section: holding ?? section(),
        owned: own ?? owned(),
        team: 'blue',
        portal: portal,
        seen: seen,
        time: _now,
      );

      test('decision 250 nothing is bought while the commander is not on the '
          'field', () {
        final away = unit('c-1', type: 'commander', place: UnitPlace.stored);

        expect(
          buy(soldier, own: [away]),
          const PreCheckRefused(PreCheckRefusal.commanderNotDeployed),
        );
        expect(
          buy(soldier, own: [unit('c-1', type: 'commander')]),
          const PreCheckPassed(),
        );
        // He is the first refusal, before the room and the money.
        expect(
          buy(soldier, own: [away], holding: section(money: 0)),
          const PreCheckRefused(PreCheckRefusal.commanderNotDeployed),
        );
      });

      test('ECO-04 a section with the money and the room buys a unit', () {
        expect(buy(soldier), const PreCheckPassed());
      });

      test('ECO-04 a price above the money is refused, the price itself '
          'is paid', () {
        expect(
          buy(soldier, holding: section(money: 99)),
          const PreCheckRefused(PreCheckRefusal.notEnoughMoney),
        );
        expect(
          buy(soldier, holding: section(money: 100)),
          isA<PreCheckPassed>(),
        );
      });

      test('ECO-04 UNIT-39 a section with as many units on the field as its '
          'cap has no room', () {
        expect(buy(soldier, own: owned(field: 4)), isA<PreCheckPassed>());
        expect(
          buy(soldier, own: owned(field: 5)),
          const PreCheckRefused(PreCheckRefusal.noRoom),
        );
      });

      test('ECO-04 UNIT-40 units in storage count toward the units a section '
          'may own, not toward its cap', () {
        expect(
          buy(soldier, own: owned(field: 4, stored: 5)),
          isA<PreCheckPassed>(),
        );
        expect(
          buy(soldier, own: owned(field: 4, stored: 6)),
          const PreCheckRefused(PreCheckRefusal.noRoom),
        );
      });

      test('UNIT-39 a carried unit is on the field; a prisoner is owned but '
          'not active', () {
        final carried = unit('c-1', place: UnitPlace.carried);
        final captive = unit('p-1', place: UnitPlace.prisoner);

        expect(
          buy(soldier, own: [...owned(field: 4), carried]),
          const PreCheckRefused(PreCheckRefusal.noRoom),
        );
        expect(
          buy(soldier, own: [...owned(field: 4), captive]),
          isA<PreCheckPassed>(),
        );
      });

      test('HQ-47 the guild camp counts in no cap and takes no room', () {
        const camp = RosterUnit(
          unitType: 'encampment',
          category: 'encampment',
          price: 500,
        );

        expect(
          buy(
            camp,
            own: [
              ...owned(field: 4),
              unit('e-1', type: 'encampment'),
            ],
          ),
          isA<PreCheckPassed>(),
        );
        expect(
          buy(
            soldier,
            own: [
              ...owned(field: 4),
              unit('e-1', type: 'encampment'),
            ],
          ),
          isA<PreCheckPassed>(),
        );
      });

      test('HQ-35 HQ-46 a locked section buys nothing until the lock ends', () {
        expect(
          buy(
            soldier,
            holding: section(lockedUntil: _now + const Duration(hours: 1)),
          ),
          const PreCheckRefused(PreCheckRefusal.sectionLocked),
        );
        expect(
          buy(soldier, holding: section(lockedUntil: _now)),
          isA<PreCheckPassed>(),
        );
      });

      test('HQ-36 HQ-46 an enemy the section sees within 20 m of the portal '
          'blocks the arrival; a friend, or one further, does not', () {
        expect(
          buy(soldier, seen: [enemy(x: 20, y: 0)]),
          const PreCheckRefused(PreCheckRefusal.arrivalBlocked),
        );
        expect(buy(soldier, seen: [enemy(x: 21, y: 0)]), isA<PreCheckPassed>());
        expect(
          buy(soldier, seen: [unit('u-9', x: 5, y: 0)]),
          isA<PreCheckPassed>(),
        );
        expect(
          buy(soldier, portal: null, seen: [enemy(x: 1, y: 0)]),
          isA<PreCheckPassed>(),
        );
      });

      test('HQ-46 the host order of refusals: room, lock, enemy, money', () {
        final locked = section(
          money: 0,
          lockedUntil: _now + const Duration(hours: 1),
        );
        final near = [enemy(x: 1, y: 0)];

        expect(
          buy(soldier, holding: locked, own: owned(field: 5), seen: near),
          const PreCheckRefused(PreCheckRefusal.noRoom),
        );
        expect(
          buy(soldier, holding: locked, seen: near),
          const PreCheckRefused(PreCheckRefusal.sectionLocked),
        );
        expect(
          buy(soldier, holding: section(money: 0), seen: near),
          const PreCheckRefused(PreCheckRefusal.arrivalBlocked),
        );
        expect(
          buy(soldier, holding: section(money: 0)),
          const PreCheckRefused(PreCheckRefusal.notEnoughMoney),
        );
      });

      test('COMBAT-27 a weapon needs the money only: no room, no lock', () {
        expect(
          check.buyWeapon(weapon: rifle, section: section(money: 100)),
          const PreCheckPassed(),
        );
        expect(
          check.buyWeapon(weapon: rifle, section: section(money: 99)),
          const PreCheckRefused(PreCheckRefusal.notEnoughMoney),
        );
      });
    });
  });
}
