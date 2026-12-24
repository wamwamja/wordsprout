import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/app_storage.dart';
import 'package:wordsprout_tv/src/core/media_cache.dart';
import 'package:wordsprout_tv/src/core/models.dart';
import 'package:wordsprout_tv/src/core/review_controller.dart';
import 'package:wordsprout_tv/src/ui/material.dart';
import 'package:wordsprout_tv/src/ui/review_page.dart';
import 'package:wordsprout_tv/src/ui/study_ui.dart';
import 'package:wordsprout_tv/src/ui/tv_ui.dart';

class FakeReviewSession extends ChangeNotifier implements ReviewSession {
  FakeReviewSession(
    this._cards, {
    this.rejectOnRate = false,
    this.remainingDue,
    this.mediaCache,
  });

  final List<TvCard> _cards;
  final bool rejectOnRate;
  final int? remainingDue;
  final MediaCache? mediaCache;
  bool _rejected = false;
  final List<String> ratings = <String>[];
  int plays = 0;
  int timed = 0;
  int _rated = 0;

  @override
  CachedBatch get batch => throw UnimplementedError();

  @override
  List<TvCard> get cards => _cards;

  @override
  int get totalCards => _cards.length;

  @override
  int get pendingCount => 0;

  @override
  int get ratedCount => _rated;

  @override
  int get mediaFailureCount => 0;

  @override
  bool get offline => false;

  @override
  bool get rejected => _rejected;

  @override
  bool get unauthorized => false;

  @override
  bool get historyOnlySeen => false;

  @override
  String? get notice => null;

  @override
  File? imageFileFor(TvCard card) => mediaCache?.imageFor(card);

  @override
  File? audioFileFor(TvCard card) => null;

  @override
  Future<void> playAudio(TvCard card) async {
    plays += 1;
  }

  @override
  Future<void> rate(TvCard card, String rating, int elapsedMs, {int? recallMs, int? answerMs}) async {
    if (recallMs != null && answerMs != null) timed++;
    ratings.add(rating);
    _rated += 1;
    if (rejectOnRate) {
      _rejected = true;
    }
  }

  @override
  Future<BatchSummary> finish() async {
    return BatchSummary(
      ratedCount: _rated,
      totalCards: _cards.length,
      pendingCount: 0,
      noDue: false,
      rejected: _rejected,
      historyOnly: false,
      unauthorized: false,
      offline: false,
      remainingDue: remainingDue,
    );
  }
}

TvCard tvCard(
  String id,
  String term,
  String meaning, {
  String prompt = 'image_to_word',
  MediaRef? image,
}) => TvCard(
  itemId: 'item-$id',
  cardId: id,
  term: term,
  reading: '/$term/',
  meaningZh: meaning,
  imageEmoji: null,
  prompt: prompt,
  promptVersion: 10,
  stateVersion: 20,
  schedulerVersion: 'sprout-srs-1',
  state: 'review',
  dueAtMs: 30,
  image: image,
  audio: null,
);

void main() {
  testWidgets('a cached GIF plays on both faces of a TV review card', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('tv-gif-review-');
    addTearDown(() => root.deleteSync(recursive: true));
    final cache = MediaCache(AppStorage(root));
    final bytes = File('../tests/fixtures/two-frame.gif').readAsBytesSync();
    final ref = MediaRef(
      url: '/v1/media/c1/image',
      sha256: 'a' * 64,
      mime: 'image/gif',
      bytes: bytes.length,
    );
    final card = tvCard('c1', 'penguin', '企鹅', image: ref);
    final cached = (await tester.runAsync(
      () => cache.store(ref, bytes, cardId: card.cardId, kind: 'image'),
    ))!;
    expect(cached.path, endsWith(ref.sha256));
    final session = FakeReviewSession([card], mediaCache: cache);
    addTearDown(session.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: ReviewPage(session: session),
      ),
    );
    expect(find.text('看图，说英文'), findsOneWidget);

    Future<void> expectPlaying() async {
      final picture = find.descendant(
        of: find.byType(StudyPicture),
        matching: find.byType(RawImage),
      );
      // The cache file and animated codec use real asynchronous I/O.
      ui.Image? firstFrame;
      try {
        for (var attempt = 0; attempt < 40; attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 40));
          final image = tester.widget<RawImage>(picture).image;
          if (image == null) continue;
          if (firstFrame != null && !image.isCloneOf(firstFrame)) return;
          firstFrame ??= image.clone();
        }
        fail('The cached picture did not advance to another GIF frame.');
      } finally {
        firstFrame?.dispose();
      }
    }

    await expectPlaying();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.text('penguin'), findsOneWidget);
    await expectPlaying();
  });

  testWidgets('remote center reveals and left/right picks two-key ratings', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = FakeReviewSession([
      tvCard('c1', 'penguin', '企鹅'),
      tvCard('c2', 'apple', '苹果'),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: ReviewPage(session: session),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      TvColors.background,
    );
    expect(find.text('看释义，说英文'), findsOneWidget);
    expect(find.text('penguin'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('penguin'), findsOneWidget);
    expect(find.text('再想想').hitTestable(), findsOneWidget);
    expect(find.text('记住了').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(session.ratings, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    final selectedRating = tester.widget<AnimatedContainer>(
      find.ancestor(
        of: find.text('记住了'),
        matching: find.byType(AnimatedContainer),
      ),
    );
    final decoration = selectedRating.decoration! as BoxDecoration;
    expect(decoration.color, TvColors.green);
    expect(decoration.boxShadow!.single.color, TvColors.focus);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(session.ratings, ['good']);
    expect(find.text('apple'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('apple'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(session.ratings, ['good', 'again']);
    expect(session.timed, 2);
    expect(find.textContaining('已复习 2 张'), findsOneWidget);
    expect(find.text('再来一批'), findsOneWidget);
  });

  testWidgets('the media play key replays the pronunciation', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = FakeReviewSession([tvCard('c1', 'penguin', '企鹅')]);
    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: ReviewPage(session: session),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(session.plays, 1); // the answer face plays once automatically

    await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
    await tester.pumpAndSettle();
    expect(session.plays, 2);
  });

  testWidgets('a rejected batch stops after the current rating', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = FakeReviewSession([
      tvCard('c1', 'penguin', '企鹅'),
      tvCard('c2', 'apple', '苹果'),
    ], rejectOnRate: true);
    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: ReviewPage(session: session),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // reveal
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // rate good
    await tester.pumpAndSettle();

    expect(session.ratings, ['good']);
    expect(find.textContaining('已复习 1 张'), findsOneWidget);
    expect(find.text('本批已暂停'), findsOneWidget);
    expect(find.text('penguin'), findsNothing);
  });

  testWidgets(
    'meaning_to_word prompts with the Chinese meaning, not the word',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(960, 540));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final session = FakeReviewSession([
        tvCard('c1', 'penguin', '企鹅', prompt: 'meaning_to_word'),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          theme: TvTheme.data,
          home: ReviewPage(session: session),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('企鹅'), findsOneWidget);
      expect(find.text('penguin'), findsNothing);
      expect(find.text('看释义，说英文'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('penguin'), findsOneWidget);
    },
  );

  testWidgets(
    'word_to_meaning prompts with the word and asks for the meaning',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(960, 540));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final session = FakeReviewSession([
        tvCard('c1', 'penguin', '企鹅', prompt: 'word_to_meaning'),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          theme: TvTheme.data,
          home: ReviewPage(session: session),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('penguin'), findsOneWidget);
      expect(find.text('想想它的意思'), findsOneWidget);
      expect(find.text('企鹅'), findsNothing);
    },
  );

  testWidgets('an answer without any pronunciation still allows continuing', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = FakeReviewSession([tvCard('c1', 'penguin', '企鹅')]);
    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: ReviewPage(session: session),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.textContaining('暂无发音'), findsOneWidget);
    expect(find.text('记住了').hitTestable(), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(session.ratings, ['good']);
  });

  testWidgets('the last batch offers random practice when nothing is due', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = FakeReviewSession(
      [tvCard('c1', 'penguin', '企鹅')],
      remainingDue: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: ReviewPage(session: session),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.text('本批完成'), findsOneWidget);
    expect(find.text('随机练习').hitTestable(), findsOneWidget);
    expect(find.text('再来一批'), findsNothing);
  });
}
