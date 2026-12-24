import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/garden_screen.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';

const _profile = Profile(
  id: 'p1',
  name: '小满',
  avatar: '🌱',
  mode: 'child',
  settings: ProfileSettings(),
);

WordCard _card(String id, String term) => WordCard(
  id: id,
  profileId: 'p1',
  groupId: 'g1',
  term: term,
  meaningZh: '释义 $term',
  stage: 'seed',
);

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.binding.setSurfaceSize(const Size(1000, 820));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    AppScope(
      state: AppState(),
      child: MaterialApp(
        theme: buildSproutTheme(),
        home: Scaffold(body: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a child browses across groups, searches and filters by letter', (
    tester,
  ) async {
    final root =
        '${Directory.current.path}/build/garden-v141-'
        '${DateTime.now().microsecondsSinceEpoch}';
    final client = CoreClient.open(
      dataRoot: root,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    try {
      final profile = client.createProfile(
        name: '小满',
        avatar: '🌱',
        mode: 'child',
      );
      final first = client.createGroup(profile.id, '绘本');
      final second = client.createGroup(profile.id, '课本');
      client.addCard(
        profile.id,
        CardDraft(groupId: first.id, term: 'map', meaningZh: '地图'),
      );
      client.addCard(
        profile.id,
        CardDraft(groupId: first.id, term: 'moon', meaningZh: '月亮'),
      );
      client.addCard(
        profile.id,
        CardDraft(groupId: second.id, term: 'map', meaningZh: '地图'),
      );
      client.addCard(
        profile.id,
        CardDraft(groupId: second.id, term: 'banana', meaningZh: '香蕉'),
      );
      // Another profile's card must never leak into this garden.
      final other = client.createProfile(
        name: '小禾',
        avatar: '🌿',
        mode: 'adult',
      );
      final otherGroup = client.createGroup(other.id, '英语');
      client.addCard(
        other.id,
        CardDraft(groupId: otherGroup.id, term: 'map', meaningZh: '地图'),
      );

      final state = AppState(client: client);
      state.profile = client.getProfile(profile.id);
      state.group = first;
      state.groups = client.listGroups(profile.id);

      await tester.binding.setSurfaceSize(const Size(1000, 820));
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

      // The current home group is the default scope.
      expect(find.text('map'), findsOneWidget);
      expect(find.text('moon'), findsOneWidget);
      expect(find.text('banana'), findsNothing);

        await tester.tap(find.byTooltip('随机听写'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.textContaining('从「绘本」随机抽取'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('分组'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部分组').last);
      await tester.pumpAndSettle();

      expect(find.text('map'), findsNWidgets(2));
      expect(find.text('banana'), findsOneWidget);
      expect(find.text('绘本'), findsWidgets);
      expect(find.textContaining('全部分组'), findsWidgets);

      final search = find.byType(TextField).first;
      await tester.enterText(search, '香蕉');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('banana'), findsOneWidget);
      expect(find.text('map'), findsNothing);
      expect(find.text('1 / 4 张'), findsOneWidget);

      await tester.tap(find.text('清除筛选'));
      await tester.pumpAndSettle();
      expect(find.text('map'), findsNWidgets(2));

      await tester.tap(find.byIcon(Icons.sort_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('字母顺序').last);
      await tester.pumpAndSettle();

      // The A-Z index is shown only for alphabetical order.
      expect(find.text('A'), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, 'B'));
      await tester.pumpAndSettle();
      expect(find.text('banana'), findsOneWidget);
      expect(find.text('map'), findsNothing);
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const ValueKey('garden-letter-B')))
            .selected,
        isTrue,
      );
      expect(find.text('1 / 4 张'), findsOneWidget);

      // A letter with no matches is disabled, while totals ignore only the
      // selected letter.
      final disabled = tester.widget<ChoiceChip>(
        find.ancestor(of: find.text('Q'), matching: find.byType(ChoiceChip)),
      );
      expect(disabled.onSelected, isNull);

        await tester.tap(find.byTooltip('随机听写'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('从哪一组听写？'), findsOneWidget);
        await tester.tap(find.widgetWithText(ListTile, '课本'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.textContaining('从「课本」随机抽取'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(state.group?.id, first.id);
        expect(
          tester
              .widget<ChoiceChip>(find.byKey(const ValueKey('garden-letter-B')))
              .selected,
          isTrue,
        );
        expect(find.text('1 / 4 张'), findsOneWidget);
    } finally {
      client.close();
      Directory(root).deleteSync(recursive: true);
    }
  });

  testWidgets('a detail sheet pages through the filtered order', (
    tester,
  ) async {
    final cards = List<WordCard>.generate(
      60,
      (index) => _card('c$index', 'word$index'),
    );
    var fetchOffset = -1;
    var attempts = 0;
    await _pump(
      tester,
      CardDetailSheet(
        card: cards[59],
        cards: cards,
        initialIndex: 59,
        total: 61,
        profile: _profile,
        manage: false,
        fetchPage: (offset) async {
          fetchOffset = offset;
          if (attempts++ == 0) {
            throw StateError('temporary read failure');
          }
          return GardenPage(
            cards: [_card('last', 'word-last')],
            total: 61,
            scopeTotal: 61,
          );
        },
      ),
    );

    expect(find.text('60 / 61'), findsOneWidget);
    expect(find.text('word59'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(fetchOffset, 60);
    expect(find.text('60 / 61'), findsOneWidget);
    await tester.tap(find.text('加载失败，重试'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('61 / 61'), findsOneWidget);
    expect(find.text('word-last'), findsOneWidget);

    final next = tester.widget<IconButton>(
      find.ancestor(
        of: find.byTooltip('下一张'),
        matching: find.byType(IconButton),
      ),
    );
    expect(next.onPressed, isNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('60 / 61'), findsOneWidget);
    expect(find.text('word59'), findsOneWidget);
  });

  for (final mode in ['child', 'adult']) {
    testWidgets('$mode garden restores the last card and keyboard focus', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1000, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final root = Directory.systemTemp.createTempSync('garden-return-');
      final client = CoreClient.open(
        dataRoot: root.path,
        libraryPath: '../build/core/libwordsprout.dylib',
      );
      final state = AppState(client: client);
      addTearDown(() {
        state.dispose();
        root.deleteSync(recursive: true);
      });
      final profile = client.createProfile(
        name: '小禾',
        avatar: '🌱',
        mode: mode,
      );
      final group = client.createGroup(profile.id, '绘本');
      state.profile = client.getProfile(profile.id);
      state.group = group;
      state.groups = client.listGroups(profile.id);
      for (var i = 0; i <= 60; i++) {
        client.addCard(
          profile.id,
          CardDraft(
            groupId: group.id,
            term: 'map${i.toString().padLeft(2, '0')}',
            meaningZh: '地图',
          ),
        );
      }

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
      expect(find.byTooltip(mode == 'child' ? '紧凑列表' : '图片网格'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.sort_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('字母顺序').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'M'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('map00'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 61'), findsOneWidget);
      for (var i = 0; i < 60; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
      }
      expect(find.text('61 / 61'), findsOneWidget);
      expect(find.text('map60'), findsOneWidget);

      if (mode == 'child') {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await tester.tap(find.byTooltip('关闭'));
      }
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const ValueKey('garden-letter-M')))
            .selected,
        isTrue,
      );
      expect(find.text('61 / 61 张'), findsOneWidget);
      expect(find.text('map60').hitTestable(), findsOneWidget);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'garden-restore');
    });
  }
}
