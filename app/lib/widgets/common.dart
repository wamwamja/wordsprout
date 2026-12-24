import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../theme/theme.dart';

class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar({
    super.key,
    required this.profile,
    this.size = 48,
    this.showRing = false,
  });

  final Profile profile;
  final double size;
  final bool showRing;

  @override
  Widget build(BuildContext context) {
    final colors = profileColorsForAvatar(profile.avatar);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: colors[0],
        shape: BoxShape.circle,
        border: showRing
            ? Border.all(color: colors[1], width: 2.5)
            : Border.all(color: Colors.white, width: 1.5),
        boxShadow: [
          BoxShadow(
            color: colors[1].withValues(alpha: 0.18),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: Text(
        profile.avatar,
        style: TextStyle(fontSize: size * 0.48),
      ),
    );
  }
}

class StageBadge extends StatelessWidget {
  const StageBadge({super.key, required this.stage, this.paused = false});

  final String stage;
  final bool paused;

  @override
  Widget build(BuildContext context) {
    final label = paused ? '休息中' : stageLabel(stage);
    final icon = paused ? '💤' : stageEmoji(stage);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.86),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: SproutColors.border),
      ),
      child: Text(
        '$icon $label',
        style: const TextStyle(
          fontSize: 11,
          color: SproutColors.inkSoft,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle({
    super.key,
    required this.title,
    this.action,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleLarge),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(subtitle!,
                    style: Theme.of(context).textTheme.bodyMedium),
              ],
            ],
          ),
        ),
        if (action != null) action!,
      ],
    );
  }
}

class EmptyHint extends StatelessWidget {
  const EmptyHint({
    super.key,
    required this.emoji,
    required this.title,
    this.body,
    this.action,
  });

  final String emoji;
  final String title;
  final String? body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(emoji, style: const TextStyle(fontSize: 52)),
              const SizedBox(height: 18),
              Text(title,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall),
              if (body != null) ...[
                const SizedBox(height: 10),
                Text(body!, textAlign: TextAlign.center),
              ],
              if (action != null) ...[
                const SizedBox(height: 24),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class SoftCard extends StatelessWidget {
  const SoftCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(22),
    this.color,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? SproutColors.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: SproutColors.border),
        boxShadow: [
          BoxShadow(
            color: SproutColors.ink.withValues(alpha: 0.035),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: child,
    );
  }
}

class HoldToOpen extends StatefulWidget {
  const HoldToOpen({
    super.key,
    required this.child,
    required this.onOpened,
    this.duration = const Duration(seconds: 2),
  });

  final Widget child;
  final VoidCallback onOpened;
  final Duration duration;

  @override
  State<HoldToOpen> createState() => _HoldToOpenState();
}

class _HoldToOpenState extends State<HoldToOpen> {
  Timer? _timer;
  bool _holding = false;
  bool _focused = false;
  final FocusNode _focusNode = FocusNode(debugLabel: 'parent-gate');

  void _start() {
    if (_holding) {
      return;
    }
    setState(() => _holding = true);
    _timer?.cancel();
    _timer = Timer(widget.duration, () {
      if (!mounted) {
        return;
      }
      setState(() => _holding = false);
      widget.onOpened();
    });
  }

  void _cancel() {
    _timer?.cancel();
    _timer = null;
    if (_holding && mounted) {
      setState(() => _holding = false);
    }
  }

  /// Product design 6.6: after focusing with the keyboard, holding Space or
  /// Enter for two seconds opens the parent area just like a pointer hold.
  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final isConfirm = key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    if (!isConfirm) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      _start();
    } else if (event is KeyUpEvent) {
      _cancel();
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '家长区',
      hint: '按住两秒，或用键盘按住空格或回车',
      // Screen readers cannot hold a pointer; expose the same action directly.
      onLongPress: widget.onOpened,
      child: Focus(
        focusNode: _focusNode,
        onFocusChange: (value) => setState(() => _focused = value),
        onKeyEvent: _handleKeyEvent,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _start(),
          onTapUp: (_) => _cancel(),
          onTapCancel: _cancel,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(26),
              border: _focused
                  ? Border.all(color: SproutColors.leaf, width: 2)
                  : null,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                widget.child,
                if (_holding) ...[
                  Positioned.fill(
                    child: IgnorePointer(
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: 1),
                        duration: widget.duration,
                        builder: (context, value, child) => CircularProgressIndicator(
                          value: value,
                          strokeWidth: 2.5,
                          color: SproutColors.leaf,
                          backgroundColor: SproutColors.leafWash,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
