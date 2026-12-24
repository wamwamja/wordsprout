import 'dart:io';

import 'api_client.dart';
import 'audio.dart';
import 'errors.dart';
import 'media_cache.dart';
import 'models.dart';

/// Loads one random picture-practice round and keeps its cached media.
/// Practice never changes scheduling and never creates a lease (12.6).
class PracticeController {
  PracticeController({
    required this.api,
    required this.mediaCache,
    required this.audio,
  });

  final DesktopApi api;
  final MediaCache mediaCache;
  final TvAudio audio;

  List<TvCard> _cards = const [];
  int _skippedCount = 0;

  List<TvCard> get cards => _cards;
  int get skippedCount => _skippedCount;

  Future<void> load() async {
    final bundle = await api.fetchPractice();
    final playable = <TvCard>[];
    for (final card in bundle.cards) {
      await mediaCache.cacheCard(api, card);
      if ((card.hasEmoji || imageFileFor(card) != null) &&
          audioFileFor(card) != null) {
        playable.add(card);
      }
    }
    if (bundle.cards.isNotEmpty && playable.isEmpty) {
      throw ApiException(
        code: 'practice_media_missing',
        message: '练习的图片或发音未能加载，请重新开始。',
      );
    }
    _cards = List.unmodifiable(playable);
    _skippedCount = bundle.cards.length - playable.length;
  }

  File? imageFileFor(TvCard card) => mediaCache.imageFor(card);

  File? audioFileFor(TvCard card) => mediaCache.audioFor(card);

  Future<void> playAudio(TvCard card) async {
    final file = audioFileFor(card);
    if (file == null) return;
    await audio.play(file.path);
  }
}
