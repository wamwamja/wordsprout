import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/garden_screen.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';

const _terms = [
  'apple',
  'banana',
  'cat',
  'dog',
  'egg',
  'fish',
  'grape',
  'hat',
  'ice',
  'jam',
  'kite',
  'lion',
];

class _Garden {
  _Garden(this.client, this.root, this.state, this.cards);

  final CoreClient client;
  final Directory root;
  final AppState state;
  final List<WordCard> cards;

  void dispose() {
    state.dispose();
    client.close();
    root.deleteSync(recursive: true);
  }
}

_Garden _seed({
  String groupName = '绘本',
  int count = 12,
}) {
  final root = Directory.systemTemp.createTempSync('garden-layout-');
  final client = CoreClient.open(
    dataRoot: root.path,
    libraryPath: '../build/core/libwordsprout.dylib',
  );
  final profile = client.createProfile(
    name: '小满',
    avatar: '🌱',
    mode: 'child',
  );
  final group = client.createGroup(profile.id, groupName);
  final cards = <WordCard>[
    for (var i = 0; i < count; i++)
      client.addCard(
        profile.id,
        CardDraft(
          groupId: group.id,
          term: _terms[i % _terms.length],
          meaningZh: '释义 ${_terms[i % _terms.length]}',
        ),
      ),
  ];
  final state = AppState(client: client);
  state.profile = client.getProfile(profile.id);
  state.group = group;
  state.groups = client.listGroups(profile.id);
  return _Garden(client, root, state, cards);
}

Future<void> _pump(
  WidgetTester tester,
  AppState state, {
  required Size size,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    AppScope(
      state: state,
      child: MaterialApp(
        theme: buildSproutTheme(),
        home: const GardenScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('1180 keeps one title row and one toolbar row above the cards', (
    tester,
  ) async {
    final garden = _seed();
    addTearDown(garden.dispose);
    await _pump(tester, garden.state, size: const Size(1180, 820));

    // The title row carries the profile wash, the garden progress and the
    // dictation entry; it is a single 56 px app bar.
    final appBar = find.byType(AppBar);
    expect(tester.getSize(appBar).height, 56);
    final appBarBottom = tester.getBottomLeft(appBar).dy;
    expect(appBarBottom, 56);

    final summary = find.byKey(const ValueKey('garden-summary'));
    expect(summary, findsOneWidget);
    expect(tester.getCenter(summary).dy, lessThan(appBarBottom));
    expect(find.textContaining('个在发芽'), findsOneWidget);
    expect(find.textContaining('个开花'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '随机听写'), findsOneWidget);

    // The card count appears exactly once, in the toolbar.
    expect(find.text('12 张'), findsOneWidget);
    expect(find.byKey(const ValueKey('garden-count')), findsOneWidget);
    expect(find.textContaining('找到'), findsNothing);

    // Search, group, sort, stage filters, count and view toggle form one row.
    final searchCenter = tester.getCenter(find.byType(TextField));
    expect(tester.getCenter(find.byTooltip('分组')).dy,
        closeTo(searchCenter.dy, 4));
    expect(tester.getCenter(find.byTooltip('排序')).dy,
        closeTo(searchCenter.dy, 4));
    expect(
      tester.getCenter(find.byKey(const ValueKey('garden-stage-all'))).dy,
      closeTo(searchCenter.dy, 4),
    );
    expect(tester.getCenter(find.byKey(const ValueKey('garden-count'))).dy,
        closeTo(searchCenter.dy, 4));
    expect(tester.getCenter(find.byTooltip('紧凑列表')).dy,
        closeTo(searchCenter.dy, 4));

    // From the native title bar edge to the first card stays within 130 px.
    final cardTops = [
      for (final card in garden.cards)
        tester.getTopLeft(find.byKey(ValueKey(card.id))).dy,
    ];
    final firstCardTop = cardTops.reduce((a, b) => a < b ? a : b);
    expect(firstCardTop, greaterThanOrEqualTo(appBarBottom));
    expect(firstCardTop, lessThanOrEqualTo(130));

    expect(tester.takeException(), isNull);
  });

  testWidgets('a search switches the toolbar count to matches over scope', (
    tester,
  ) async {
    final garden = _seed();
    addTearDown(garden.dispose);
    await _pump(tester, garden.state, size: const Size(1180, 820));

    await tester.enterText(find.byType(TextField), 'banana');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('1 / 12 张'), findsOneWidget);
    expect(find.text('1 张'), findsNothing);

    await tester.tap(find.text('清除筛选'));
    await tester.pumpAndSettle();
    expect(find.text('12 张'), findsOneWidget);
    expect(find.text('1 / 12 张'), findsNothing);

    // A stage filter also keeps the scoped denominator.
    await tester.tap(find.byKey(const ValueKey('garden-stage-bloom')));
    await tester.pumpAndSettle();
    expect(find.text('0 / 12 张'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('920 wraps the stage filters and count onto a second row', (
    tester,
  ) async {
    final garden = _seed();
    addTearDown(garden.dispose);
    await _pump(tester, garden.state, size: const Size(920, 820));

    final searchCenter = tester.getCenter(find.byType(TextField));
    // Search, group, sort and view toggle stay together on the first row.
    expect(tester.getCenter(find.byTooltip('分组')).dy,
        closeTo(searchCenter.dy, 4));
    expect(tester.getCenter(find.byTooltip('排序')).dy,
        closeTo(searchCenter.dy, 4));
    expect(tester.getCenter(find.byTooltip('紧凑列表')).dy,
        closeTo(searchCenter.dy, 4));

    // Stage filters and the count move to the second row.
    final stageCenter =
        tester.getCenter(find.byKey(const ValueKey('garden-stage-all')));
    expect(stageCenter.dy, greaterThan(searchCenter.dy + 10));
    expect(tester.getCenter(find.byKey(const ValueKey('garden-count'))).dy,
        closeTo(stageCenter.dy, 10));
    expect(find.text('12 张'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long group name truncates closed and shows fully in the menu', (
    tester,
  ) async {
    const longName = '英语单词与自然拼读超长分组名';
    final garden = _seed(groupName: longName);
    addTearDown(garden.dispose);
    await _pump(tester, garden.state, size: const Size(920, 820));

    final closed = find.descendant(
      of: find.byTooltip('分组'),
      matching: find.text(longName),
    );
    expect(closed, findsOneWidget);
    final closedText = tester.widget<Text>(closed);
    expect(closedText.maxLines, 1);
    expect(closedText.overflow, TextOverflow.ellipsis);

    await tester.tap(find.byTooltip('分组'));
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(PopupMenuItem<String>, longName),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('manage toolbar keeps the filter controls usable at 1000', (
    tester,
  ) async {
    final garden = _seed();
    addTearDown(garden.dispose);
    await tester.binding.setSurfaceSize(const Size(1000, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      AppScope(
        state: garden.state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: const GardenScreen(manage: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'apple');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('清除筛选'), findsOneWidget);
    // The extra manage filters use the wrapping toolbar, so the search field
    // keeps a usable width instead of collapsing next to five stages.
    expect(tester.getSize(find.byType(TextField)).width, greaterThan(300));
    expect(
      tester.getCenter(find.byKey(const ValueKey('garden-stage-all'))).dy,
      greaterThan(tester.getCenter(find.byType(TextField)).dy + 10),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('enlarged text falls back to the wrapping toolbar', (
    tester,
  ) async {
    final garden = _seed();
    addTearDown(garden.dispose);
    tester.binding.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(
      tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
    );
    await _pump(tester, garden.state, size: const Size(1180, 820));

    final searchCenter = tester.getCenter(find.byType(TextField));
    final stageCenter =
        tester.getCenter(find.byKey(const ValueKey('garden-stage-all')));
    expect(stageCenter.dy, greaterThan(searchCenter.dy + 10));
    expect(tester.takeException(), isNull);
  });
}
