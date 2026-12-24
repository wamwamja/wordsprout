import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/api_client.dart';
import 'package:wordsprout_tv/src/core/app_storage.dart';
import 'package:wordsprout_tv/src/core/audio.dart';
import 'package:wordsprout_tv/src/core/errors.dart';
import 'package:wordsprout_tv/src/core/media_cache.dart';
import 'package:wordsprout_tv/src/core/models.dart';
import 'package:wordsprout_tv/src/core/practice_controller.dart';
import 'package:wordsprout_tv/src/ui/material.dart';
import 'package:wordsprout_tv/src/ui/practice_page.dart';
import 'package:wordsprout_tv/src/ui/tv_ui.dart';

class FakePracticeApi implements DesktopApi {
  FakePracticeApi(this.bundle);

  final PracticeBundle bundle;
  bool connected = true;

  @override
  Future<PracticeBundle> fetchPractice({int count = 5}) async => bundle;

  @override
  Future<Map<String, dynamic>> fetchStudyStats() async => throw UnimplementedError();
  @override
  Future<SessionSnapshot> fetchSession() async => throw UnimplementedError();

  @override
  Future<LeaseBundle> acquireLease({bool force = false}) async =>
      throw UnimplementedError();

  @override
  Future<void> releaseLease(String leaseId) async {}

  @override
  Future<ReviewUploadResult> submitReviews(
    String leaseId,
    List<ReviewEvent> events,
  ) async => throw UnimplementedError();

  @override
  Future<MediaDownload> downloadMedia(MediaRef media) async {
    if (!connected) {
      throw ApiException(code: 'network', message: '电脑已断开');
    }
    return MediaDownload(
      bytes: List<int>.filled(media.bytes, 0),
      contentLength: media.bytes,
    );
  }

  @override
  Future<void> ping() async {}

  @override
  void close() {}
}

class FakeAudio implements TvAudio {
  final List<String> played = <String>[];

  @override
  Future<void> play(String path) async => played.add(path);

  @override
  Future<void> stop() async {}

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}
}

MediaRef _media(String url, int byteCount, String fill) =>
    MediaRef(url: url, sha256: fill * 64, mime: 'audio/mp4', bytes: byteCount);

TvCard _card(String id, String term, {required String sha}) => TvCard(
  itemId: 'item-$id',
  cardId: id,
  term: term,
  reading: '/$term/',
  meaningZh: '释义 $term',
  imageEmoji: '🐧',
  prompt: PromptKind.imageToWord,
  promptVersion: 1,
  stateVersion: 2,
  schedulerVersion: 'sprout-srs-1',
  state: 'review',
  dueAtMs: 3,
  image: null,
  audio: null,
  speech: _media('/v1/media/$id/speech', 4, sha),
);

PracticeBundle _bundle(List<TvCard> cards) => PracticeBundle(
  practiceId: 'p1',
  profile: const Profile(id: 'p', name: '小满', avatar: '🌱', mode: 'child'),
  group: const GroupRef(id: 'g', name: '英语单词'),
  cards: cards,
);

void main() {
  testWidgets(
    'practice reveals the picture, auto-plays speech and counts the round',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(960, 540));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final root = Directory.systemTemp.createTempSync('tv-practice-');
      addTearDown(() => root.deleteSync(recursive: true));
      final storage = AppStorage(root);
      final audio = FakeAudio();
      final api = FakePracticeApi(
        _bundle([
          _card('c1', 'penguin', sha: 'a'),
          _card('c2', 'apple', sha: 'b'),
        ]),
      );
      final controller = PracticeController(
        api: api,
        mediaCache: MediaCache(storage),
        audio: audio,
      );
      await tester.runAsync(controller.load);
      expect(controller.cards.length, 2);

      await tester.pumpWidget(
        MaterialApp(
          theme: TvTheme.data,
          home: PracticePage(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('看图，说出英文'), findsOneWidget);
      expect(find.text('penguin'), findsNothing);
      expect(audio.played, isEmpty);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('跟着读一遍'), findsOneWidget);
      expect(find.text('penguin'), findsOneWidget);
      expect(audio.played.length, 1);
      expect(find.text('重播发音').hitTestable(), findsOneWidget);

      api.connected = false;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(audio.played, [audio.played.first, audio.played.first]);
      expect(find.text('penguin'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('看图，说出英文'), findsOneWidget);
      expect(find.text('penguin'), findsNothing);
      expect(find.text('2 / 2'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('apple'), findsOneWidget);
      expect(audio.played.length, 3);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('本轮练习完成'), findsOneWidget);
      expect(find.text('练了 2 张图卡'), findsOneWidget);
      expect(find.text('再练一轮').hitTestable(), findsOneWidget);
      expect(find.text('回首页').hitTestable(), findsOneWidget);
    },
  );

  test('practice skips uncached cards when a media download fails', () async {
    final root = Directory.systemTemp.createTempSync('tv-practice-media-');
    addTearDown(() => root.deleteSync(recursive: true));
    final cache = MediaCache(AppStorage(root));
    final first = _card('c1', 'penguin', sha: 'a');
    final second = _card('c2', 'apple', sha: 'b');
    await cache.store(
      first.speech!,
      [0, 0, 0, 0],
      cardId: 'c1',
      kind: 'speech',
    );
    final api = FakePracticeApi(_bundle([first, second]))..connected = false;
    final controller = PracticeController(
      api: api,
      mediaCache: cache,
      audio: FakeAudio(),
    );

    await controller.load();

    expect(controller.skippedCount, 1);
    expect(controller.cards, [first]);
  });
}
