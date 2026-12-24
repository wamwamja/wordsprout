import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/theme/theme.dart';
import 'package:wordsprout/widgets/common.dart';

void main() {
  testWidgets('profile avatar and stage badge render', (tester) async {
    const profile = Profile(
      id: '01a1fd71-e548-7acb-aaf6-b80742901413',
      name: '小满',
      avatar: '🌱',
      mode: 'child',
      settings: ProfileSettings(),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildSproutTheme(),
        home: const Scaffold(
          body: Column(
            children: [
              ProfileAvatar(profile: profile, size: 56),
              StageBadge(stage: 'bloom'),
              StageBadge(stage: 'seed', paused: true),
            ],
          ),
        ),
      ),
    );
    expect(find.text('🌱'), findsOneWidget);
    expect(find.text('🌼 开花'), findsOneWidget);
    expect(find.text('💤 休息中'), findsOneWidget);
  });

  testWidgets('hold to open requires a full hold', (tester) async {
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildSproutTheme(),
        home: Scaffold(
          body: Center(
            child: HoldToOpen(
              duration: const Duration(milliseconds: 200),
              onOpened: () => opened = true,
              child: const Icon(Icons.settings),
            ),
          ),
        ),
      ),
    );
    final gesture = await tester.startGesture(
        tester.getCenter(find.byIcon(Icons.settings)));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(opened, isFalse);

    final gesture2 = await tester.startGesture(
        tester.getCenter(find.byIcon(Icons.settings)));
    await tester.pump(const Duration(milliseconds: 250));
    await gesture2.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(opened, isTrue);
  });

  testWidgets('holding Space or Enter opens the parent area', (tester) async {
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildSproutTheme(),
        home: Scaffold(
          body: Center(
            child: HoldToOpen(
              duration: const Duration(milliseconds: 200),
              onOpened: () => opened = true,
              child: const Icon(Icons.settings),
            ),
          ),
        ),
      ),
    );
    final focus = tester.widget<Focus>(
      find.descendant(of: find.byType(HoldToOpen), matching: find.byType(Focus)),
    );
    focus.focusNode?.requestFocus();
    await tester.pump();

    // A short press does not open it.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pump(const Duration(milliseconds: 300));
    expect(opened, isFalse);

    // Holding the key for the full duration does.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 50));
    expect(opened, isTrue);
  });

  testWidgets('the parent gate exposes a screen-reader action', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildSproutTheme(),
        home: Scaffold(
          body: Center(
            child: HoldToOpen(
              duration: const Duration(milliseconds: 200),
              onOpened: () {},
              child: const Icon(Icons.settings),
            ),
          ),
        ),
      ),
    );
    final semantics = tester.getSemantics(
      find.descendant(of: find.byType(HoldToOpen), matching: find.byType(Icon)),
    );
    expect(semantics.label, contains('家长区'));
  });
}
