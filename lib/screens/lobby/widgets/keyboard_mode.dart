import 'package:flutter/material.dart';

import 'package:weeing_app/screens/lobby/services/remote_input.dart';

/// 키보드 모드 — PC 자판 배치 그대로 (건의 #13, 시안 A).
///
/// 키를 누르면 PC 에 누름 → 뗌을 보낸다 (트랙패드와 같은 [RemoteInput] 경로).
/// Ctrl·Shift·Alt 는 한 번 누르면 켜져 있다가 다음 키와 함께 나간다 — Alt 를 켜고 F4 를 누르면 창 닫기.
/// 방향키는 칸 너비를 고정해, 화면이 좁아도 ↑ 아래 ← ↓ → 모양이 깨지지 않게 한다.
class KeyboardMode extends StatefulWidget {
  final RemoteInput input;

  const KeyboardMode({super.key, required this.input});

  @override
  State<KeyboardMode> createState() => _KeyboardModeState();
}

/// 키 한 칸: 보이는 글자, inputHandler 키 이름(utils/common/classes.py 의 key), 줄 안에서 차지할 너비 비율.
class _Key {
  final String label;
  final String name;
  final double flex;

  const _Key(this.label, this.name, [this.flex = 1]);
}

class _KeyboardModeState extends State<KeyboardMode> {
  // 켜 둔 Ctrl·Shift·Alt. PC 에는 아직 안 보냈고, 다음 키를 누를 때 같이 나간다
  final Set<String> _mods = {};

  // 키 하나의 누름~뗌이 끝난 뒤에 다음 키가 나가게 줄 세운다. 겹치면 Ctrl+C 바로 뒤의 a 가 Ctrl+A 가 될 수 있다
  Future<void> _queue = Future.value();

  bool _isMod(String name) => name == 'left_ctrl' || name == 'left_shift' || name == 'left_alt';

  void _tap(String name) {
    if (_isMod(name)) {
      setState(() => _mods.contains(name) ? _mods.remove(name) : _mods.add(name));
      return;
    }
    final mods = _mods.toList();
    setState(_mods.clear);
    _queue = _queue.then((_) => _send(mods, name));
  }

  /// 조합키를 먼저 누르고, 키를 잠깐 눌렀다 떼고, 조합키를 거꾸로 뗀다.
  /// 누름과 뗌 사이를 50ms 띄운다 — 바로 떼면 게임이 너무 짧은 입력을 놓칠 수 있다.
  Future<void> _send(List<String> mods, String name) async {
    for (final m in mods) {
      await widget.input.pressKey(m);
    }
    await widget.input.pressKey(name);
    await Future.delayed(const Duration(milliseconds: 50));
    await widget.input.releaseKey(name);
    for (final m in mods.reversed) {
      await widget.input.releaseKey(m);
    }
  }

  List<_Key> _chars(String s) {
    const sym = {
      '`': 'backtick', '-': 'num_minus', '=': 'num_equal', '[': 'left_bracket', ']': 'right_bracket',
      ';': 'semicolon', "'": 'quote', ',': 'comma', '.': 'period', '/': 'slash',
    };
    return [
      for (final c in s.split(''))
        _Key(c, sym[c] ?? (RegExp(r'\d').hasMatch(c) ? 'num$c' : c)),
    ];
  }

  Widget _key(_Key k, double height) {
    final on = _mods.contains(k.name);
    final color = on
        ? const Color(0xFF3B82F6)
        : (k.label.length > 1 ? const Color(0xFFE6E6E9) : Colors.white);
    return Material(
      color: color,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: const BorderSide(color: Color(0xFFCFCFD4)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => _tap(k.name),
        child: SizedBox(
          height: height,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  k.label,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: k.label.length > 2 ? 11 : 14,
                    color: on ? Colors.white : const Color(0xFF1F1F1F),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(List<_Key> keys, double height) {
    return Row(
      children: [
        for (var i = 0; i < keys.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          Expanded(flex: (keys[i].flex * 10).round(), child: _key(keys[i], height)),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = [
      [const _Key('Esc', 'esc'), for (var i = 1; i <= 12; i++) _Key('F$i', 'f$i')],
      [..._chars('`1234567890-='), const _Key('⌫', 'backspace', 1.6)],
      [const _Key('Tab', 'tab', 1.5), ..._chars('qwertyuiop[]')],
      [const _Key('Caps', 'capslock', 1.8), ..._chars("asdfghjkl;'"), const _Key('Enter', 'enter', 1.8)],
      [const _Key('Shift', 'left_shift', 2.2), ..._chars('zxcvbnm,./')],
    ];
    // 방향키 왼쪽 두 줄 — 실제 자판에서 방향키 위에 있는 키들과 Ctrl·Alt·Space
    final lower = [
      const [_Key('Ins', 'insert'), _Key('Del', 'delete'), _Key('Home', 'home'), _Key('End', 'end'), _Key('PgUp', 'pageup'), _Key('PgDn', 'pagedown')],
      const [_Key('Ctrl', 'left_ctrl', 1.3), _Key('Alt', 'left_alt', 1.3), _Key('Space', 'space', 3.4)],
    ];

    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 8, offset: const Offset(0, 2)),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 줄 7개(위 5줄 + 아래 2줄)를 남은 높이에 맞춘다. 화면이 커도 한 칸이 44 를 넘지 않게
          final h = ((constraints.maxHeight - 6 * 5) / 7).clamp(24.0, 44.0);
          final arrowW = (constraints.maxWidth * 0.11).clamp(36.0, 48.0);
          Widget arrow(_Key k) => SizedBox(width: arrowW, child: _key(k, h));
          return Column(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              for (final r in rows) ...[_row(r, h), const SizedBox(height: 5)],
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      children: [_row(lower[0], h), const SizedBox(height: 5), _row(lower[1], h)],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    children: [
                      arrow(const _Key('↑', 'up')),
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          arrow(const _Key('←', 'left')),
                          const SizedBox(width: 4),
                          arrow(const _Key('↓', 'down')),
                          const SizedBox(width: 4),
                          arrow(const _Key('→', 'right')),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
