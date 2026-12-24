import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/study_records_screen.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';
import 'package:wordsprout/widgets/study_charts.dart';
import 'package:wordsprout_study/review_clock.dart';

class _Watch extends Fake implements Stopwatch {
  bool running = false;
  int ticksMs = 0;
  void advance(int ms) {
    if (running) ticksMs += ms;
  }

  @override
  int get elapsedMilliseconds => ticksMs;
  @override
  void start() => running = true;
  @override
  void stop() => running = false;
  @override
  void reset() => ticksMs = 0;
}

void main() {
  testWidgets('only visible time counts across both phases and undo', (
    tester,
  ) async {
    final watch = _Watch();
    final clock = ReviewClock(watch: watch);
    addTearDown(clock.dispose);
    watch.advance(300);
    await tester.pumpWidget(const SizedBox());
    watch.advance(8000);
    clock.didChangeAppLifecycleState(AppLifecycleState.paused);
    watch.advance(30000);
    clock.didChangeAppLifecycleState(AppLifecycleState.resumed);
    clock.reveal();
    watch.advance(300);
    await tester.pumpWidget(const SizedBox());
    watch.advance(1250);
    clock.suspend();
    watch.advance(4000);
    clock.resume();
    watch.advance(750);
    clock.suspend();
    watch.advance(2000);
    expect(clock.recallMs, 8000);
    expect(clock.answerMs, 2000);
    clock.prompt();
    clock.undo(8000);
    await tester.pumpWidget(const SizedBox());
    watch.advance(600);
    expect(clock.recallMs, 8000);
    expect(clock.answerMs, 600);
  });
  for (final size in [
    const Size(320, 700),
    const Size(920, 760),
    const Size(1180, 840),
  ]) {
    testWidgets('study records use persisted daily grades at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final root = Directory.systemTemp.createTempSync('records-');
      final client = CoreClient.open(
        dataRoot: root.path,
        libraryPath:
            Platform.environment['WORDSPROUT_CORE_LIB'] ??
            '../build/core/libwordsprout.dylib',
      );
      final profile = client.createProfile(
        name: '小满',
        avatar: '🌱',
        mode: 'adult',
      );
      final group = client.createGroup(profile.id, '绘本');
      client.createGroup(profile.id, '课本');
      final state = AppState(client: client)
        ..profile = profile
        ..group = group
        ..groups = client.listGroups(profile.id);
      addTearDown(() {
        state.dispose();
        client.close();
        root.deleteSync(recursive: true);
      });
      client.addCard(
        profile.id,
        CardDraft(groupId: group.id, term: 'garden', meaningZh: '花园'),
      );
      final plan = client.buildSession(profile.id, group.id);
      final item = client.reveal(plan.sessionId, plan.current.itemId);
      client.submit(
        plan.sessionId,
        item.itemId,
        newUuid(),
        'good',
        recallMs: 8000,
        answerMs: 2000,
      );
      final report = client.studyStats(profile.id, group.id);
      expect(report['days'][report['today']]['timed'], 1);
      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            theme: buildSproutTheme(),
            home: const StudyRecordsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('学习用时 10.0 秒'), findsOneWidget);
      expect(find.text('学习日历'), findsOneWidget);
      expect(find.text('未来 7 天到期'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(find.text('这一天没有学习记录'), findsOneWidget);
      await tester.tap(find.text('7 天'));
      await tester.pumpAndSettle();
      expect(tester.widget<DailyChart>(find.byType(DailyChart)).days.length, 7);
      final link = find.text('查看记录 · 1 张卡');
      await tester.ensureVisible(link);
      await tester.pumpAndSettle();
      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(find.textContaining('garden'), findsOneWidget);
      expect(find.textContaining('回忆 8.0 秒 · 核对 2.0 秒'), findsOneWidget);
      await tester.tap(find.textContaining('garden'));
      await tester.pumpAndSettle();
      expect(find.text('garden 的复习历史'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(StudyCalendar), findsOneWidget);
      expect(tester.takeException(), isNull);
      tester.binding.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(
        tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
