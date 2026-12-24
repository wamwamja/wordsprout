import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/card_edit_screen.dart';
import 'package:wordsprout/screens/garden_screen.dart';
import 'package:wordsprout/screens/inbox_screen.dart';
import 'package:wordsprout/screens/review_screen.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';

String _libraryPath() => '../build/core/libwordsprout.dylib';

String _tempRoot(String tag) => '${Directory.current.path}/build/v13-$tag-'
    '${DateTime.now().microsecondsSinceEpoch}';

/// Opens the real C core against a throw-away data directory. The returned
/// cleanup keeps the app/build folder tidy even when an expectation fails.
({CoreClient client, String root}) _openCore(String tag) {
  final root = _tempRoot(tag);
  final client = CoreClient.open(
    dataRoot: root,
    libraryPath: _libraryPath(),
  );
  return (client: client, root: root);
}

void _cleanup(CoreClient client, String root) {
  try {
    client.close();
  } catch (_) {}
  try {
    final directory = Directory(root);
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  } catch (_) {}
}

Profile _createProfile(CoreClient client, String name) {
  return client.createProfile(name: name, avatar: '🌱', mode: 'child');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('inbox draft can be saved lightly, completed and converted', () {
    final opened = _openCore('inbox');
    final client = opened.client;
    try {
      final profile = _createProfile(client, '小满');
      final group = client.createGroup(profile.id, '英语单词');

      final draft = client.saveInboxDraft(
        profile.id,
        const InboxDraftInput(term: ' penguin '),
      );
      expect(draft.term, 'penguin');
      expect(draft.meaningZh, isEmpty);
      expect(draft.groupId, isNull);
      expect(draft.hasMeaning, isFalse);
      expect(client.listInbox(profile.id), hasLength(1));

      final updated = client.saveInboxDraft(
        profile.id,
        InboxDraftInput(
          draftId: draft.id,
          groupId: group.id,
          term: 'penguin',
          meaningZh: '企鹅',
          imageEmoji: '🐧',
        ),
      );
      expect(updated.id, draft.id);
      expect(updated.groupId, group.id);
      expect(updated.meaningZh, '企鹅');
      expect(updated.imageEmoji, '🐧');

      final card = client.convertInboxDraft(profile.id, updated.id, group.id);
      expect(card.term, 'penguin');
      expect(card.profileId, profile.id);
      expect(card.groupId, group.id);
      expect(card.meaningZh, '企鹅');
      expect(card.imageEmoji, '🐧');
      expect(card.state.isNew, isTrue);
      expect(client.listInbox(profile.id), isEmpty);

      final cards = client.listCards(profile.id, groupId: group.id);
      expect(cards, hasLength(1));
      expect(cards.single.id, card.id);

      // A second draft with the same word is rejected but the first converted
      // card keeps the term, so a fresh draft can still be converted.
      final pending = client.saveInboxDraft(
        profile.id,
        const InboxDraftInput(term: 'penguin', meaningZh: '企鹅'),
      );
      expect(
        () => client.convertInboxDraft(profile.id, pending.id, group.id),
        throwsA(isA<CoreException>()
            .having((error) => error.isDuplicate, 'isDuplicate', isTrue)
            .having((error) => error.detail, 'detail', isNotEmpty)),
      );
      // The failed conversion keeps the draft and its media-safe state.
      expect(client.listInbox(profile.id), hasLength(1));

      client.deleteInboxDraft(profile.id, pending.id);
      expect(client.listInbox(profile.id), isEmpty);
    } finally {
      _cleanup(client, opened.root);
    }
  });

  test('copy card keeps shared content but not notes or progress', () {
    final opened = _openCore('copy');
    final client = opened.client;
    try {
      final sourceProfile = _createProfile(client, '小满');
      final sourceGroup = client.createGroup(sourceProfile.id, '英语单词');
      final sourceCard = client.addCard(
        sourceProfile.id,
        CardDraft(
          groupId: sourceGroup.id,
          term: 'penguin',
          reading: '/ˈpeŋ.ɡwɪn/',
          meaningZh: '企鹅',
          imageEmoji: '🐧',
          example: 'The penguin can swim.',
          source: '绘本',
          note: '小满的私人备注',
        ),
      );
      // Give the source card some progress so the new copy is provably new.
      final plan =
          client.buildSession(sourceProfile.id, sourceGroup.id);
      client.reveal(plan.sessionId, plan.current.itemId);
      client.submit(plan.sessionId, plan.current.itemId, newUuid(), 'good');

      final targetProfile = _createProfile(client, '爸爸');
      final targetGroup = client.createGroup(targetProfile.id, '英语单词');

      final copied = client.copyCard(
        sourceProfile.id,
        sourceCard.id,
        targetProfileId: targetProfile.id,
        targetGroupId: targetGroup.id,
      );
      expect(copied.id, isNot(sourceCard.id));
      expect(copied.profileId, targetProfile.id);
      expect(copied.groupId, targetGroup.id);
      expect(copied.term, 'penguin');
      expect(copied.reading, '/ˈpeŋ.ɡwɪn/');
      expect(copied.meaningZh, '企鹅');
      expect(copied.imageEmoji, '🐧');
      expect(copied.example, 'The penguin can swim.');
      expect(copied.source, '绘本');
      expect(copied.note, isEmpty);
      expect(copied.state.isNew, isTrue);

      final sourceAfter = client.getCard(sourceProfile.id, sourceCard.id);
      expect(sourceAfter.note, '小满的私人备注');
      expect(sourceAfter.state.state, 'learning');

      // Copying the same word into the same target group reports a duplicate
      // and points at the existing target card.
      expect(
        () => client.copyCard(
          sourceProfile.id,
          sourceCard.id,
          targetProfileId: targetProfile.id,
          targetGroupId: targetGroup.id,
        ),
        throwsA(isA<CoreException>()
            .having((error) => error.code, 'code', 4)
            .having((error) => error.detail, 'detail', copied.id)),
      );

      // Copying into the source group itself is a user-level argument error.
      expect(
        () => client.copyCard(
          sourceProfile.id,
          sourceCard.id,
          targetProfileId: sourceProfile.id,
          targetGroupId: sourceGroup.id,
        ),
        throwsA(isA<CoreException>()
            .having((error) => error.code, 'code', 1)),
      );

      // The two cards are independent snapshots: deleting the source card
      // (after archiving it, as the UI requires) leaves the copy intact.
      client.archiveCard(sourceProfile.id, sourceCard.id);
      client.deleteCard(sourceProfile.id, sourceCard.id);
      expect(client.listCards(sourceProfile.id), isEmpty);
      final targetCards =
          client.listCards(targetProfile.id, groupId: targetGroup.id);
      expect(targetCards, hasLength(1));
      expect(targetCards.single.term, 'penguin');
      expect(targetCards.single.state.isNew, isTrue);
      expect(client.getCard(targetProfile.id, copied.id).term, 'penguin');
    } finally {
      _cleanup(client, opened.root);
    }
  });

  test('undo restores the pre-rating state, quota and rejects repetition', () {
    final opened = _openCore('undo');
    final client = opened.client;
    try {
      final profile = _createProfile(client, '小满');
      final group = client.createGroup(profile.id, '英语单词');
      final penguin = client.addCard(
        profile.id,
        CardDraft(groupId: group.id, term: 'penguin', meaningZh: '企鹅'),
      );
      client.addCard(
        profile.id,
        CardDraft(groupId: group.id, term: 'apple', meaningZh: '苹果'),
      );
      expect(client.home(profile.id, group.id).availableNewCount, 2);

      final plan = client.buildSession(profile.id, group.id);
      expect(plan.totalStart, 2);
      final revealed = client.reveal(plan.sessionId, plan.current.itemId);
      expect(revealed.card.id, penguin.id);
      final outcome = client.submit(
        plan.sessionId,
        plan.current.itemId,
        newUuid(),
        'good',
      );
      expect(outcome.completed, isFalse);
      expect(client.getCard(profile.id, penguin.id).state.state, 'learning');
      expect(client.home(profile.id, group.id).availableNewCount, 1);

      final undo = client.undoLastReview(plan.sessionId);
      expect(undo.completed, isFalse);
      expect(undo.card.id, penguin.id);
      expect(undo.card.state.isNew, isTrue);
      expect(undo.item.itemId, plan.current.itemId);
      expect(undo.item.card.term, 'penguin');
      expect(undo.log.applied, isFalse);
      expect(undo.log.revertedAt, isNotNull);
      // The first new card's daily quota is returned.
      expect(client.home(profile.id, group.id).availableNewCount, 2);

      final history = client.cardHistory(profile.id, penguin.id);
      expect(history, hasLength(1));
      expect(history.single.isReverted, isTrue);
      expect(history.single.revertedAt, isNotNull);

      // The undo slot is consumed exactly once.
      expect(
        () => client.undoLastReview(plan.sessionId),
        throwsA(isA<CoreException>()
            .having((error) => error.code, 'code', 12)),
      );

      // The returned item is on its answer side, so rating can continue
      // without another reveal.
      final retry = client.submit(
        plan.sessionId,
        undo.item.itemId,
        newUuid(),
        'good',
      );
      expect(retry.duplicate, isFalse);
      expect(retry.log.applied, isTrue);
      expect(client.getCard(profile.id, penguin.id).state.state, 'learning');
      expect(client.home(profile.id, group.id).availableNewCount, 1);
    } finally {
      _cleanup(client, opened.root);
    }
  });

  testWidgets('card edit screen can save a bare word to the inbox',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final opened = _openCore('edit-inbox-widget');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    CardEditResult? result;
    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: _EditHost(
            screen: CardEditScreen(profile: profile, group: group),
            onResult: (value) => result = value,
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开录入'));
    await tester.pumpAndSettle();
    expect(find.text('记一个'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField).first, 'penguin');
    await tester.tap(find.text('存到收件箱'));
    await tester.pumpAndSettle();

    expect(result?.savedToInbox, isTrue);
    expect(client.listCards(profile.id), isEmpty);
    final drafts = client.listInbox(profile.id);
    expect(drafts, hasLength(1));
    expect(drafts.single.term, 'penguin');
    expect(drafts.single.meaningZh, isEmpty);
    expect(state.inboxCount, 1);
  });

  testWidgets('draft mode prefills the form and converts after completing',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final opened = _openCore('edit-draft-widget');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final draft = client.saveInboxDraft(
      profile.id,
      InboxDraftInput(
        groupId: group.id,
        term: 'penguin',
        reading: '/ˈpeŋ.ɡwɪn/',
        imageEmoji: '🐧',
      ),
    );
    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    state.inboxDrafts = client.listInbox(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    CardEditResult? result;
    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: _EditHost(
            screen: CardEditScreen(
              profile: profile,
              group: group,
              draft: draft,
            ),
            onResult: (value) => result = value,
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开录入'));
    await tester.pumpAndSettle();

    expect(find.text('补全生词'), findsOneWidget);
    expect(find.text('保存草稿'), findsOneWidget);
    expect(find.text('保存为卡片'), findsOneWidget);
    expect(find.text('🐧'), findsWidgets);

    // The emoji count as the picture side, so the draft can convert once the
    // form is saved even before a meaning is filled in; fill it anyway here.
    await tester.enterText(find.byType(TextFormField).at(1), '企鹅');
    await tester.ensureVisible(find.text('保存为卡片'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存为卡片'));
    await tester.pumpAndSettle();

    expect(result?.card, isNotNull);
    expect(result?.card!.term, 'penguin');
    expect(result?.card!.meaningZh, '企鹅');
    expect(result?.card!.imageEmoji, '🐧');
    expect(client.listInbox(profile.id), isEmpty);
    final cards = client.listCards(profile.id, groupId: group.id);
    expect(cards, hasLength(1));
    expect(cards.single.state.isNew, isTrue);
  });

  testWidgets('manage detail copies a card to another family profile',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final opened = _openCore('copy-widget');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final card = client.addCard(
      profile.id,
      CardDraft(
        groupId: group.id,
        term: 'penguin',
        meaningZh: '企鹅',
        imageEmoji: '🐧',
        note: '小满的私人备注',
      ),
    );
    final targetProfile = _createProfile(client, '爸爸');
    final targetGroup = client.createGroup(targetProfile.id, '英语单词');
    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: _SheetHost(
            sheet: CardDetailSheet(
              card: card,
              profile: profile,
              manage: true,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开详情'));
    await tester.pumpAndSettle();
    expect(find.text('复制给家人'), findsOneWidget);

    await tester.tap(find.text('复制给家人'));
    await tester.pumpAndSettle();
    expect(find.text('选择档案'), findsOneWidget);

    await tester.tap(find.text('🌱 爸爸'));
    await tester.pumpAndSettle();
    expect(find.text('选择分组'), findsOneWidget);
    await tester.tap(find.text('英语单词'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pumpAndSettle();

    expect(find.textContaining('已复制「penguin」到 爸爸 › 英语单词'), findsOneWidget);
    final targetCards =
        client.listCards(targetProfile.id, groupId: targetGroup.id);
    expect(targetCards, hasLength(1));
    expect(targetCards.single.term, 'penguin');
    expect(targetCards.single.note, isEmpty);
    expect(targetCards.single.state.isNew, isTrue);
  });

  testWidgets('inbox screen converts a draft into a real card', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final opened = _openCore('inbox-widget');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final draft = client.saveInboxDraft(
      profile.id,
      InboxDraftInput(
        groupId: group.id,
        term: 'penguin',
        reading: '/ˈpeŋ.ɡwɪn/',
        meaningZh: '企鹅',
      ),
    );
    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    state.inboxDrafts = client.listInbox(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: const InboxScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('生词收件箱 · 1'), findsOneWidget);
    expect(find.text('penguin'), findsOneWidget);
    expect(find.text('企鹅'), findsOneWidget);
    expect(find.textContaining('建议分组：英语单词'), findsOneWidget);
    expect(find.text('收件箱是空的'), findsNothing);

    await tester.tap(find.text('保存为卡片'));
    await tester.pumpAndSettle();
    expect(find.text('把「penguin」保存为卡片'), findsOneWidget);

    await tester
        .tap(find.widgetWithText(FilledButton, '保存为卡片'));
    await tester.pumpAndSettle();

    expect(find.text('收件箱是空的'), findsOneWidget);
    expect(find.text('已保存为卡片「penguin」'), findsOneWidget);
    final cards = client.listCards(profile.id, groupId: group.id);
    expect(cards, hasLength(1));
    expect(cards.single.id, isNot(draft.id));
    expect(cards.single.meaningZh, '企鹅');
    expect(cards.single.state.isNew, isTrue);
    expect(client.listInbox(profile.id), isEmpty);
    expect(state.inboxCount, 0);
  });

  testWidgets('review undo returns to the answer face and can re-rate',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final opened = _openCore('undo-widget');
    final client = opened.client;
    final profile = _createProfile(client, '小满');
    final group = client.createGroup(profile.id, '英语单词');
    final card = client.addCard(
      profile.id,
      CardDraft(groupId: group.id, term: 'penguin', meaningZh: '企鹅'),
    );
    final plan = client.buildSession(profile.id, group.id);
    final state = AppState(client: client);
    state.profile = profile;
    state.group = group;
    state.groups = client.listGroups(profile.id);
    addTearDown(() {
      state.dispose();
      _cleanup(client, opened.root);
    });

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: ReviewScreen(
            plan: plan,
            profile: profile,
            groupId: group.id,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('看答案'), findsOneWidget);

    await tester.tap(find.text('看答案'));
    await tester.pumpAndSettle();
    expect(find.text('记住了'), findsOneWidget);

    await tester.tap(find.text('记住了'));
    await tester.pumpAndSettle();
    expect(find.text('这一批和 1 个内容见了面'), findsOneWidget);
    expect(find.text('撤销上一张'), findsOneWidget);
    expect(client.getCard(profile.id, card.id).state.state, 'learning');

    await tester.tap(find.text('撤销上一张'));
    await tester.pumpAndSettle();

    // Back on the answer face of the same card, no summary, state restored.
    expect(find.text('这一批和 1 个内容见了面'), findsNothing);
    expect(find.text('记住了'), findsOneWidget);
    expect(find.text('企鹅'), findsOneWidget);
    expect(find.text('撤销上一张'), findsNothing);
    expect(client.getCard(profile.id, card.id).state.isNew, isTrue);

    // Rating again writes exactly one effective log.
    await tester.tap(find.text('记住了'));
    await tester.pumpAndSettle();
    expect(find.text('这一批和 1 个内容见了面'), findsOneWidget);
    expect(client.getCard(profile.id, card.id).state.state, 'learning');
    final history = client.cardHistory(profile.id, card.id);
    expect(history.where((log) => log.applied), hasLength(1));
    expect(history.where((log) => log.isReverted), hasLength(1));
  });
}

/// Hosts a CardEditScreen behind a route bump so the test can observe the
/// CardEditResult returned when the screen pops.
class _EditHost extends StatelessWidget {
  const _EditHost({required this.screen, required this.onResult});

  final CardEditScreen screen;
  final ValueChanged<CardEditResult?> onResult;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              final result = await Navigator.of(context).push<CardEditResult>(
                MaterialPageRoute(builder: (_) => screen),
              );
              onResult(result);
            },
            child: const Text('打开录入'),
          ),
        ),
      ),
    );
  }
}

/// Hosts a bottom sheet so copy/archive actions can pop it normally.
class _SheetHost extends StatelessWidget {
  const _SheetHost({required this.sheet});

  final Widget sheet;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => FilledButton(
            onPressed: () => showModalBottomSheet<bool>(
              context: context,
              isScrollControlled: true,
              builder: (_) => sheet,
            ),
            child: const Text('打开详情'),
          ),
        ),
      ),
    );
  }
}
