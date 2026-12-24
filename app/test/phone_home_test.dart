import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/dictation_screen.dart';
import 'package:wordsprout/screens/home_screen.dart';
import 'package:wordsprout/screens/inbox_screen.dart';
import 'package:wordsprout/screens/onboarding_screen.dart';
import 'package:wordsprout/screens/profile_select_screen.dart';
import 'package:wordsprout/screens/recovery_screen.dart';
import 'package:wordsprout/screens/review_screen.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';

/// One throw-away core database for a widget test.
class _Fixture {
  _Fixture({
    required this.client,
    required this.root,
    required this.state,
    required this.profile,
    required this.group,
  });

  final CoreClient client;
  final Directory root;
  final AppState state;
  final Profile profile;
  final Group group;

  void dispose() {
    try {
      state.dispose();
      client.close();
    } finally {
      if (root.existsSync()) {
        root.deleteSync(recursive: true);
      }
    }
  }
}

_Fixture _seed({
  String profileName = '小满',
  String groupName = '英语单词',
  String mode = 'child',
  int cardCount = 2,
}) {
  final root = Directory.systemTemp.createTempSync('phone-home-');
  final client = CoreClient.open(
    dataRoot: root.path,
    libraryPath: '../build/core/libwordsprout.dylib',
  );
  final profile = client.createProfile(
    name: profileName,
    avatar: '🌱',
    mode: mode,
  );
  final group = client.createGroup(profile.id, groupName);
  for (var i = 0; i < cardCount; i++) {
    client.addCard(
      profile.id,
      CardDraft(groupId: group.id, term: 'word$i', meaningZh: '释义$i'),
    );
  }
  final state = AppState(client: client);
  state.profile = client.getProfile(profile.id);
  state.group = group;
  state.groups = client.listGroups(profile.id);
  state.home = client.home(profile.id, group.id);
  state.garden = client.gardenSummary(profile.id, groupId: group.id);
  state.inboxDrafts = client.listInbox(profile.id);
  state.phase = AppPhase.home;
  return _Fixture(
    client: client,
    root: root,
    state: state,
    profile: profile,
    group: group,
  );
}

Future<void> _pumpHome(
  WidgetTester tester,
  AppState state, {
  required Size size,
  double textScale = 1.0,
}) async {
  tester.binding.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.binding.platformDispatcher.clearTextScaleFactorTestValue);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AppScope(
      state: state,
      child: MaterialApp(theme: buildSproutTheme(), home: const HomeScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openAndCloseProfileSheet(WidgetTester tester) async {
  await tester.tap(find.text('小满').first);
  await tester.pumpAndSettle();
  expect(find.text('谁在学？'), findsOneWidget);
  await tester.tapAt(const Offset(8, 8));
  await tester.pumpAndSettle();
  expect(find.text('谁在学？'), findsNothing);
}

Future<void> _openAndCloseGroupSheet(WidgetTester tester) async {
  await tester.tap(find.text('英语单词').first);
  await tester.pumpAndSettle();
  expect(find.text('切换分组'), findsOneWidget);
  await tester.tapAt(const Offset(8, 8));
  await tester.pumpAndSettle();
  expect(find.text('切换分组'), findsNothing);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('phone and medium home layouts never overflow', (tester) async {
    final fixture = _seed();
    addTearDown(fixture.dispose);

    for (final size in const [
      Size(360, 800),
      Size(411, 891),
      Size(800, 1280),
    ]) {
      await _pumpHome(tester, fixture.state, size: size);

      expect(tester.takeException(), isNull, reason: 'overflow at $size');
      // Brand, profile and group are all on screen and usable.
      expect(find.text('词芽'), findsOneWidget);
      expect(find.text('小满'), findsWidgets);
      expect(find.text('英语单词'), findsWidgets);
      expect(find.text('认识新条目 · 2 张'), findsOneWidget);
      expect(
        find.text('认识新条目 · 2 张').hitTestable(),
        findsOneWidget,
        reason: 'primary action missing at $size',
      );

      await _openAndCloseProfileSheet(tester);
      await _openAndCloseGroupSheet(tester);
      expect(tester.takeException(), isNull, reason: 'sheets at $size');

      // The full-width action buttons at the bottom stay reachable by scroll.
      await tester.ensureVisible(find.text('记一个'));
      await tester.pumpAndSettle();
      expect(find.text('记一个').hitTestable(), findsOneWidget);
      expect(find.text('生词收件箱').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'actions at $size');
    }
  });

  testWidgets('home keeps working at 1.3 text on the narrow phones', (
    tester,
  ) async {
    final fixture = _seed();
    addTearDown(fixture.dispose);

    for (final size in const [Size(360, 800), Size(411, 891)]) {
      await _pumpHome(tester, fixture.state, size: size, textScale: 1.3);
      expect(tester.takeException(), isNull, reason: 'overflow at $size 1.3x');
      expect(find.text('词芽'), findsOneWidget);
      expect(find.text('认识新条目 · 2 张').hitTestable(), findsOneWidget);
      await tester.ensureVisible(find.text('生词收件箱'));
      await tester.pumpAndSettle();
      expect(find.text('生词收件箱').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('long profile and group names ellipsize in the phone header', (
    tester,
  ) async {
    const profileName = '超级无敌爱读绘本的小满同学';
    const groupName = '英语单词与自然拼读超长分组名';
    final fixture = _seed(profileName: profileName, groupName: groupName);
    addTearDown(fixture.dispose);

    await _pumpHome(
      tester,
      fixture.state,
      size: const Size(360, 800),
      textScale: 1.3,
    );
    expect(tester.takeException(), isNull);

    final profile = tester.widget<Text>(find.text(profileName).first);
    expect(profile.maxLines, 1);
    expect(profile.overflow, TextOverflow.ellipsis);
    final group = tester.widget<Text>(find.text(groupName).first);
    expect(group.maxLines, 1);
    expect(group.overflow, TextOverflow.ellipsis);

    // Both long chips are still tappable.
    await tester.tap(find.text(profileName).first);
    await tester.pumpAndSettle();
    expect(find.text('谁在学？'), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(groupName).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(groupName).first);
    await tester.pumpAndSettle();
    expect(find.text('切换分组'), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('adult review grades become a tappable 2x2 grid at 360', (
    tester,
  ) async {
    final fixture = _seed(mode: 'adult', cardCount: 1);
    addTearDown(fixture.dispose);
    final plan = fixture.client.buildSession(
      fixture.profile.id,
      fixture.group.id,
    );

    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('wordsprout/platform'),
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('wordsprout/platform'),
        null,
      ),
    );

    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppScope(
        state: fixture.state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: ReviewScreen(
            plan: plan,
            profile: fixture.profile,
            groupId: fixture.group.id,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Review keeps the phone awake while it is on screen.
    expect(
      calls
          .where((call) => call.method == 'setKeepScreenOn')
          .map((call) => (call.arguments as Map)['on']),
      contains(true),
    );

    expect(tester.takeException(), isNull);
    await tester.tap(find.text('看答案'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final again = tester.getCenter(find.text('忘了'));
    final hard = tester.getCenter(find.text('有点难'));
    final good = tester.getCenter(find.text('记得'));
    final easy = tester.getCenter(find.text('太简单'));

    // Two rows of two: the top pair shares a baseline and the bottom pair sits
    // clearly below it.
    expect(again.dy, closeTo(hard.dy, 1));
    expect(good.dy, closeTo(easy.dy, 1));
    expect(good.dy, greaterThan(again.dy + 20));
    expect(again.dx, lessThan(hard.dx));
    expect(good.dx, lessThan(easy.dx));

    await tester.ensureVisible(find.text('忘了'));
    await tester.pumpAndSettle();
    for (final label in ['忘了', '有点难', '记得', '太简单']) {
      expect(find.text(label).hitTestable(), findsOneWidget, reason: label);
    }

    // Leaving the screen restores the normal screen timeout.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(
      calls
          .where((call) => call.method == 'setKeepScreenOn')
          .map((call) => (call.arguments as Map)['on']),
      containsAllInOrder([true, false]),
    );
  });

  testWidgets('onboarding, profiles, recovery, inbox and dictation fit 360', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    tester.binding.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(
      tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
    );

    // Welcome and the profile form (the mode cards are the tightest row).
    final onboarding = AppState();
    addTearDown(onboarding.dispose);
    await tester.pumpWidget(
      AppScope(
        state: onboarding,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: const OnboardingScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'onboarding welcome');
    Rect optionBounds(String text) => tester.getRect(
      find.ancestor(
        of: find.text(text),
        matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
      ),
    );
    final restore = optionBounds('从备份开始');
    final join = optionBounds('加入家庭词库');
    expect(join.top - restore.bottom, greaterThanOrEqualTo(12));
    expect(join.left, restore.left);
    expect(join.width, restore.width);
    await tester.tap(find.text('开始'));
    await tester.pumpAndSettle();
    expect(find.text('先给这个档案起个名字'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'onboarding profile form');

    // Profile picker with a long name.
    const longProfile = '超级无敌爱读绘本的小满同学';
    final fixture = _seed(profileName: longProfile, groupName: '英语单词');
    addTearDown(fixture.dispose);
    fixture.state.profiles = fixture.client.listProfiles();
    fixture.state.phase = AppPhase.profiles;
    await tester.pumpWidget(
      AppScope(
        state: fixture.state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: const ProfileSelectScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'profile select');
    final profileName = tester.widget<Text>(find.text(longProfile).first);
    expect(profileName.maxLines, 1);
    expect(profileName.overflow, TextOverflow.ellipsis);
    expect(find.text('新档案'), findsOneWidget);

    // Recovery keeps both paths on screen.
    final recovery = AppState();
    recovery.recoveryReason = '数据库文件损坏，无法读取。';
    addTearDown(recovery.dispose);
    await tester.pumpWidget(
      AppScope(
        state: recovery,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: const RecoveryScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'recovery');
    expect(find.text('从最近的自动快照恢复'), findsOneWidget);
    expect(find.text('从备份文件恢复…'), findsOneWidget);

    // Inbox row with actions and long group label.
    fixture.client.saveInboxDraft(
      fixture.profile.id,
      InboxDraftInput(
        groupId: fixture.group.id,
        term: 'penguin',
        reading: '/ˈpeŋ.ɡwɪn/',
        meaningZh: '企鹅',
      ),
    );
    await tester.pumpWidget(
      AppScope(
        state: fixture.state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: const InboxScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'inbox');
    expect(find.text('保存为卡片'), findsOneWidget);
    expect(find.text('继续补全'), findsOneWidget);

    // Dictation round and answer result.
    final plan = fixture.client.dictation(
      fixture.profile.id,
      fixture.group.id,
      1,
    );
    await tester.pumpWidget(
      AppScope(
        state: fixture.state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: DictationScreen(
            profile: fixture.profile,
            groupId: fixture.group.id,
            groupName: '英语单词与自然拼读超长分组名',
            initialPlan: plan,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'dictation round');
    await tester.enterText(find.byType(TextField), 'penguin');
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'dictation result');
    expect(find.text('写错了'), findsOneWidget);
  });
}
