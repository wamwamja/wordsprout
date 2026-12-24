import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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

WordCard _card() => const WordCard(
      id: 'c1',
      profileId: 'p1',
      groupId: 'g1',
      term: 'penguin',
      meaningZh: '企鹅',
      stage: 'leaf',
      needsCare: true,
    );

Future<void> _pump(WidgetTester tester,
    {required bool manage, Profile profile = _profile}) async {
  await tester.binding.setSurfaceSize(const Size(900, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    AppScope(
      state: AppState(),
      child: MaterialApp(
        theme: buildSproutTheme(),
        home: Scaffold(
          body: CardDetailSheet(
            card: _card(),
            profile: profile,
            manage: manage,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the learner garden never labels a card as needs-care',
      (tester) async {
    await _pump(tester, manage: false);
    expect(find.text('需要照顾'), findsNothing);
  });

  testWidgets('the parent content view still shows the needs-care hint',
      (tester) async {
    await _pump(tester, manage: true);
    expect(find.text('需要照顾'), findsOneWidget);
  });

  testWidgets('an adult learner is not told to fetch a parent', (tester) async {
    const adult = Profile(
      id: 'p2',
      name: '爸爸',
      avatar: '🦊',
      mode: 'adult',
      settings: ProfileSettings(),
    );
    await _pump(tester, manage: false, profile: adult);
    expect(find.textContaining('请让家长'), findsNothing);
    expect(find.textContaining('家长区'), findsOneWidget);
  });
}
