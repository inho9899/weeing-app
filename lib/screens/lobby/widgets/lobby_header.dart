import 'package:flutter/material.dart';

class LobbyHeader extends StatelessWidget {
  final String hostText;
  final VoidCallback onInfoTap;
  // 우상단에 둘 위젯 (영상 on/off 토글 등, 건의 #102). 웹 화면처럼 맨 오른쪽에 붙는다.
  final Widget? trailing;

  const LobbyHeader({
    super.key,
    required this.hostText,
    required this.onInfoTap,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          hostText,
          style: const TextStyle(
            color: Colors.red,
            fontSize: 18,
            fontWeight: FontWeight.w600,
          ),
        ),
        const Spacer(),
        IconButton(
          onPressed: onInfoTap,
          icon: const Icon(Icons.info_outline),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 4),
          trailing!,
        ],
      ],
    );
  }
}
