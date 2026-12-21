import 'dart:math' as math;

import 'package:flutter/material.dart';

/// PC 의 지금 상태. 로비 화면 전체 테두리 색·돌아가는 속도로 보여준다 (건의 #74 — 눌러도 먹혔는지 몰랐음).
enum LobbyRunState {
  /// 빌드 없음
  off,

  /// 시작 시각을 기다리거나 키맵을 읽는 중 (mainAction status starting)
  waiting,

  /// 사냥 중 (인터럽트 없음)
  running,

  /// 룬·거탐·일시정지 등 인터럽트 처리 중 (intrAction status running)
  interrupt,

  /// 마지막 시작이 실패함 (mainAction last_error)
  failed,
}

extension LobbyRunStateLook on LobbyRunState {
  Color get color => switch (this) {
        LobbyRunState.off => Colors.grey,
        LobbyRunState.waiting => Colors.blue,
        LobbyRunState.running => Colors.green,
        LobbyRunState.interrupt => Colors.orange,
        LobbyRunState.failed => Colors.red,
      };

  String get label => switch (this) {
        LobbyRunState.off => '꺼짐',
        LobbyRunState.waiting => '예약 대기',
        LobbyRunState.running => '사냥 중',
        LobbyRunState.interrupt => '인터럽트 처리 중',
        LobbyRunState.failed => '시작 실패',
      };

  /// 한 바퀴 도는 시간. null 이면 안 돈다 (꺼짐·실패).
  Duration? get period => switch (this) {
        LobbyRunState.waiting => const Duration(milliseconds: 3000),
        LobbyRunState.running => const Duration(milliseconds: 1500),
        LobbyRunState.interrupt => const Duration(milliseconds: 600),
        _ => null,
      };
}

class LobbyControls extends StatelessWidget {
  final List<String> builds;
  final String currentMap;
  final ValueChanged<String?> onMapChanged;
  final VoidCallback onStart;
  final VoidCallback onPause;

  /// 긴급탈출(마을로 가고 사냥 종료). 확인 창은 부르는 쪽이 띄운다.
  final VoidCallback onEscape;
  final Widget cycle;
  final Widget startTime;

  /// builds의 값(선택/식별에 쓰는 값) → 실제로 보여줄 텍스트.
  /// 없는 항목은 값 그대로 표시한다 (예: "캐릭터명 - 빌드명" 라벨용).
  final Map<String, String>? itemLabels;

  /// currentMap이 비어있을 때(실행 중도 아니고 선택도 안 됐을 때) 보여줄 안내 문구.
  final String? hint;

  /// 드롭다운 옆 톱니 — 선택한 캐릭터의 준비·정리 단계 설정. null 이면 비활성
  /// (캐릭터를 안 골랐거나, 표시값이 캐릭터가 아니라 빌드명일 때).
  final VoidCallback? onOptionsTap;

  /// 버튼 아래 상태 글자로 보여줄 PC 상태 (테두리는 화면 전체에 LobbyRunStateBorder 로).
  final LobbyRunState runState;

  /// 시작 시각을 기다리는 예약의 시각("08:00"). 있으면 Start·Escape 자리에 예약 변경·예약 취소를 띄운다 (건의 #88).
  /// 예약이 없거나, 예약 취소를 모르는 옛 mainAction 이면 null — 버튼은 원래대로다.
  final String? reservedTime;
  final VoidCallback onChangeReserve;
  final VoidCallback onCancelReserve;

  const LobbyControls({
    super.key,
    required this.builds,
    required this.currentMap,
    required this.onMapChanged,
    required this.onStart,
    required this.onPause,
    required this.onEscape,
    required this.onChangeReserve,
    required this.onCancelReserve,
    this.reservedTime,
    required this.cycle,
    required this.startTime,
    this.itemLabels,
    this.hint,
    this.onOptionsTap,
    this.runState = LobbyRunState.off,
  });

  @override
  Widget build(BuildContext context) {
    const darkGrey = Color(0xFF5A5A5A);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: _dropdown(darkGrey)),
            const SizedBox(width: 8),
            SizedBox(
              width: 48,
              height: 48,
              child: Material(
                color: onOptionsTap == null ? Colors.grey[400] : darkGrey,
                borderRadius: BorderRadius.circular(6),
                child: IconButton(
                  icon: const Icon(Icons.settings, color: Colors.white),
                  tooltip: 'preprocess·postprocess·interrupt',
                  onPressed: onOptionsTap,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        // 상태 테두리는 버튼이 아니라 로비 화면 전체에 두른다 (LobbyRunStateBorder, 건의 #74 — 버튼만 돌면 잘 안 보임)
        Row(
          children: [
            Expanded(
              child: reservedTime == null
                  ? _greyButton(label: 'Start', onTap: onStart)
                  : _greyButton(label: '예약 변경', onTap: onChangeReserve),
            ),
            const SizedBox(width: 12),
            Expanded(child: _greyButton(label: 'Pause', onTap: onPause)),
            const SizedBox(width: 12),
            Expanded(
              child: _greyButton(
                label: reservedTime == null ? 'Escape' : '예약 취소',
                onTap: reservedTime == null ? onEscape : onCancelReserve,
                color: const Color(0xFFB23B3B),   // 사냥을 끝내는 버튼이라 다른 둘과 구분한다
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Icon(Icons.circle, size: 10, color: runState.color),
            const SizedBox(width: 6),
            Text(
              reservedTime == null ? runState.label : '${runState.label} $reservedTime',
              style: TextStyle(fontSize: 13, color: runState.color, fontWeight: FontWeight.w600),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: cycle),
            const SizedBox(width: 8),
            Expanded(child: startTime),
          ],
        ),
      ],
    );
  }

  Widget _dropdown(Color darkGrey) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: darkGrey,
        borderRadius: BorderRadius.circular(6),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: currentMap.isNotEmpty ? currentMap : null,
          hint: hint == null
              ? null
              : Text(
                  hint!,
                  style: TextStyle(color: Colors.grey[400]),
                  overflow: TextOverflow.ellipsis,
                ),
          isExpanded: true,
          dropdownColor: Colors.grey[850],
          iconEnabledColor: Colors.white,
          style: const TextStyle(color: Colors.white),
          items: builds
              .map(
                (b) => DropdownMenuItem(
                  value: b,
                  child: Text(
                    itemLabels?[b] ?? b,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              )
              .toList(),
          onChanged: onMapChanged,
        ),
      ),
    );
  }

  Widget _greyButton({
    required String label,
    required VoidCallback onTap,
    Color color = const Color(0xFF757575),
  }) {
    return SizedBox(
      height: 44,
      child: ElevatedButton(
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
          ),
          padding: EdgeInsets.zero,
        ),
        onPressed: onTap,
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

/// 화면 전체 둘레의 상태 테두리 (건의 #74 — 버튼에서만 돌면 잘 안 보여서 화면 가장자리로 옮김).
/// 돌 때는 한쪽만 진한 그라데이션을 돌리고, 실패면 멈춘 채 깜빡이고,
/// 꺼짐이면 옅은 회색 테두리만 둔다. 터치는 막지 않도록 child 위에 선만 그린다.
class LobbyRunStateBorder extends StatefulWidget {
  final LobbyRunState state;
  final Widget child;

  const LobbyRunStateBorder({super.key, required this.state, required this.child});

  @override
  State<LobbyRunStateBorder> createState() => _LobbyRunStateBorderState();
}

class _LobbyRunStateBorderState extends State<LobbyRunStateBorder> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(vsync: this);

  @override
  void initState() {
    super.initState();
    _apply();
  }

  @override
  void didUpdateWidget(covariant LobbyRunStateBorder oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 1초 폴링마다 같은 상태로 다시 그려지므로, 상태가 바뀔 때만 애니메이션을 다시 건다
    if (oldWidget.state != widget.state) _apply();
  }

  void _apply() {
    _ctrl.stop();
    final period = widget.state.period;
    if (period != null) {
      _ctrl.duration = period;
      _ctrl.repeat();
    } else if (widget.state == LobbyRunState.failed) {
      _ctrl.duration = const Duration(milliseconds: 600);
      _ctrl.repeat(reverse: true);
    } else {
      _ctrl.value = 0;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 테두리만 매 프레임 다시 그리고 화면(영상 등)은 다시 그리지 않게 RepaintBoundary 로 나눈다
    return CustomPaint(
      foregroundPainter: _RunStateBorderPainter(state: widget.state, anim: _ctrl),
      child: RepaintBoundary(child: widget.child),
    );
  }
}

class _RunStateBorderPainter extends CustomPainter {
  final LobbyRunState state;
  final Animation<double> anim;

  _RunStateBorderPainter({required this.state, required this.anim}) : super(repaint: anim);

  @override
  void paint(Canvas canvas, Size size) {
    const width = 5.0;
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect.deflate(width / 2), const Radius.circular(14));
    final color = state.color;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    if (state.period != null) {
      paint.shader = SweepGradient(
        colors: [color.withValues(alpha: 0.05), color, color.withValues(alpha: 0.05)],
        stops: const [0.0, 0.5, 1.0],
        transform: GradientRotation(anim.value * 2 * math.pi),
      ).createShader(rect);
    } else if (state == LobbyRunState.failed) {
      paint.color = color.withValues(alpha: 0.25 + 0.75 * anim.value);
    } else {
      paint.color = color.withValues(alpha: 0.3);
    }
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _RunStateBorderPainter old) => old.state != state || old.anim != anim;
}
