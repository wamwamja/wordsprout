import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/garden_screen.dart';
import 'package:wordsprout/screens/parent/parent_screen.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';
import 'package:wordsprout/widgets/layout.dart';

const _phoneSizes = [Size(360, 800), Size(411, 891)];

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

class _Rig {
  _Rig(this.client, this.root, this.state, this.cards, this.ordered);

  final CoreClient client;
  final Directory root;
  final AppState state;
  final List<WordCard> cards;

  /// Newest-first browse order; the grid only builds the first few tiles.
  final List<WordCard> ordered;

  void dispose() {
    state.dispose();
    client.close();
    root.deleteSync(recursive: true);
  }
}

_Rig _seed() {
  final root = Directory.systemTemp.createTempSync('phone-garden-parent-');
  final client = CoreClient.open(
    dataRoot: root.path,
    libraryPath: '../build/core/libwordsprout.dylib',
  );
  final profile = client.createProfile(name: '小满', avatar: '🌱', mode: 'child');
  final group = client.createGroup(profile.id, '绘本');
  final cards = <WordCard>[
    for (var i = 0; i < _terms.length; i++)
      client.addCard(
        profile.id,
        CardDraft(
          groupId: group.id,
          term: _terms[i],
          meaningZh: '释义 ${_terms[i]}',
        ),
      ),
  ];
  final state = AppState(client: client);
  state.profile = client.getProfile(profile.id);
  state.group = group;
  state.groups = client.listGroups(profile.id);
  final ordered = client
      .browseCards(profile.id, groupId: group.id, limit: 60, offset: 0)
      .cards;
  return _Rig(client, root, state, cards, ordered);
}

/// Phones are tested at the plan's 360–411 dp targets with enlarged text.
void _phoneText(WidgetTester tester) {
  tester.binding.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(tester.binding.platformDispatcher.clearTextScaleFactorTestValue);
}

Future<void> _pumpGarden(
  WidgetTester tester,
  _Rig rig,
  Size size, {
  bool manage = false,
}) async {
  _phoneText(tester);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AppScope(
      state: rig.state,
      child: MaterialApp(
        theme: buildSproutTheme(),
        home: GardenScreen(manage: manage),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpParent(
  WidgetTester tester,
  _Rig rig,
  Size size, {
  ParentSection initialSection = ParentSection.overview,
}) async {
  _phoneText(tester);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  // The illustration section reads the API key from the keychain; tests use
  // the same empty in-memory channel the existing parent tests use.
  const channel = MethodChannel('wordsprout/platform');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'keychainRead') {
      return null;
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  await tester.pumpWidget(
    AppScope(
      state: rig.state,
      child: MaterialApp(
        theme: buildSproutTheme(),
        home: ParentScreen(initialSection: initialSection),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final size in _phoneSizes) {
    final width = size.width.toInt();

    testWidgets('garden phone toolbar and two-column grid fit at $width', (
      tester,
    ) async {
      final rig = _seed();
      addTearDown(rig.dispose);
      await _pumpGarden(tester, rig, size);

      // The phone toolbar has its own stable anchor so the desktop toolbar is
      // untouched; search takes the first full-width row.
      expect(
        find.byKey(const ValueKey('garden-phone-toolbar')),
        findsOneWidget,
      );
      final searchSize = tester.getSize(find.byType(TextField));
      expect(searchSize.width, greaterThan(size.width - 60));

      // Group/sort/filter collapsed into one panel trigger, while the count and
      // the view toggle remain visible.
      expect(
        find.byKey(const ValueKey('garden-filter-button')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('garden-count')), findsOneWidget);
      expect(find.byTooltip('紧凑列表'), findsOneWidget);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('garden-filter-button')))
            .height,
        greaterThanOrEqualTo(sproutMinTouch),
      );

      // Two columns of roughly 150 dp tiles (157 at 360, 182 at 411).
      final first = tester.getRect(find.byKey(ValueKey(rig.ordered[0].id)));
      final second = tester.getRect(find.byKey(ValueKey(rig.ordered[1].id)));
      final third = tester.getRect(find.byKey(ValueKey(rig.ordered[2].id)));
      expect(first.top, closeTo(second.top, 1));
      expect(second.left, greaterThan(first.left));
      expect(third.top, greaterThan(first.top));
      expect(first.width, inInclusiveRange(145, 190));
      expect(first.width, closeTo(second.width, 1));

      // The compact panel exposes group, sort and stage filters.
      await tester.tap(find.byKey(const ValueKey('garden-filter-button')));
      await tester.pumpAndSettle();
      expect(find.text('筛选与排序'), findsOneWidget);
      expect(find.text('分组'), findsOneWidget);
      expect(find.text('排序'), findsOneWidget);
      expect(find.text('学习阶段'), findsOneWidget);
      await tester.ensureVisible(find.text('完成'));
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.text('筛选与排序'), findsNothing);

      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'garden manage detail sheet uses a pager and overflow at $width',
      (tester) async {
        final rig = _seed();
        addTearDown(rig.dispose);
        await _pumpGarden(tester, rig, size, manage: true);

        expect(
          find.byKey(const ValueKey('garden-manage-overflow')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(ValueKey(rig.ordered[0].id)));
        await tester.pumpAndSettle();

        // Detail is a bottom sheet with two >=48 dp paging targets.
        final prev = tester.getSize(
          find.byKey(const ValueKey('garden-page-prev')),
        );
        final next = tester.getSize(
          find.byKey(const ValueKey('garden-page-next')),
        );
        expect(prev.width, greaterThanOrEqualTo(sproutMinTouch));
        expect(prev.height, greaterThanOrEqualTo(sproutMinTouch));
        expect(next.width, greaterThanOrEqualTo(sproutMinTouch));
        expect(next.height, greaterThanOrEqualTo(sproutMinTouch));
        expect(find.byTooltip('上一张'), findsOneWidget);
        expect(find.byTooltip('下一张'), findsOneWidget);
        expect(find.text('1 / 12'), findsOneWidget);

        // Management actions live in the overflow menu instead of a button wall.
        expect(
          find.byKey(const ValueKey('garden-detail-overflow')),
          findsOneWidget,
        );
        expect(find.widgetWithText(OutlinedButton, '编辑'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('garden-detail-overflow')));
        await tester.pumpAndSettle();
        expect(find.text('编辑'), findsOneWidget);
        expect(find.text('复制给家人'), findsOneWidget);
        expect(find.text('归档'), findsOneWidget);
        expect(find.text('复习历史'), findsOneWidget);

        // Dismiss the popup, then the sheet.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('garden-page-prev')), findsNothing);

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('parent compact section list reaches all sections at $width', (
      tester,
    ) async {
      final rig = _seed();
      addTearDown(rig.dispose);
      await _pumpParent(tester, rig, size);

      // The rail is replaced by a seven-item section list on phones.
      expect(find.byType(NavigationRail), findsNothing);
      expect(find.byKey(const ValueKey('parent-section-list')), findsOneWidget);
      for (final section in ParentSection.values) {
        expect(
          find.byKey(ValueKey('parent-section-${section.name}')),
          findsOneWidget,
        );
        expect(find.text(parentSectionLabel(section)), findsOneWidget);
      }

      // Every section opens as its own pushed page on a phone.
      for (final section in ParentSection.values) {
        final tile = find.byKey(ValueKey('parent-section-${section.name}'));
        await tester.ensureVisible(tile);
        await tester.pumpAndSettle();
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(find.text(parentSectionLabel(section)), findsWidgets);

        if (section == ParentSection.tv) {
          // TV sharing forms stack: the port sits below the group picker.
          expect(find.text('允许电视复习'), findsOneWidget);
          expect(find.text('共享给电视的分组'), findsOneWidget);
          expect(find.text('端口'), findsOneWidget);
          expect(
            tester.getTopLeft(find.text('端口')).dy,
            greaterThan(tester.getTopLeft(find.text('共享给电视的分组')).dy),
          );
        }
        if (section == ParentSection.backup) {
          // Backup dangerous actions are full-width and separated on a phone.
          expect(find.text('导出完整备份'), findsOneWidget);
          final deleteProfile = tester.getSize(
            find.widgetWithText(OutlinedButton, '删除档案'),
          );
          expect(deleteProfile.width, greaterThan(250));
          expect(deleteProfile.height, greaterThanOrEqualTo(sproutMinTouch));
          expect(
            tester.getSize(find.widgetWithText(OutlinedButton, '删除本机数据')).width,
            greaterThan(250),
          );
        }

        expect(tester.takeException(), isNull);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('parent-section-list')),
          findsOneWidget,
        );
      }

      expect(tester.takeException(), isNull);
    });
  }
}
