import 'package:flutter/material.dart';

/// 캐릭터별로 끌 수 있는 준비·정리 단계, 사냥 중 채널 이동·부스터 사용, 거짓말 탐지기 자동 풀이. 키는 봇(mainAction preprocess/run_loop/postprocess,
/// intrAction 인터럽트)이 Start 의 skip 쿼리로 받는 이름이라 바꾸면 안 된다. 사냥터 입장은 항상 하므로 없다.
/// 탐지기를 끄면 봇이 풀지 않고 멈춘다(사람이 풀고 재개).
/// 시트에서는 그룹 → 묶음(title 이 비면 묶음 제목 없음) → 칩 순서로 보인다. toggle 그룹은 전체 OFF 스위치와 접기가 있다.
const runStepGroups = <({String name, bool toggle, List<({String title, Map<String, String> steps})> sections})>[
  (
    name: '시작 전 준비',
    toggle: true,
    sections: [
      (title: '일일 퀘스트', steps: {'arcane_quest': '아케인리버', 'daily_quest': '그란디스'}),
      (
        title: '자동 구매',
        steps: {
          'doping': '재획비',
          // 고농축·쿠폰은 뒤집힌 항목이라 기본 꺼짐 — 켜면 skip 에 들어가고 봇이 그때만 산다 (건의 #84)
          'doping_high_exp': '고농축 경험 비약',
          'doping_exp_coupon': '경험치 50% 쿠폰',
        },
      ),
      (
        title: '기타',
        steps: {
          // 봇은 skip 에 이 키가 있으면 저장값 대신 키세팅 창을 열어 다시 읽는다.
          // 다른 항목과 ON/OFF 감각을 맞추려고 앱에서만 뒤집어 보여준다 (_invertedSteps)
          'keymap_cache': '키세팅 새로 읽기',
          // 최대화돼 있으면 봇이 − 를 눌러 최소화한다 (건의 #87)
          'minimap': '미니맵 최소화',
          'luna_petite': '루나 쁘띠 펫 확인',
          'union_wealth': '유니온의 부',
          // 뒤집힌 항목이라 기본 꺼짐 — 솔 에르다(코어 강화 재료)를 다 부스터로 바꿔 버린다 (건의 #85)
          'hexa_booster': 'HEXA 부스터 변환',
          // 뒤집힌 항목이라 기본 꺼짐 — 동력석을 받고 수련을 시작한다. 이 키를 모르는 옛 봇은 그냥 무시한다 (건의 #136)
          'limit_training': '한계수련',
        },
      ),
    ],
  ),
  (
    name: '사냥 중',
    toggle: false,
    sections: [
      // 사냥 중 미니맵에 다른 사람이 보이면 채널을 옮긴다 (mainAction run_loop)
      // 부스터 사용: 퀵슬롯 개수를 보고 HEXA 먼저, 없으면 VIP 를 2분+0~30초마다 쓴다 (mainAction use_booster).
      // 끄면 skip 에 booster_use — 준비의 'HEXA 부스터 변환'(hexa_booster)과 따로다. intrAction 의 booster 인터럽트와 겹치지 않게 _use
      (title: '', steps: {'channel': '다른 사람 보이면 채널 이동', 'booster_use': 'HEXA·VIP 부스터 사용'}),
    ],
  ),
  (
    name: '끝나고 정리',
    toggle: true,
    sections: [
      (title: '', steps: {'union_coin': '유니온 코인', 'daily_gift': '데일리 기프트', 'event_daily': '이벤트 데일리', 'event_weekly': '이벤트 위클리'}),
    ],
  ),
  (
    name: '거짓말 탐지기',
    toggle: false,
    sections: [
      (
        title: '',
        steps: {
          'type': '캡차',
          'dongnama': '문장',
          'shape': '도형',
          'viol': '바이올렛',
          // quizSolver(LLM CLI)가 푼다. 켜 둬도 그 PC 에서 LLM 을 못 부르면 봇이 꺼진 것처럼 멈춘다
          'quizshow': '웹 퀴즈',
        },
      ),
    ],
  ),
];

/// skip 에 들어 있을 때 "켜짐" 인 항목. 봇 키 의미는 그대로 두고 앱 스위치만 뒤집는다
/// (keymap_cache 가 skip 에 있으면 봇이 키세팅을 새로 읽음 = "새로 읽기" ON).
/// doping_high_exp·doping_exp_coupon 은 skip 에 있으면 봇이 산다 — 기본(꺼짐)으로 모든 캐릭터가 사지 않게 뒤집었다.
/// hexa_booster 는 skip 에 있으면 봇이 솔 에르다를 바꾼다 — 기본(꺼짐)으로 모든 캐릭터가 바꾸지 않게 뒤집었다.
/// limit_training 은 skip 에 있으면 봇이 한계수련을 한다 — 기본(꺼짐)으로 두려고 뒤집었다.
const _invertedSteps = {'keymap_cache', 'doping_high_exp', 'doping_exp_coupon', 'hexa_booster', 'limit_training'};

Map<String, String> _groupSteps(({String name, bool toggle, List<({String title, Map<String, String> steps})> sections}) g) =>
    {for (final s in g.sections) ...s.steps};

/// [skip] 기준으로 기본값과 다른 단계만 (이름, 켜짐 여부) 로 — 스케줄 블록에 칩으로 보여줄 때 쓴다.
/// 뒤집힌 항목은 skip 에 있으면 켜짐, 나머지는 skip 에 있으면 꺼짐.
/// 기본값(평소 상태)인 항목은 칩에서 뺀다 — 켜진 것·꺼진 것을 칩 색으로 바로 구분한다.
bool _isStepOn(String key, List<String> skip) =>
    _invertedSteps.contains(key) ? skip.contains(key) : !skip.contains(key);

List<({String label, bool on})> runStepChips(List<String> skip) => [
      for (final g in runStepGroups)
        for (final e in _groupSteps(g).entries)
          // 기본값과 다른 것만: 기본은 뒤집힌 항목 OFF, 나머지 ON
          if (_isStepOn(e.key, skip) == _invertedSteps.contains(e.key))
            (label: e.value, on: _isStepOn(e.key, skip)),
    ];

/// [character] 의 준비·정리 단계 설정. 바꿀 때마다 끈 단계 목록을 [onChanged] 로 넘긴다
/// (저장 버튼 없이 바로 저장). 값은 Start 를 누를 때 봇에 넘어가므로, 돌고 있는 빌드에는 반영되지 않는다.
Future<void> showRunOptionsSheet(
  BuildContext context, {
  required String character,
  required List<String> skip,
  required ValueChanged<List<String>> onChanged,
}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
    ),
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.9),
      child: _RunOptionsSheet(
        character: character,
        skip: skip,
        onChanged: onChanged,
      ),
    ),
  );
}

class _RunOptionsSheet extends StatefulWidget {
  final String character;
  final List<String> skip;
  final ValueChanged<List<String>> onChanged;

  const _RunOptionsSheet({
    required this.character,
    required this.skip,
    required this.onChanged,
  });

  @override
  State<_RunOptionsSheet> createState() => _RunOptionsSheetState();
}

class _RunOptionsSheetState extends State<_RunOptionsSheet> {
  late final Set<String> _skip = widget.skip.toSet();
  final Set<String> _open = {}; // 펼친 그룹 이름. 처음엔 다 접혀 있고 요약 줄로 바꾼 것만 보인다

  /// 화면 값. 뒤집힌 항목은 skip 에 있어야 ON 이다.
  bool _isOn(String key) =>
      _invertedSteps.contains(key) ? _skip.contains(key) : !_skip.contains(key);

  /// 기본값과 다른가 (기본: 뒤집힌 항목은 OFF, 나머지는 ON)
  bool _changed(String key) => _isOn(key) == _invertedSteps.contains(key);

  void _setStep(String key, bool on) {
    if (on != _invertedSteps.contains(key)) {
      _skip.remove(key);
    } else {
      _skip.add(key);
    }
  }

  void _toggle(String key, bool on) {
    setState(() => _setStep(key, on));
    widget.onChanged(_skip.toList());
  }

  void _toggleGroup(Map<String, String> steps, bool on) {
    // 끄면 세부 항목을 모두 끄고(키매핑은 새로 읽기 꺼짐 = 저장값 사용),
    // 켜면 모두 기본 상태로 되돌린다 (뒤집힌 항목의 기본은 OFF)
    setState(() {
      for (final key in steps.keys) {
        _setStep(key, on && !_invertedSteps.contains(key));
      }
    });
    widget.onChanged(_skip.toList());
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: 32,
                height: 4,
                decoration: BoxDecoration(color: const Color(0xFFC4C6D0), borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.character, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Text('바꾼 값은 다음 Start 부터 적용', style: TextStyle(fontSize: 13, color: Colors.grey[700])),
                ],
              ),
            ),
            const SizedBox(height: 12),
            for (final g in runStepGroups) ...[
              _group(g),
              const SizedBox(height: 10),
            ],
          ],
        ),
      ),
    );
  }

  Widget _group(({String name, bool toggle, List<({String title, Map<String, String> steps})> sections}) g) {
    final steps = _groupSteps(g);
    final groupOn = steps.keys.any(_isOn);
    final onCount = steps.keys.where(_isOn).length;
    // 접기는 전체 스위치가 있는 그룹만. 사냥 중·탐지기는 칩이 몇 개 안 돼 늘 펼쳐 둔다
    final open = !g.toggle || _open.contains(g.name);
    final diff = [
      for (final e in steps.entries)
        if (_changed(e.key)) '${e.value} ${_isOn(e.key) ? '켜짐' : '꺼짐'}',
    ];
    const changedColor = Color(0xFF8B4A00);
    final summary = !groupOn
        ? '전체 꺼짐'
        : diff.isEmpty
            ? '기본값'
            : diff.join(', ');

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      child: Row(
        children: [
          if (g.toggle)
            AnimatedRotation(
              turns: open ? 0.25 : 0,
              duration: const Duration(milliseconds: 150),
              child: const Icon(Icons.chevron_right, size: 22, color: Color(0xFF44474E)),
            )
          else
            const SizedBox(width: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(TextSpan(children: [
                  TextSpan(text: g.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  TextSpan(text: '  $onCount/${steps.length}', style: TextStyle(fontSize: 13, color: Colors.grey[700])),
                ])),
                const SizedBox(height: 3),
                Text(
                  summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: !groupOn || diff.isNotEmpty ? changedColor : Colors.grey[700],
                  ),
                ),
              ],
            ),
          ),
          if (g.toggle)
            Switch(value: groupOn, onChanged: (on) => _toggleGroup(steps, on))
          else
            const SizedBox(height: 40),
        ],
      ),
    );

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xFFE0E2EC)),
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (g.toggle)
            InkWell(
              onTap: () => setState(() => open ? _open.remove(g.name) : _open.add(g.name)),
              child: header,
            )
          else
            header,
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(42, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final s in g.sections) ...[
                    if (s.title.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6, bottom: 6),
                        child: Text(
                          s.title,
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.grey[700]),
                        ),
                      ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final e in s.steps.entries)
                          FilterChip(
                            label: Text(e.value),
                            selected: _isOn(e.key),
                            // 그룹 전체 OFF 여도 막지 않는다 — 다 끈 상태에서 하나만 골라 켤 수 있게 (건의 #144)
                            onSelected: (on) => _toggle(e.key, on),
                          ),
                      ],
                    ),
                  ],
                  if (g.name == '거짓말 탐지기')
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text('꺼 둔 탐지기는 풀지 않고 봇이 멈춘다', style: TextStyle(fontSize: 12, color: Colors.grey[700])),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
