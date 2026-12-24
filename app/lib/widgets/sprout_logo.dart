import 'package:flutter/material.dart';

import '../theme/theme.dart';

class SproutLogo extends StatelessWidget {
  const SproutLogo({super.key, this.size = 36, this.showName = false});

  final double size;
  final bool showName;

  @override
  Widget build(BuildContext context) {
    final mark = Icon(Icons.eco_rounded, size: size, color: SproutColors.leaf);
    if (!showName) {
      return mark;
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        mark,
        SizedBox(width: size * 0.18),
        Text(
          '词芽',
          style: TextStyle(
            fontSize: size * 0.72,
            fontWeight: FontWeight.w700,
            color: SproutColors.ink,
            letterSpacing: -0.5,
          ),
        ),
      ],
    );
  }
}
