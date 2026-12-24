import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/garden_screen.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';

const _browseCanvas = Color(0xFFF7F5EE);
const _cardSurface = Color(0xFFFFFDF8);
const _selectedWash = Color(0xFFE8F3EA);
const _selectedInk = Color(0xFF27583A);

Widget _garden(AppState state) {
  return AppScope(
    state: state,
    child: MaterialApp(
      theme: buildSproutTheme(),
      home: GardenScreen(key: UniqueKey()),
    ),
  );
}

AppState _openGarden(CoreClient client, Profile profile, Group group) {
  final state = AppState(client: client);
  state.profile = client.getProfile(profile.id);
  state.group = group;
  state.groups = client.listGroups(profile.id);
  return state;
}

ChoiceChip _chip(WidgetTester tester, String key) {
  return tester.widget<ChoiceChip>(find.byKey(ValueKey<String>(key)));
}

Finder _chipPart(String key, Finder matching) {
  return find.descendant(
    of: find.byKey(ValueKey<String>(key)),
    matching: matching,
  );
}

void _expectSelected(WidgetTester tester, String key, String label) {
  final chip = _chip(tester, key);
  expect(chip.selected, isTrue, reason: '$key should be selected');
  expect(chip.selectedColor, _selectedWash);
  expect(chip.backgroundColor, _cardSurface);
  expect(chip.showCheckmark, isFalse);

  final mark = _chipPart(key, find.byIcon(Icons.check_rounded));
  expect(mark, findsOneWidget, reason: '$key should show a check mark');
  expect(tester.widget<Icon>(mark).color, _selectedInk);

  final text = _chipPart(key, find.text(label));
  expect(text, findsOneWidget);
  expect(tester.widget<Text>(text).style?.color, _selectedInk);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('garden keeps the profile wash and one opaque browse canvas', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('garden-palette-');
    final client = CoreClient.open(
      dataRoot: root.path,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    addTearDown(() {
      client.close();
      root.deleteSync(recursive: true);
    });

    final child = client.createProfile(name: '小满', avatar: '🌱', mode: 'child');
    final childGroup = client.createGroup(child.id, '绘本');
    client.addCard(
      child.id,
      CardDraft(groupId: childGroup.id, term: 'map', meaningZh: '地图'),
    );
    final childState = _openGarden(client, child, childGroup);
    addTearDown(childState.dispose);

    await tester.pumpWidget(_garden(childState));
    await tester.pumpAndSettle();

    final childHeader = gardenHeaderColor('🌱');
    expect(childHeader.a, 1.0);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      childHeader,
    );
    expect(tester.widget<AppBar>(find.byType(AppBar)).backgroundColor,
        childHeader);
    expect(
      tester
          .widget<Container>(find.byKey(const ValueKey('garden-browse')))
          .color,
      _browseCanvas,
    );

    // The dictation entry uses the same deep green on every profile, with
    // white content and a visible label instead of an icon-only AppBar action.
    final dictation = find.widgetWithText(FilledButton, '随机听写');
    expect(dictation, findsOneWidget);
    final buttonStyle = tester.widget<FilledButton>(dictation).style!;
    expect(
      buttonStyle.backgroundColor?.resolve(<WidgetState>{}),
      SproutColors.leafButton,
    );
    expect(
      buttonStyle.foregroundColor?.resolve(<WidgetState>{}),
      Colors.white,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: dictation,
              matching: find.byIcon(Icons.headphones_rounded),
            ),
          )
          .color,
      Colors.white,
    );
    expect(
      tester.widget<Text>(find.text('随机听写')).style?.color,
      Colors.white,
    );
    expect(buttonStyle.side?.resolve(<WidgetState>{}), isNull);
    expect(
      buttonStyle.side?.resolve({WidgetState.focused}),
      const BorderSide(color: Colors.white, width: 2),
    );
    final cardSurface = find.descendant(
      of: find.byKey(const ValueKey('garden-browse')),
      matching: find.byWidgetPredicate(
        (widget) => widget is Material && widget.color == _cardSurface,
      ),
    );
    expect(cardSurface, findsWidgets);

    // Both view modes share the same browse canvas and rice-white cards.
    await tester.tap(find.byTooltip('紧凑列表'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Container>(find.byKey(const ValueKey('garden-browse')))
          .color,
      _browseCanvas,
    );
    expect(cardSurface, findsWidgets);

    final adult = client.createProfile(name: '小禾', avatar: '🦊', mode: 'adult');
    final adultGroup = client.createGroup(adult.id, '英语');
    client.addCard(
      adult.id,
      CardDraft(groupId: adultGroup.id, term: 'moon', meaningZh: '月亮'),
    );
    final adultState = _openGarden(client, adult, adultGroup);
    addTearDown(adultState.dispose);

    await tester.pumpWidget(_garden(adultState));
    await tester.pumpAndSettle();

    final adultHeader = gardenHeaderColor('🦊');
    expect(adultHeader, isNot(childHeader));
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      adultHeader,
    );
    expect(tester.widget<AppBar>(find.byType(AppBar)).backgroundColor,
        adultHeader);
    // The adult default is the compact list; the canvas does not change.
    expect(find.byTooltip('图片网格'), findsOneWidget);
    expect(
      tester
          .widget<Container>(find.byKey(const ValueKey('garden-browse')))
          .color,
      _browseCanvas,
    );
    expect(cardSurface, findsWidgets);
  });

  testWidgets('stage and A-Z selections share the deep-green checked state', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('garden-selection-');
    final client = CoreClient.open(
      dataRoot: root.path,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    addTearDown(() {
      client.close();
      root.deleteSync(recursive: true);
    });

    final profile = client.createProfile(
      name: '小满',
      avatar: '🌱',
      mode: 'child',
    );
    final group = client.createGroup(profile.id, '绘本');
    for (final term in ['apple', 'banana', 'map', 'moon']) {
      client.addCard(
        profile.id,
        CardDraft(groupId: group.id, term: term, meaningZh: '释义 $term'),
      );
    }
    final state = _openGarden(client, profile, group);
    addTearDown(state.dispose);

    await tester.pumpWidget(_garden(state));
    await tester.pumpAndSettle();

    // Switch to the A-Z order so both filter groups are visible.
    await tester.tap(find.byIcon(Icons.sort_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('字母顺序').last);
    await tester.pumpAndSettle();

    // Both groups start on their own "全部".
    _expectSelected(tester, 'garden-stage-all', '全部');
    _expectSelected(tester, 'garden-letter-all', '全部');

    await tester.tap(find.byKey(const ValueKey('garden-stage-seed')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('garden-letter-M')));
    await tester.pumpAndSettle();

    _expectSelected(tester, 'garden-stage-seed', '新芽');
    _expectSelected(tester, 'garden-letter-M', 'M');

    // The previous "全部" selections lose both the wash and the check mark.
    for (final key in ['garden-stage-all', 'garden-letter-all']) {
      final chip = _chip(tester, key);
      expect(chip.selected, isFalse);
      expect(_chipPart(key, find.byIcon(Icons.check_rounded)), findsNothing);
    }

    // An available but unselected stage keeps the rice-white chip colour.
    final bloom = _chip(tester, 'garden-stage-bloom');
    expect(bloom.selected, isFalse);
    expect(bloom.backgroundColor, _cardSurface);
    expect(
      tester
          .widget<Text>(_chipPart('garden-stage-bloom', find.text('开花')))
          .style
          ?.color,
      SproutColors.ink,
    );

    // A letter without results stays greyed out and disabled.
    final emptyLetter = _chip(tester, 'garden-letter-Q');
    expect(emptyLetter.onSelected, isNull);
    expect(emptyLetter.disabledColor, SproutColors.gardenDisabledFill);
    expect(
      tester
          .widget<Text>(_chipPart('garden-letter-Q', find.text('Q')))
          .style
          ?.color,
      SproutColors.gardenDisabledInk,
    );

    // Clearing filters returns both groups to their own "全部" with a mark.
    await tester.tap(find.text('清除筛选'));
    await tester.pumpAndSettle();
    _expectSelected(tester, 'garden-stage-all', '全部');
    _expectSelected(tester, 'garden-letter-all', '全部');
    expect(find.text('4 张'), findsOneWidget);
  });

  testWidgets('dictation button keeps its label and size while loading', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('garden-dictation-');
    final client = CoreClient.open(
      dataRoot: root.path,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    addTearDown(() {
      client.close();
      root.deleteSync(recursive: true);
    });

    final profile = client.createProfile(
      name: '小满',
      avatar: '🌱',
      mode: 'child',
    );
    final group = client.createGroup(profile.id, '绘本');
    client.addCard(
      profile.id,
      CardDraft(groupId: group.id, term: 'map', meaningZh: '地图'),
    );
    final state = _openGarden(client, profile, group);
    addTearDown(state.dispose);

    await tester.pumpWidget(_garden(state));
    await tester.pumpAndSettle();

    // "全部分组" opens the group chooser, which keeps the header button in
    // its loading state while the dialog is open.
    await tester.tap(find.byTooltip('分组'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部分组').last);
    await tester.pumpAndSettle();

    final dictation = find.widgetWithText(FilledButton, '随机听写');
    final idleSize = tester.getSize(dictation);
    await tester.tap(dictation);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    final loading = tester.widget<FilledButton>(dictation);
    expect(loading.onPressed, isNull);
    expect(
      find.descendant(
        of: dictation,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(find.text('随机听写'), findsOneWidget);
    expect(tester.getSize(dictation), idleSize);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    final restored = tester.widget<FilledButton>(dictation);
    expect(restored.onPressed, isNotNull);
    expect(
      find.descendant(
        of: dictation,
        matching: find.byIcon(Icons.headphones_rounded),
      ),
      findsOneWidget,
    );
  });
}
