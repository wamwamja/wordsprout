import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/dictation_screen.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';

Profile _profile() => Profile(
      id: 'profile-1',
      name: '小满',
      avatar: '🌱',
      mode: 'child',
      settings: settingsForMode('child'),
    );

WordCard _card(String term, {String reading = ''}) => WordCard(
      id: 'card-$term',
      profileId: 'profile-1',
      groupId: 'group-1',
      term: term,
      reading: reading,
      meaningZh: '释义',
      state: const StudyState(),
    );

Future<void> _pumpDictation(
  WidgetTester tester,
  List<WordCard> cards,
) async {
  final state = AppState();
  addTearDown(state.dispose);
  await tester.binding.setSurfaceSize(const Size(1200, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    AppScope(
      state: state,
      child: MaterialApp(
        theme: buildSproutTheme(),
        home: DictationScreen(
          profile: _profile(),
          groupId: 'group-1',
          groupName: '绘本',
          initialPlan: DictationPlan(
            availableCount: cards.length,
            cards: cards,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('dictation hides the spelling until the answer is submitted',
      (tester) async {
    await _pumpDictation(tester, [_card('penguin', reading: '/ˈpeŋ.ɡwɪn/')]);

    expect(find.text('听发音，写出这个单词'), findsOneWidget);
    expect(find.text('penguin'), findsNothing);
    expect(find.text('企鹅'), findsNothing);

    await tester.enterText(find.byType(TextField), '  PENGUIN ');
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();

    expect(find.text('答对了'), findsOneWidget);
    expect(find.text('penguin'), findsOneWidget);
    expect(find.text('/ˈpeŋ.ɡwɪn/'), findsOneWidget);

    await tester.tap(find.text('查看结果'));
    await tester.pumpAndSettle();

    expect(find.text('这一轮听写完成'), findsOneWidget);
    expect(find.text('答对 1 / 1 个'), findsOneWidget);
    expect(find.text('写错的词'), findsNothing);
  });

  testWidgets('wrong answers are listed at the end without changing answers',
      (tester) async {
    await _pumpDictation(tester, [_card('penguin')]);

    await tester.enterText(find.byType(TextField), 'penquin');
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();

    expect(find.text('写错了'), findsOneWidget);
    expect(find.text('你写的是「penquin」'), findsOneWidget);

    await tester.tap(find.text('查看结果'));
    await tester.pumpAndSettle();

    expect(find.text('答对 0 / 1 个'), findsOneWidget);
    expect(find.text('写错的词'), findsOneWidget);
    expect(find.text('你写的是「penquin」'), findsOneWidget);
  });
}
