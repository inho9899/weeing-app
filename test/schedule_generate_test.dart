import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:weeing_app/screens/schedule/models/schedule_plan.dart';

/// generateRandomPlan 의 뼈대가 시드를 바꿔도 깨지지 않는지 본다.
/// 로그인(캐릭1)? - [사이클(캐릭1) - 로그아웃 - 로그인(캐릭2) - 사이클(캐릭2)] - 로그아웃? + 단계 사이 대기(50%, 5~30분).
void main() {
  const builds = {'A': ['Adele_1', 'Adele_2'], 'B': ['Lete_2'], 'C': ['Zero_3']};
  const skips = {'A': ['doping'], 'B': <String>[]};

  List<ScheduleBlock> withoutWaits(SchedulePlan p) => p.blocks.where((b) => b.type != ScheduleBlock.wait).toList();

  test('캐릭터 둘 이상: 필수 뼈대가 항상 있고 양끝만 다르다', () {
    final sawBuildsOfA = <String>{};
    var sawLeadingLogin = false, sawNoLeadingLogin = false, sawTrailingLogout = false, sawNoTrailingLogout = false, sawWait = false;
    for (var seed = 0; seed < 300; seed++) {
      final plan = generateRandomPlan(start: '09:00', characters: ['A', 'B', 'C'], builds: builds, skips: skips, random: Random(seed));
      expect(plan.start, '09:00');
      final core = withoutWaits(plan);

      // 양끝 선택 항목을 떼어 낸다
      var i = 0;
      if (core[i].type == ScheduleBlock.login) {
        sawLeadingLogin = true;
        i++;
      } else {
        sawNoLeadingLogin = true;
      }
      final c1 = core[i];
      expect(c1.type, ScheduleBlock.cycle);
      expect(core[i + 1].type, ScheduleBlock.logout);
      expect(core[i + 2].type, ScheduleBlock.login);
      final c2 = core[i + 3];
      expect(c2.type, ScheduleBlock.cycle);
      expect(c2.character, isNot(c1.character), reason: '같은 캐릭터를 두 번 쓰면 안 된다');
      expect(core[i + 2].account, c2.character, reason: '둘째 로그인은 둘째 캐릭터의 계정');
      if (i == 1) expect(core[0].account, c1.character, reason: '첫 로그인은 첫 캐릭터의 계정');

      final rest = core.sublist(i + 4);
      if (rest.isEmpty) {
        sawNoTrailingLogout = true;
      } else {
        sawTrailingLogout = true;
        expect(rest.length, 1);
        expect(rest.single.type, ScheduleBlock.logout);
      }

      // 사이클 블록은 빌드·끈 단계를 그대로 받고 기본 10 사이클
      for (final c in [c1, c2]) {
        expect(builds[c.character], contains(c.build), reason: '그 캐릭터에 걸린 빌드 중 하나');
        if (c.character == 'A') sawBuildsOfA.add(c.build);
        expect(c.skip, skips[c.character] ?? <String>[]);
        expect(c.cycles, 10);
      }

      // 대기는 양끝에 없고, 연달아 없고, 5~30분 5분 단위
      final blocks = plan.blocks;
      expect(blocks.first.type, isNot(ScheduleBlock.wait));
      expect(blocks.last.type, isNot(ScheduleBlock.wait));
      for (var k = 0; k < blocks.length; k++) {
        if (blocks[k].type != ScheduleBlock.wait) continue;
        sawWait = true;
        expect(blocks[k].until, '');
        expect(blocks[k].minutes % 5, 0);
        expect(blocks[k].minutes, inInclusiveRange(5, 30));
        expect(blocks[k + 1].type, isNot(ScheduleBlock.wait));
      }
      expect(plan.toJson()['blocks'], isA<List>()); // 프록시로 보낼 수 있는 모양
    }
    expect(sawLeadingLogin && sawNoLeadingLogin, isTrue, reason: '앞 로그인이 있을 때도 없을 때도 나와야 한다');
    expect(sawTrailingLogout && sawNoTrailingLogout, isTrue, reason: '뒤 로그아웃이 있을 때도 없을 때도 나와야 한다');
    expect(sawWait, isTrue);
    expect(sawBuildsOfA, {'Adele_1', 'Adele_2'}, reason: '빌드가 여럿이면 어느 것이든 뽑힌다');
  });

  test('캐릭터 하나: 뼈대는 사이클 하나', () {
    for (var seed = 0; seed < 50; seed++) {
      final plan = generateRandomPlan(start: '10:30', characters: ['A'], builds: builds, random: Random(seed));
      final core = withoutWaits(plan);
      final cycles = core.where((b) => b.type == ScheduleBlock.cycle).toList();
      expect(cycles.length, 1);
      expect(cycles.single.character, 'A');
      expect(core.where((b) => b.type == ScheduleBlock.login).length, lessThanOrEqualTo(1));
      expect(core.where((b) => b.type == ScheduleBlock.logout).length, lessThanOrEqualTo(1));
      expect(plan.start, '10:30');
    }
  });

  test('캐릭터 없음: 빈 계획', () {
    final plan = generateRandomPlan(start: '09:00', characters: const [], builds: const {});
    expect(plan.blocks, isEmpty);
  });
}
