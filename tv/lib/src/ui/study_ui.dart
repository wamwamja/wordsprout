import 'dart:io';

import 'package:flutter/services.dart';

import 'material.dart';
import 'tv_ui.dart';

class StudyPicture extends StatelessWidget {
  const StudyPicture({
    super.key,
    required this.file,
    this.emoji,
    this.missingImage,
  });

  final File? file;
  final String? emoji;
  final Widget? missingImage;

  Widget _fallback() {
    if (emoji case final value?) {
      return Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(value, style: const TextStyle(fontSize: 152)),
        ),
      );
    }
    return missingImage ??
        const Center(
          child: Icon(
            Icons.image_not_supported_outlined,
            size: 44,
            color: TvColors.ink,
          ),
        );
  }

  @override
  Widget build(BuildContext context) {
    final image = file;
    if (image == null) return _fallback();
    return Center(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.file(
          image,
          fit: BoxFit.contain,
          cacheWidth: 1000,
          errorBuilder: (_, _, _) => _fallback(),
        ),
      ),
    );
  }
}

class StudyPage extends StatelessWidget {
  const StudyPage({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TvPage(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1120),
          child: child,
        ),
      ),
    );
  }
}

class StudyButton extends StatefulWidget {
  const StudyButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.primary = false,
    this.primaryColor = TvColors.primary,
    this.autofocus = false,
    this.focusNode,
    this.focusable = true,
    this.highlighted = false,
    this.compact = false,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool primary;
  final Color primaryColor;
  final bool autofocus;
  final FocusNode? focusNode;
  final bool focusable;
  final bool highlighted;
  final bool compact;
  final bool busy;

  @override
  State<StudyButton> createState() => _StudyButtonState();
}

class _StudyButtonState extends State<StudyButton> {
  bool _focused = false;

  void _activate() {
    if (!widget.busy) widget.onPressed?.call();
  }

  @override
  Widget build(BuildContext context) {
    final focused = _focused || widget.highlighted;
    final enabled = widget.onPressed != null;
    final filled = widget.primary && enabled;
    final foreground = filled ? TvColors.white : TvColors.ink;
    return Semantics(
      button: true,
      enabled: enabled && !widget.busy,
      selected: widget.focusable ? null : widget.highlighted,
      child: Focus(
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        canRequestFocus: enabled && widget.focusable,
        onFocusChange: (value) {
          if (mounted) setState(() => _focused = value);
        },
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent && isTvActivateKey(event.logicalKey)) {
            _activate();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled && !widget.busy ? _activate : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            constraints: BoxConstraints(minHeight: widget.compact ? 42 : 59),
            padding: EdgeInsets.symmetric(
              horizontal: widget.compact ? 15 : 22,
              vertical: widget.compact ? 7 : 11,
            ),
            decoration: BoxDecoration(
              color: filled ? widget.primaryColor : TvColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                width: 2,
                color: focused
                    ? TvColors.primaryDeep
                    : TvColors.inkFaint.withValues(alpha: 0.5),
              ),
              boxShadow: focused
                  ? const [BoxShadow(color: TvColors.focus, spreadRadius: 3)]
                  : const [],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.busy) ...[
                  SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: foreground,
                    ),
                  ),
                  const SizedBox(width: 10),
                ] else if (widget.icon case final icon?) ...[
                  Icon(icon, size: widget.compact ? 19 : 25, color: foreground),
                  const SizedBox(width: 9),
                ],
                Flexible(
                  child: Text(
                    widget.label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: enabled ? foreground : TvColors.inkSoft,
                      fontSize: widget.compact ? 18 : 25,
                      height: 1.15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<bool> showStudyConfirm(
  BuildContext context, {
  required String title,
  required String message,
  required String cancelLabel,
  required String confirmLabel,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => Dialog(
      backgroundColor: TvColors.surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(28),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 33,
                  fontWeight: FontWeight.w800,
                  color: TvColors.ink,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                message,
                style: const TextStyle(
                  fontSize: 21,
                  height: 1.4,
                  color: TvColors.inkSoft,
                ),
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 14,
                runSpacing: 12,
                children: [
                  StudyButton(
                    label: cancelLabel,
                    autofocus: true,
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                  StudyButton(
                    label: confirmLabel,
                    onPressed: () => Navigator.of(context).pop(true),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
  return result ?? false;
}
