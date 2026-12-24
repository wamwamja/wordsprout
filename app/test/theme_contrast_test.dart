import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/app.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';

/// WCAG relative luminance for an sRGB colour.
double _luminance(Color color) {
  double channel(double value) {
    return value <= 0.03928
        ? value / 12.92
        : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
  }

  return 0.2126 * channel(color.r) +
      0.7152 * channel(color.g) +
      0.0722 * channel(color.b);
}

double _ratio(Color a, Color b) {
  final la = _luminance(a);
  final lb = _luminance(b);
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  testWidgets('Windows uses a Simplified Chinese UI font throughout the theme', (
    tester,
  ) async {
    final theme = buildSproutTheme();
    expect(theme.textTheme.headlineMedium?.fontFamily, 'Microsoft YaHei UI');
    expect(theme.textTheme.bodyMedium?.fontFamily, 'Microsoft YaHei UI');
    expect(theme.primaryTextTheme.labelLarge?.fontFamilyFallback, [
      'Microsoft YaHei',
      'Microsoft JhengHei UI',
      'Segoe UI',
      'Segoe UI Emoji',
      'SimSun-ExtB',
    ]);
  }, variant: TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('Windows renders Chinese controls with the app font', (
    tester,
  ) async {
    final state = AppState();
    final controller = TextEditingController(text: '中文释义');
    addTearDown(state.dispose);
    addTearDown(controller.dispose);
    const labels = ['中文按钮', '筛选分组', '中文提示'];

    await tester.pumpWidget(WordSproutApp(state: state));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(MaterialPageRoute<void>(builder: (context) {
      return Scaffold(body: Column(children: [
        FilledButton(onPressed: () {}, child: const Text('中文按钮')),
        const Chip(label: Text('筛选分组')),
        TextField(
          controller: controller,
          contextMenuBuilder: sproutTextSelectionMenu,
        ),
      ]));
    }));
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(TextField));
    expect(Localizations.localeOf(context), const Locale('zh', 'CN'));
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('中文提示')));
    await tester.pumpAndSettle();

    String? renderedFont(String label) {
      final richText = find.descendant(
        of: find.text(label),
        matching: find.byType(RichText),
      );
      return tester.widget<RichText>(richText).text.style?.fontFamily;
    }

    expect({for (final label in labels) label: renderedFont(label)}, {
      for (final label in labels) label: 'Microsoft YaHei UI',
    });
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.style.fontFamily, 'Microsoft YaHei UI');

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
    await tester.pump();
    tester.state<EditableTextState>(find.byType(EditableText)).showToolbar();
    await tester.pumpAndSettle();
    expect(renderedFont('复制'), 'Microsoft YaHei UI');
  }, variant: TargetPlatformVariant({TargetPlatform.windows}));

  test('each preset avatar maps to its own stable colour pair', () {
    final accents = avatarChoices
        .map((avatar) => profileColorsForAvatar(avatar)[1].toARGB32())
        .toSet();
    expect(avatarChoices, hasLength(12));
    expect(accents, hasLength(12));
    expect(profileColorsForAvatar('🌱'), profileColorsForAvatar('🌱'));
    // Unknown avatars fall back to the first preset instead of crashing.
    expect(profileColorsForAvatar('?'), profileColorsForAvatar('🌱'));
  });

  // Product design 7.4: body text needs at least 4.5:1 contrast.
  test('text and primary button colours meet 4.5:1', () {
    expect(_ratio(SproutColors.ink, SproutColors.background),
        greaterThanOrEqualTo(4.5));
    expect(_ratio(SproutColors.inkSoft, SproutColors.background),
        greaterThanOrEqualTo(4.5));
    expect(_ratio(Colors.white, SproutColors.leafButton),
        greaterThanOrEqualTo(4.5));
  });

  // Product design 12.5: selected garden chips stay readable on the wash,
  // while disabled letters deliberately sit below body-text contrast and only
  // need to remain recognisable.
  test('garden filter colours stay readable', () {
    expect(_ratio(SproutColors.gardenSelectedInk, SproutColors.leafWash),
        greaterThanOrEqualTo(4.5));
    expect(_ratio(SproutColors.ink, SproutColors.surface),
        greaterThanOrEqualTo(4.5));
    expect(
      _ratio(SproutColors.gardenDisabledInk, SproutColors.gardenDisabledFill),
      greaterThanOrEqualTo(2.5),
    );
  });

  // Product design 12.5: an opaque header prevents the system appearance
  // showing through, and the fixed dictation button stays legible on all 12
  // profile header colours.
  test('garden header and dictation button contrast', () {
    for (final avatar in avatarChoices) {
      final header = gardenHeaderColor(avatar);
      expect(header.a, 1.0);
      expect(_ratio(SproutColors.ink, header), greaterThanOrEqualTo(4.5));
      expect(
        _ratio(SproutColors.leafButton, header),
        greaterThanOrEqualTo(3.0),
      );
    }
    expect(
      _ratio(Colors.white, SproutColors.leafButton),
      greaterThanOrEqualTo(4.5),
    );
  });
}
