import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/app.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/state/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('onboarding, first review and home render', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = '${Directory.current.path}/build/app-flow-'
        '${DateTime.now().microsecondsSinceEpoch}';
    final client = CoreClient.open(
      dataRoot: root,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    final state = AppState(client: client);
    await state.bootstrap();
    expect(state.phase, AppPhase.onboarding);

    await tester.pumpWidget(WordSproutApp(state: state));
    await tester.pumpAndSettle();
    expect(find.text('只记录你们真正遇到的英语单词。'), findsOneWidget);

    await tester.tap(find.text('开始'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextFormField).first, '小满');
    await tester.pump();
    await tester.tap(find.text('下一步：创建分组'));
    await tester.pumpAndSettle();
    expect(find.text('创建一个学习分组'), findsOneWidget);

    await tester.tap(find.text('下一步：记第一个单词'));
    await tester.pumpAndSettle();
    expect(find.text('记下第一个单词'), findsOneWidget);

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'penguin');
    await tester.enterText(fields.at(1), '企鹅');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '保存').first);
    await tester.pumpAndSettle();
    expect(find.text('第一颗种子已经种下'), findsOneWidget);

    await tester.tap(find.text('试一次复习'));
    await tester.pumpAndSettle();
    expect(find.text('看答案'), findsOneWidget);
    expect(find.text('请家长读中文提示，让孩子说出英文。'), findsOneWidget);
    // The header follows the actual prompt, not just the profile mode.
    expect(find.text('读中文，说英文'), findsOneWidget);

    await tester.tap(find.text('看答案'));
    await tester.pumpAndSettle();
    expect(find.text('penguin'), findsOneWidget);
    expect(find.text('记住了'), findsOneWidget);

    await tester.tap(find.text('记住了'));
    await tester.pumpAndSettle();
    expect(find.text('这一批和 1 个内容见了面'), findsOneWidget);
    // 6.3: the summary can go on to the garden instead of only ending.
    expect(find.text('去花园看看'), findsOneWidget);

    await tester.tap(find.text('去花园看看'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.textContaining('的花园'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('今天已经见过面了'), findsOneWidget);

    // v1.2 home summary lists each group's due count using the same queue
    // filters. The first card is still in its learning step, so it is not due.
    expect(find.text('各组到期'), findsOneWidget);
    expect(find.text('0 张到期'), findsOneWidget);
    final report = client.studyStats(state.profile!.id, state.group!.id);
    expect(report['days'][report['today']]['timed'], 1);
    await tester.tap(find.text('学习记录'));
    await tester.pumpAndSettle();
    expect(find.text('最近 7 天'), findsOneWidget);
    expect(find.text('1 次'), findsOneWidget);
    expect(find.text('复习首答记得率'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('看看全部'));
    await tester.pumpAndSettle();
    expect(find.text('1 张'), findsOneWidget);
    expect(find.text('penguin'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('今天已经见过面了'), findsOneWidget);

    // Add a second card and check the home count and garden detail.
    await tester.tap(find.text('记一个').last);
    await tester.pumpAndSettle();
    final secondCardFields = find.byType(TextField);
    await tester.enterText(secondCardFields.at(0), 'apple');
    await tester.enterText(secondCardFields.at(1), '苹果');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '保存').first);
    await tester.pumpAndSettle();
    expect(find.text('有 1 个新条目在等你'), findsOneWidget);
    // 6.3: the action button names the starting batch size.
    expect(find.text('认识新条目 · 1 张'), findsOneWidget);

    final studyNow = find.text('现在学这个');
    expect(studyNow, findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(studyNow, findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(studyNow, findsNothing);

    await tester.tap(find.text('看看全部'));
    await tester.pumpAndSettle();
    expect(find.text('apple'), findsOneWidget);
    await tester.tap(find.text('apple'));
    await tester.pumpAndSettle();
    expect(find.text('苹果'), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    // The child home protects the parent area with a two-second hold.
    final gate = find.byTooltip('家长区');
    expect(gate, findsOneWidget);
    final gesture = await tester.startGesture(tester.getCenter(gate));
    await tester.pump(const Duration(seconds: 3));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('今天的情况'), findsOneWidget);
    expect(find.text('内容管理'), findsWidgets);

    await tester.tap(find.text('学习设置').first);
    await tester.pumpAndSettle();
    expect(find.text('每日新条目：2 个'), findsOneWidget);

    await tester.tap(find.text('电视共享'));
    await tester.pumpAndSettle();
    expect(find.text('允许电视复习'), findsOneWidget);
    expect(find.textContaining('还没有配对'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
    Directory(root).deleteSync(recursive: true);
  });
}
