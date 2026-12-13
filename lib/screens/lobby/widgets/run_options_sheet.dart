import 'package:flutter/material.dart';

/// 캐릭터별로 끌 수 있는 준비·정리 단계, 사냥 중 채널 이동, 거짓말 탐지기 자동 풀이. 키는 봇(mainAction preprocess/run_loop/postprocess,
/// intrAction 인터럽트)이 Start 의 skip 쿼리로 받는 이름이라 바꾸면 안 된다. 사냥터 입장은 항상 하므로 없다.
/// 탐지기를 끄면 봇이 풀지 않고 멈춘다(사람이 풀고 재개).
const runStepGroups = <String, Map<String, String>>{
  'preprocess': {
    // 봇은 skip 에 이 키가 있으면 저장값 대신 키세팅 창을 열어 다시 읽는다.
    // 다른 항목과 ON/OFF 감각을 맞추려고 앱에서만 뒤집어 보여준다 (_invertedSteps)
    'keymap_cache': '키세팅 새로 읽기',
    'luna_petite': '루나 쁘띠 펫 확인',
    'arcane_quest': '일퀘 (아케인리버)',
    'daily_quest': '일퀘 (그란디스)',
    'doping': '재획비 자동구매',
    // 고농축·쿠폰은 뒤집힌 항목이라 기본 꺼짐 — 켜면 skip 에 들어가고 봇이 그때만 산다 (건의 #84)
    'doping_high_exp': '고농축 경험 비약 자동구매',
    'doping_exp_coupon': '경험치 50% 쿠폰 자동구매',
    'artifact': '아티팩트 연장',
    'union_wealth': '유니온의 부',
    // 뒤집힌 항목이라 기본 꺼짐 — 솔 에르다(코어 강화 재료)를 다 부스터로 바꿔 버린다 (건의 #85)
    'hexa_booster': 'HEXA 부스터 변환',
  },
  'running': {
    // 사냥 중 미니맵에 다른 사람이 보이면 채널을 옮긴다 (mainAction run_loop)
    'channel': '채널 이동 (다른 사람 보이면)',
  },
  'postprocess': {
    'union_coin': '유니온 코인',
    'daily_gift': '데일리 기프트',
    'event_daily': '이벤트 데일리',
  },
  'interrupt': {
    'type': '탐지기 자동 풀이 (캡차 입력)',
    'dongnama': '탐지기 자동 풀이 (올바른 문장)',
    'shape': '탐지기 자동 풀이 (도형)',
    'viol': '탐지기 자동 풀이 (바이올렛)',
    // quizSolver(LLM CLI)가 푼다. 켜 둬도 그 PC 에서 LLM 을 못 부르면 봇이 꺼진 것처럼 멈춘다
    'quizshow': '탐지기 자동 풀이 (웹 퀴즈)',
  },
};

/// skip 에 들어 있을 때 "켜짐" 인 항목. 봇 키 의미는 그대로 두고 앱 스위치만 뒤집는다
/// (keymap_cache 가 skip 에 있으면 봇이 키세팅을 새로 읽음 = "새로 읽기" ON).
/// doping_high_exp·doping_exp_coupon 은 skip 에 있으면 봇이 산다 — 기본(꺼짐)으로 모든 캐릭터가 사지 않게 뒤집었다.
/// hexa_booster 는 skip 에 있으면 봇이 솔 에르다를 바꾼다 — 기본(꺼짐)으로 모든 캐릭터가 바꾸지 않게 뒤집었다.
const _invertedSteps = {'keymap_cache', 'doping_high_exp', 'doping_exp_coupon', 'hexa_booster'};

/// 그룹 전체 OFF 스위치를 다는 그룹
const _groupToggleGroups = {'preprocess', 'postprocess'};

/// [skip] 에 든 단계의 이름 — 로비에 "꺼짐: …" 으로 보여줄 때 쓴다.
/// 뒤집힌 항목은 skip 에 있으면 오히려 켜진 것이라 "켜짐" 을 붙여 보여준다
/// (기본값인 꺼짐 상태는 평소 상태라 굳이 보여주지 않는다).
List<String> runStepLabels(List<String> skip) => [
      for (final steps in runStepGroups.values)
        for (final e in steps.entries)
          if (skip.contains(e.key))
            _invertedSteps.contains(e.key) ? '${e.value} 켜짐' : e.value,
    ];

/// [character] 의 준비·정리 단계 스위치. 바꿀 때마다 끈 단계 목록을 [onChanged] 로 넘긴다
/// (저장 버튼 없이 바로 저장). 값은 Start 를 누를 때 봇에 넘어가므로, 돌고 있는 빌드에는 반영되지 않는다.
Future<void> showRunOptionsSheet(
  BuildContext context, {
  required String character,
  required List<String> skip,
  required ValueChanged<List<String>> onChanged,
}) {
  return showModalBottomSheet(
    context: context,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
    ),
    builder: (_) => _RunOptionsSheet(
      character: character,
      skip: skip,
      onChanged: onChanged,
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

  /// 화면 스위치 값. 뒤집힌 항목은 skip 에 있어야 ON 이다.
  bool _isOn(String key) =>
      _invertedSteps.contains(key) ? _skip.contains(key) : !_skip.contains(key);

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

  /// 그룹의 세부 항목이 전부 꺼져 있으면 그룹 OFF 로 본다 (따로 저장하지 않고 skip 으로 판단)
  bool _groupOn(Map<String, String> steps) => steps.keys.any(_isOn);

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
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.character,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              '끈 단계는 다음 Start 부터 건너뛴다 (탐지기는 끄면 풀지 않고 멈춘다)',
              style: TextStyle(fontSize: 13, color: Colors.grey[600]),
            ),
            for (final group in runStepGroups.entries) ...[
              const SizedBox(height: 12),
              const Divider(height: 1),
              const SizedBox(height: 12),
              if (_groupToggleGroups.contains(group.key))
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(
                    '${group.key} 전체',
                    style: TextStyle(fontSize: 13, color: Colors.grey[700]),
                  ),
                  value: _groupOn(group.value),
                  onChanged: (on) => _toggleGroup(group.value, on),
                )
              else
                Text(
                  group.key,
                  style: TextStyle(fontSize: 13, color: Colors.grey[700]),
                ),
              for (final step in group.value.entries)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(step.value, style: const TextStyle(fontSize: 15)),
                  value: _isOn(step.key),
                  // 그룹 전체 OFF 면 세부 항목은 회색으로 막는다
                  onChanged: _groupToggleGroups.contains(group.key) &&
                          !_groupOn(group.value)
                      ? null
                      : (on) => _toggle(step.key, on),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
