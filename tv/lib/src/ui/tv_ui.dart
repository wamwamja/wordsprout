import 'dart:math' as math;

import 'material.dart';
import 'package:flutter/services.dart';

/// 10-foot 视觉：暖色底、深棕字、高对比焦点环。
class TvColors {
  TvColors._();

  static const background = Color(0xFFFFF3E2);
  static const backgroundDeep = Color(0xFFFFE5C2);
  static const surface = Color(0xFFFFFBF2);
  static const surfaceAlt = Color(0xFFFFEDD2);
  static const ink = Color(0xFF3A2515);
  static const inkSoft = Color(0xFF6E4E35);
  static const inkFaint = Color(0xFF9B7B61);
  static const primary = Color(0xFFC24E0E);
  static const primaryDeep = Color(0xFF8F3606);
  static const focus = Color(0xFFFF8F00);
  static const green = Color(0xFF2E6B30);
  static const greenSoft = Color(0xFFE3F0DA);
  static const red = Color(0xFFAE2A1E);
  static const redSoft = Color(0xFFFFE4DF);
  static const amber = Color(0xFF7A4E00);
  static const amberSoft = Color(0xFFFFEBC2);
  static const hintBackground = Color(0xFF33200F);
  static const hintText = Color(0xFFFFE7C2);
  static const white = Color(0xFFFFFFFF);
}

class TvText {
  TvText._();

  static const TextStyle display = TextStyle(
    fontSize: 112,
    height: 1.02,
    fontWeight: FontWeight.w900,
    color: TvColors.ink,
    letterSpacing: 2,
  );

  static const TextStyle code = TextStyle(
    fontSize: 128,
    height: 1.0,
    fontWeight: FontWeight.w900,
    color: TvColors.ink,
    letterSpacing: 10,
    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
  );

  static const TextStyle word = TextStyle(
    fontSize: 96,
    height: 1.04,
    fontWeight: FontWeight.w900,
    color: TvColors.ink,
  );

  static const TextStyle title = TextStyle(
    fontSize: 56,
    height: 1.15,
    fontWeight: FontWeight.w800,
    color: TvColors.ink,
  );

  static const TextStyle heading = TextStyle(
    fontSize: 40,
    height: 1.2,
    fontWeight: FontWeight.w700,
    color: TvColors.ink,
  );

  static const TextStyle subheading = TextStyle(
    fontSize: 32,
    height: 1.25,
    fontWeight: FontWeight.w600,
    color: TvColors.inkSoft,
  );

  static const TextStyle body = TextStyle(
    fontSize: 28,
    height: 1.35,
    fontWeight: FontWeight.w500,
    color: TvColors.ink,
  );

  static const TextStyle bodySoft = TextStyle(
    fontSize: 26,
    height: 1.35,
    fontWeight: FontWeight.w500,
    color: TvColors.inkSoft,
  );

  static const TextStyle button = TextStyle(
    fontSize: 32,
    height: 1.1,
    fontWeight: FontWeight.w800,
    color: TvColors.white,
  );

  static const TextStyle buttonDark = TextStyle(
    fontSize: 32,
    height: 1.1,
    fontWeight: FontWeight.w800,
    color: TvColors.ink,
  );

  static const TextStyle hint = TextStyle(
    fontSize: 24,
    height: 1.2,
    fontWeight: FontWeight.w600,
    color: TvColors.hintText,
  );

  static const TextStyle stat = TextStyle(
    fontSize: 44,
    height: 1.1,
    fontWeight: FontWeight.w900,
    color: TvColors.ink,
  );

  static const TextStyle statLabel = TextStyle(
    fontSize: 24,
    height: 1.2,
    fontWeight: FontWeight.w600,
    color: TvColors.inkSoft,
  );

  static const TextStyle reading = TextStyle(
    fontSize: 34,
    height: 1.2,
    fontWeight: FontWeight.w500,
    color: TvColors.inkSoft,
    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
  );

  static const TextStyle meaning = TextStyle(
    fontSize: 64,
    height: 1.2,
    fontWeight: FontWeight.w800,
    color: TvColors.ink,
  );

  static const TextStyle emoji = TextStyle(fontSize: 176, height: 1.0);
}

class TvTheme {
  TvTheme._();

  static ThemeData get data {
    final scheme = ColorScheme.fromSeed(
      seedColor: TvColors.primary,
      brightness: Brightness.light,
      surface: TvColors.background,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme.copyWith(
        primary: TvColors.primary,
        onPrimary: TvColors.white,
        surface: TvColors.background,
        onSurface: TvColors.ink,
        error: TvColors.red,
      ),
      scaffoldBackgroundColor: TvColors.background,
      splashFactory: NoSplash.splashFactory,
      textTheme: const TextTheme(
        displayLarge: TvText.display,
        headlineLarge: TvText.title,
        headlineMedium: TvText.heading,
        titleLarge: TvText.subheading,
        bodyLarge: TvText.body,
        bodyMedium: TvText.bodySoft,
      ),
      dialogTheme: const DialogThemeData(
        backgroundColor: TvColors.surface,
        surfaceTintColor: Colors.transparent,
        insetPadding: EdgeInsets.symmetric(horizontal: 120, vertical: 72),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(32)),
          side: BorderSide(color: TvColors.inkSoft, width: 2),
        ),
      ),
    );
  }
}

/// 10-foot 页面骨架：屏幕安全区与可选的遥控器提示。
class TvPage extends StatelessWidget {
  const TvPage({
    super.key,
    required this.child,
    this.hint,
    this.padding = const EdgeInsets.fromLTRB(64, 36, 64, 28),
    this.background = TvColors.background,
  });

  final Widget child;
  final String? hint;
  final EdgeInsets padding;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Keep everything inside the middle 90% of the panel: TVs often
            // crop about 5% on each edge (product design F.3).
            final horizontal =
                (constraints.maxWidth * 0.05).clamp(24.0, 140.0);
            final vertical =
                (constraints.maxHeight * 0.05).clamp(16.0, 90.0);
            final effective = EdgeInsets.fromLTRB(
              math.max(padding.left, horizontal),
              math.max(padding.top, vertical),
              math.max(padding.right, horizontal),
              math.max(padding.bottom, vertical),
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  child: Padding(padding: effective, child: child),
                ),
                if (hint case final text?) RemoteHint(text: text),
              ],
            );
          },
        ),
      ),
    );
  }
}

class RemoteHint extends StatelessWidget {
  const RemoteHint({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: TvColors.hintBackground,
      padding: const EdgeInsets.symmetric(horizontal: 64, vertical: 16),
      child: Row(
        children: <Widget>[
          const Text(
            '🎮',
            style: TextStyle(fontSize: 28),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Text(
              text,
              style: TvText.hint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

enum TvNoticeKind { info, success, warning, error }

class TvNotice extends StatelessWidget {
  const TvNotice({
    super.key,
    required this.message,
    this.kind = TvNoticeKind.info,
    this.icon,
    this.recovery,
  });

  final String message;
  final TvNoticeKind kind;
  final String? icon;
  final String? recovery;

  @override
  Widget build(BuildContext context) {
    final (Color background, Color border, Color foreground, String defaultIcon) =
        switch (kind) {
          TvNoticeKind.info => (
            TvColors.surfaceAlt,
            TvColors.inkFaint,
            TvColors.ink,
            'ℹ️',
          ),
          TvNoticeKind.success => (
            TvColors.greenSoft,
            TvColors.green,
            TvColors.green,
            '✅',
          ),
          TvNoticeKind.warning => (
            TvColors.amberSoft,
            TvColors.amber,
            TvColors.amber,
            '⚠️',
          ),
          TvNoticeKind.error => (
            TvColors.redSoft,
            TvColors.red,
            TvColors.red,
            '⚠️',
          ),
        };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: border, width: 2),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(icon ?? defaultIcon, style: const TextStyle(fontSize: 28)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  message,
                  style: TvText.body.copyWith(color: foreground),
                ),
                if (recovery != null) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    recovery!,
                    style: TvText.bodySoft.copyWith(color: foreground),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class TvButton extends StatefulWidget {
  const TvButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.emoji,
    this.primary = false,
    this.autofocus = false,
    this.minWidth = 250,
    this.minHeight = 76,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final String? emoji;
  final bool primary;
  final bool autofocus;
  final double minWidth;
  final double minHeight;
  final bool busy;

  @override
  State<TvButton> createState() => _TvButtonState();
}

class _TvButtonState extends State<TvButton> {
  bool _focused = false;

  bool get _enabled => widget.onPressed != null && !widget.busy;

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (!_enabled || event is! KeyDownEvent) return KeyEventResult.ignored;
    if (isTvActivateKey(event.logicalKey)) {
      widget.onPressed!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final background = !_enabled
        ? TvColors.inkFaint.withValues(alpha: 0.25)
        : widget.primary
        ? TvColors.primary
        : TvColors.surface;
    final foreground = !_enabled
        ? TvColors.inkFaint
        : widget.primary
        ? TvColors.white
        : TvColors.ink;

    return Semantics(
      button: true,
      enabled: _enabled,
      label: widget.label,
      child: Focus(
        autofocus: widget.autofocus,
        canRequestFocus: _enabled,
        onFocusChange: (value) {
          if (mounted) setState(() => _focused = value);
        },
        onKeyEvent: _onKeyEvent,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _enabled ? widget.onPressed : null,
          child: AnimatedScale(
            scale: _focused ? 1.04 : 1.0,
            duration: const Duration(milliseconds: 120),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              constraints: BoxConstraints(
                minWidth: widget.minWidth,
                minHeight: widget.minHeight,
              ),
              padding: const EdgeInsets.symmetric(
                horizontal: 34,
                vertical: 16,
              ),
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: _focused
                      ? TvColors.focus
                      : widget.primary
                      ? TvColors.primaryDeep
                      : TvColors.inkFaint.withValues(alpha: 0.5),
                  width: _focused ? 8 : 2,
                ),
                boxShadow: _focused
                    ? const <BoxShadow>[
                        BoxShadow(
                          color: Color(0x66FF8F00),
                          blurRadius: 26,
                          spreadRadius: 3,
                        ),
                      ]
                    : const <BoxShadow>[],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  if (_focused) ...<Widget>[
                    Text(
                      '▶',
                      style: TextStyle(fontSize: 24, color: foreground),
                    ),
                    const SizedBox(width: 10),
                  ],
                  if (widget.emoji != null) ...<Widget>[
                    Text(
                      widget.emoji!,
                      style: const TextStyle(fontSize: 32),
                    ),
                    const SizedBox(width: 12),
                  ],
                  if (widget.busy)
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 3,
                        color: foreground,
                      ),
                    )
                  else
                    Text(
                      widget.label,
                      style: TvText.button.copyWith(color: foreground),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class TvLoading extends StatelessWidget {
  const TvLoading({super.key, required this.message, this.detail});

  final String message;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SizedBox(
            width: 64,
            height: 64,
            child: CircularProgressIndicator(
              strokeWidth: 6,
              color: TvColors.primary,
            ),
          ),
          const SizedBox(height: 30),
          Text(message, style: TvText.heading),
          if (detail != null) ...<Widget>[
            const SizedBox(height: 12),
            Text(detail!, style: TvText.bodySoft),
          ],
        ],
      ),
    );
  }
}

class TvStatCard extends StatelessWidget {
  const TvStatCard({
    super.key,
    required this.value,
    required this.label,
    this.emoji,
  });

  final String value;
  final String label;
  final String? emoji;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      decoration: BoxDecoration(
        color: TvColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: TvColors.inkFaint.withValues(alpha: 0.35),
          width: 2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            emoji == null ? value : '$emoji $value',
            style: TvText.stat,
            maxLines: 1,
          ),
          const SizedBox(height: 2),
          Text(label, style: TvText.statLabel, maxLines: 1),
        ],
      ),
    );
  }
}

class TvStatusPill extends StatelessWidget {
  const TvStatusPill({
    super.key,
    required this.text,
    this.online = true,
  });

  final String text;
  final bool online;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      decoration: BoxDecoration(
        color: online ? TvColors.greenSoft : TvColors.amberSoft,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: online ? TvColors.green : TvColors.amber,
          width: 2,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: online ? TvColors.green : TvColors.amber,
            ),
          ),
          const SizedBox(width: 10),
          Text(
            text,
            style: TvText.bodySoft.copyWith(
              color: online ? TvColors.green : TvColors.amber,
              fontWeight: FontWeight.w700,
            ),
            maxLines: 1,
          ),
        ],
      ),
    );
  }
}

Future<bool> showTvConfirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '确定',
  String cancelLabel = '取消',
  bool emphasizeConfirm = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      return PopScope(
        canPop: true,
        child: Dialog(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(44, 36, 44, 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: TvText.title),
                const SizedBox(height: 18),
                Text(message, style: TvText.body),
                const SizedBox(height: 28),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    TvButton(
                      label: cancelLabel,
                      autofocus: true,
                      minWidth: 190,
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                    ),
                    const SizedBox(width: 20),
                    TvButton(
                      label: confirmLabel,
                      primary: emphasizeConfirm,
                      minWidth: 190,
                      onPressed: () => Navigator.of(dialogContext).pop(true),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
  return result ?? false;
}

bool isTvActivateKey(LogicalKeyboardKey key) {
  return key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.space ||
      key == LogicalKeyboardKey.gameButtonA;
}
