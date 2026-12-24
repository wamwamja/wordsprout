import 'package:flutter/material.dart';

/// Width classes shared by every screen (v1.6, plan 4.4).
///
/// macOS keeps the existing 920 px desktop layout; phones get 16 px gutters and
/// full-screen pages; 600-900 dp (foldables, small tablets) uses the medium
/// values. Screens should branch on these helpers instead of hard-coded widths.
enum SproutWidth { compact, medium, expanded }

SproutWidth sproutWidthOf(BuildContext context) {
  final width = MediaQuery.sizeOf(context).width;
  if (width < 600) return SproutWidth.compact;
  if (width < 900) return SproutWidth.medium;
  return SproutWidth.expanded;
}

extension SproutLayoutContext on BuildContext {
  SproutWidth get sproutWidth => sproutWidthOf(this);

  bool get isCompact => sproutWidth == SproutWidth.compact;
  bool get isExpanded => sproutWidth == SproutWidth.expanded;

  /// Horizontal page gutter: 16 on phones, 28 on desktop.
  double get pageGutter => isCompact ? 16 : 28;

  /// Standard page padding used by the hub and list screens.
  EdgeInsets get pagePadding => EdgeInsets.fromLTRB(
    pageGutter,
    isCompact ? 12 : 18,
    pageGutter,
    isCompact ? 28 : 40,
  );

  /// Long text scale still fits because compact cards get a little more room.
  double get cardGap => isCompact ? 16 : 22;
}

/// Centres page content at the desktop width while staying flush on phones.
class SproutPageBody extends StatelessWidget {
  const SproutPageBody({
    super.key,
    required this.child,
    this.maxWidth = 920,
    this.padding,
    this.scrollable = true,
  });

  final Widget child;
  final double maxWidth;
  final EdgeInsets? padding;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final content = Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
    if (!scrollable) {
      return Padding(padding: padding ?? context.pagePadding, child: content);
    }
    return SingleChildScrollView(
      padding: padding ?? context.pagePadding,
      child: content,
    );
  }
}

/// Dialog on the desktop; bottom sheet on a phone. Both share one builder so
/// forms keep a single implementation.
Future<T?> showSproutPanel<T>({
  required BuildContext context,
  required String title,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
  bool useRootNavigator = true,
}) {
  if (sproutWidthOf(context) != SproutWidth.compact) {
    return showDialog<T>(
      context: context,
      useRootNavigator: useRootNavigator,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: SingleChildScrollView(child: builder(dialogContext)),
        ),
        // Callers own their action row so desktop keeps the exact v1.5
        // buttons; adding a global "关闭" here duplicated them.
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: useRootNavigator,
    isScrollControlled: isScrollControlled,
    showDragHandle: true,
    builder: (sheetContext) {
      final media = MediaQuery.of(sheetContext);
      return Padding(
        padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: media.size.height * 0.9),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Text(
                    title,
                    style: Theme.of(sheetContext).textTheme.titleLarge,
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                    child: builder(sheetContext),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// 48 dp minimum touch target used by phone controls (accessibility floor).
const double sproutMinTouch = 48;
