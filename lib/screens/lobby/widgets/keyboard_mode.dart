import 'package:flutter/material.dart';

import 'package:weeing_app/screens/lobby/services/remote_input.dart';

/// 키보드 모드 — PC 자판 배치 그대로 (건의 #13, 시안 A).
///
/// 키에 손가락을 대면 PC 에 누름, 떼면 뗌을 보낸다 (트랙패드와 같은 [RemoteInput] 경로). 일반 키는 한 번에 하나만.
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

  // 누름·뗌을 보낸 순서대로 나가게 줄 세운다. 겹치면 뗌이 누름보다 먼저 가거나 Ctrl+C 바로 뒤의 a 가 Ctrl+A 가 될 수 있다
  Future<void> _queue = Future.value();

  // 지금 누르고 있는 일반 키와 같이 누른 조합키. 멀티입력은 없게 — 하나를 떼기 전엔 다른 키를 안 받는다 (건의 #45 관리자 지시)
  String? _held;
  List<String> _heldMods = const [];

  bool _isMod(String name) => name == 'left_ctrl' || name == 'left_shift' || name == 'left_alt';

  void _toggleMod(String name) {
    setState(() => _mods.contains(name) ? _mods.remove(name) : _mods.add(name));
  }

  /// 손가락을 댄 순간 누름만 보낸다. 떼는 건 손가락을 뗄 때 — 앱이 시간을 재지 않아 누른 만큼 눌린다 (건의 #45 관리자 지시).
  void _down(String name) {
    if (_held != null) return;
    final mods = _mods.toList();
    _held = name;
    _heldMods = mods;
    setState(_mods.clear);
    _queue = _queue.then((_) async {
      for (final m in mods) {
        await widget.input.pressKey(m);
      }
      await widget.input.pressKey(name);
    });
  }

  /// 손가락을 떼거나(밖으로 밀려나 취소돼도) 키를 떼고, 조합키를 거꾸로 뗀다.
  void _up(String name) {
    if (_held != name) return;
    final mods = _heldMods;
    _held = null;
    _heldMods = const [];
    _queue = _queue.then((_) async {
      await widget.input.releaseKey(name);
      for (final m in mods.reversed) {
        await widget.input.releaseKey(m);
      }
    });
  }

  @override
  void dispose() {
    // 누른 채로 키보드 화면이 닫히면 PC 에 키가 눌린 채 남지 않게 뗀다
    final held = _held;
    if (held != null) _up(held);
    super.dispose();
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
        // 조합키는 탭으로 켜고 끈다. 일반 키는 댈 때 누름, 뗄 때 뗌
        onTap: _isMod(k.name) ? () => _toggleMod(k.name) : null,
        onTapDown: _isMod(k.name) ? null : (_) => _down(k.name),
        onTapUp: _isMod(k.name) ? null : (_) => _up(k.name),
        onTapCancel: _isMod(k.name) ? null : () => _up(k.name),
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
