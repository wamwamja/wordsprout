import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'audio.dart';
import 'batch_store.dart';
import 'errors.dart';
import 'media_cache.dart';
import 'models.dart';
import 'pending_store.dart';
import 'time.dart';
import 'uuid.dart';

class BatchSummary {
  const BatchSummary({
    required this.ratedCount,
    required this.totalCards,
    required this.pendingCount,
    required this.noDue,
    required this.rejected,
    required this.historyOnly,
    required this.unauthorized,
    required this.offline,
    this.garden,
    this.bloomingCount,
    this.statsSession,
    this.remainingDue,
    this.notice,
  });

  final int ratedCount;
  final int totalCards;
  final int pendingCount;
  final bool noDue;
  final bool rejected;
  final bool historyOnly;
  final bool unauthorized;
  final bool offline;

  /// 只有待同步为 0 且桌面确认时才展示花园阶段。
  final Garden? garden;
  final int? bloomingCount;
  final SessionSnapshot? statsSession;

  /// 剩余的到期卡和可学新卡。离线或尚有待同步评分时为 null，保留「再来一批」。
  final int? remainingDue;
  final String? notice;

  bool get hasConfirmedGarden => garden != null && pendingCount == 0;
}

enum StartMode { ready, cached, noDue }

class StartReviewResult {
  const StartReviewResult({
    required this.mode,
    required this.cards,
    required this.offline,
    this.batch,
    this.garden,
    this.notice,
    this.mediaFailureCount = 0,
    this.pendingCount = 0,
  });

  final StartMode mode;
  final List<TvCard> cards;
  final bool offline;
  final CachedBatch? batch;
  final Garden? garden;
  final String? notice;
  final int mediaFailureCount;
  final int pendingCount;
}

/// 复习页依赖的最小会话接口；widget 测试注入假实现。
abstract class ReviewSession implements Listenable {
  CachedBatch get batch;

  List<TvCard> get cards;

  int get totalCards;

  int get pendingCount;

  int get ratedCount;

  int get mediaFailureCount;

  bool get offline;

  bool get rejected;

  bool get unauthorized;

  bool get historyOnlySeen;

  String? get notice;

  File? imageFileFor(TvCard card);

  File? audioFileFor(TvCard card);

  Future<void> rate(TvCard card, String rating, int elapsedMs, {int? recallMs, int? answerMs});

  Future<void> playAudio(TvCard card);

  Future<BatchSummary> finish();
}

/// 把“开始一批、缓存媒体、记录评分、回传、结束”串起来的业务控制器。
class ReviewController extends ChangeNotifier implements ReviewSession {
  ReviewController({
    required this.api,
    required this.batchStore,
    required this.pendingStore,
    required this.mediaCache,
    required this.audio,
    required this.hostId,
    NowMs? nowMs,
  }) : _nowMs = nowMs ?? systemNowMs;

  /// 当前主机。只回传/计数该主机的 events，评分也写入该 host_id。
  final String hostId;

  /// 活动主机地址变化时由 main 换上新的 HTTP 客户端；批次与 pending 不变。
  DesktopApi api;
  final BatchStore batchStore;
  final PendingStore pendingStore;
  final MediaCache mediaCache;
  final TvAudio audio;
  final NowMs _nowMs;

  void replaceApi(DesktopApi next) {
    if (identical(api, next)) return;
    api = next;
  }

  String? get unauthorizedHostId => _unauthorized ? hostId : null;

  CachedBatch? _batch;
  List<TvCard> _cards = const <TvCard>[];
  int _totalCards = 0;
  int _ratedCount = 0;
  int _pendingCount = 0;
  int _mediaFailureCount = 0;
  bool _offline = false;
  bool _rejected = false;
  bool _unauthorized = false;
  bool _historyOnlySeen = false;
  String? _notice;
  int? _remainingDue;
  Future<void>? _uploadFuture;
  bool _uploadRequested = false;
  Future<BatchSummary>? _finishFuture;

  @override
  CachedBatch get batch {
    final value = _batch;
    if (value == null) {
      throw StateError('这一批还没有开始');
    }
    return value;
  }

  @override
  List<TvCard> get cards => List<TvCard>.unmodifiable(_cards);

  @override
  int get totalCards => _totalCards;
  @override
  int get pendingCount => _pendingCount;
  @override
  int get ratedCount => _ratedCount;
  @override
  int get mediaFailureCount => _mediaFailureCount;
  @override
  bool get offline => _offline;
  @override
  bool get rejected => _rejected;
  @override
  bool get unauthorized => _unauthorized;
  @override
  bool get historyOnlySeen => _historyOnlySeen;
  @override
  String? get notice => _notice;

  /// 开始一批：先尽力回传 pending，再申请租约；网络失败时使用本机缓存。
  Future<StartReviewResult> startReview() async {
    _pendingCount = await pendingStore.countForHost(hostId);
    notifyListeners();

    try {
      await flushPending();
    } on ApiException catch (error) {
      if (error.unauthorized) {
        _unauthorized = true;
        throw _unauthorizedError();
      }
      _offline = error.isNetwork;
      _notice = error.message;
    } on StorageException catch (error) {
      _notice = error.message;
    }

    if (_unauthorized) throw _unauthorizedError();

    if (_rejected) {
      // 上一批的 rejected 已经停止重试；不阻塞新一批。
      _notice = '上一批有评分被主机拒绝，已停止重试。';
      _rejected = false;
    }

    final cached = await _loadCachedBatch();
    if (_offline && cached != null) {
      return _startFromCache(cached);
    }

    try {
      final bundle = await api.acquireLease();
      _offline = false;

      if (bundle.batch.cards.isEmpty) {
        await batchStore.clear();
        final garden = (await _tryFetchSession())?.garden;
        await _tryRelease(bundle.lease.id);
        _notice ??= '现在没有待复习的内容。';
        notifyListeners();
        return StartReviewResult(
          mode: StartMode.noDue,
          cards: const <TvCard>[],
          offline: false,
          garden: garden,
          notice: _notice,
          pendingCount: _pendingCount,
        );
      }

      final cachedBatch = CachedBatch(
        lease: bundle.lease,
        profile: bundle.profile,
        group: bundle.group,
        batch: bundle.batch,
        savedAtMs: _nowMs(),
        ratedCardIds: const <String>{},
      );
      await batchStore.save(cachedBatch);
      _batch = cachedBatch;
      _cards = cachedBatch.allCards;
      _totalCards = cachedBatch.allCards.length;
      _ratedCount = 0;
      _mediaFailureCount = 0;
      _rejected = false;
      _historyOnlySeen = false;

      _mediaFailureCount = await _downloadMedia(cachedBatch);
      if (_mediaFailureCount > 0) {
        _notice =
            '有 $_mediaFailureCount 个图片或录音没下载好，已改用大字显示，不影响评分。';
      }
      notifyListeners();

      return StartReviewResult(
        mode: StartMode.ready,
        cards: _cards,
        offline: false,
        batch: cachedBatch,
        notice: _notice,
        mediaFailureCount: _mediaFailureCount,
        pendingCount: _pendingCount,
      );
    } on ApiException catch (error) {
      if (error.isNetwork && cached != null) {
        return _startFromCache(cached);
      }
      rethrow;
    }
  }

  Future<CachedBatch?> _loadCachedBatch() async {
    try {
      return await batchStore.load();
    } on StorageException catch (error) {
      _notice = error.message;
      return null;
    }
  }

  Future<StartReviewResult> _startFromCache(CachedBatch cached) async {
    final pendingCardIds = await pendingStore.cardIdsForLease(
      cached.lease.id,
      hostId: hostId,
    );
    final cards = cached.allCards
        .where(
          (card) =>
              !cached.ratedCardIds.contains(card.cardId) &&
              !pendingCardIds.contains(card.cardId),
        )
        .toList(growable: false);

    if (cards.isEmpty) {
      throw ApiException(
        code: 'no_cached_cards',
        message: '本机缓存的这一批已经复习完了，请连接主机开始新的一批。',
      );
    }

    _batch = cached;
    _cards = cards;
    _totalCards = cards.length;
    _ratedCount = 0;
    _mediaFailureCount = 0;
    _offline = true;
    _rejected = false;
    _historyOnlySeen = false;
    _notice = '暂时连不上主机，正在复习本机缓存的 ${cards.length} 张。评分会先存在电视上。';
    notifyListeners();

    return StartReviewResult(
      mode: StartMode.cached,
      cards: cards,
      offline: true,
      batch: cached,
      notice: _notice,
      pendingCount: _pendingCount,
    );
  }

  Future<int> _downloadMedia(CachedBatch cached) async {
    var failures = 0;
    for (final card in cached.allCards) {
      try {
        failures += await mediaCache.cacheCard(api, card);
      } on ApiException catch (error) {
        _unauthorized = error.unauthorized;
        _notice = error.message;
        rethrow;
      }
    }
    return failures;
  }

  @override
  File? imageFileFor(TvCard card) => mediaCache.imageFor(card);

  @override
  File? audioFileFor(TvCard card) => mediaCache.audioFor(card);

  @override
  Future<void> playAudio(TvCard card) async {
    final file = audioFileFor(card);
    if (file == null) return;
    await audio.play(file.path);
  }

  /// 先落盘 pending，再更新批次进度，最后才允许 UI 前进。
  @override
  Future<void> rate(TvCard card, String rating, int elapsedMs, {int? recallMs, int? answerMs}) async {
    if (rating != 'again' && rating != 'good') {
      throw ArgumentError.value(rating, 'rating', '首版只支持 again / good');
    }
    final current = _batch;
    if (current == null) throw StateError('这一批还没有开始');

    final event = ReviewEvent(
      eventId: Uuid7.generate(),
      cardId: card.cardId,
      itemId: card.itemId,
      prompt: card.prompt,
      promptVersion: card.promptVersion,
      stateVersion: card.stateVersion,
      schedulerVersion: card.schedulerVersion,
      rating: rating,
      reviewedAtMs: _nowMs(),
      elapsedMs: elapsedMs < 0 ? 0 : elapsedMs,
      recallMs: recallMs,
      answerMs: answerMs,
    );

    await pendingStore.append(
      PendingReview(hostId: hostId, leaseId: current.lease.id, event: event),
    );

    try {
      final updated = await batchStore.markRated(card.cardId);
      if (updated != null) _batch = updated;
    } on StorageException catch (error) {
      // 评分已经写入 pending，不能丢；批次进度写失败只影响下次恢复去重。
      _notice = '评分已保存在电视上，但批次进度写入失败：${error.message}';
    }

    _ratedCount++;
    _pendingCount = await pendingStore.countForHost(hostId);
    notifyListeners();

    // 不阻塞 UI；页面会继续显示“待同步 N 条”。
    unawaited(flushPending());
  }

  Future<void> flushPending() {
    final active = _uploadFuture;
    if (active != null) {
      _uploadRequested = true;
      return active;
    }
    final future = _drainPending().whenComplete(() {
      _uploadFuture = null;
    });
    _uploadFuture = future;
    return future;
  }

  Future<void> _drainPending() async {
    do {
      _uploadRequested = false;
      await _uploadPending();
      // 又有评分在本次请求期间写入，结束批次前需要一起回传。
    } while (_uploadRequested && !_unauthorized);
  }

  Future<void> _uploadPending() async {
    if (_unauthorized) return;
    try {
      final grouped = await pendingStore.groupedByLease(hostId: hostId);
      var networkFailed = false;

      for (final entry in grouped.entries) {
        final events = entry.value;
        if (events.isEmpty) continue;

        try {
          final upload = await api.submitReviews(entry.key, events);
          final removable = <String>{};
          var historyOnly = false;
          var rejected = false;

          for (final result in upload.results) {
            if (result.isRejected) {
              // rejected 不再重试：移除并结束本批，要求刷新。
              removable.add(result.eventId);
              rejected = true;
            } else if (result.isConfirmed) {
              removable.add(result.eventId);
              if (result.isHistoryOnly) historyOnly = true;
            }
          }

          if (removable.isNotEmpty) {
            await pendingStore.removeEventIds(removable);
          }
          _offline = false;

          if (rejected) {
            _rejected = true;
            _notice = '这张卡在主机上已经变化，这一批先结束。请回主机刷新后再试。';
            break;
          }
          if (historyOnly) {
            _historyOnlySeen = true;
            _notice = '这次评分只记入历史，不会改变主机上的复习进度。';
          }

          _pendingCount = await pendingStore.countForHost(hostId);
          notifyListeners();
        } on ApiException catch (error) {
          if (error.unauthorized) {
            _unauthorized = true;
            _notice = '这台主机的配对已失效，评分还保存在本机。请重新配对。';
            networkFailed = true;
            break;
          }
          if (error.isNetwork || error.code == 'timeout') {
            _offline = true;
            _notice = '暂时连不上主机，评分已保存在电视上，之后会自动同步。';
            networkFailed = true;
            break;
          }
          // 主机忙、5xx 等：保留事件，下次再试。
          _notice = '评分暂时没传上去：${error.message}';
          break;
        }
      }

      if (!networkFailed) {
        _offline = false;
      }
    } on StorageException catch (error) {
      _notice = error.message;
    } on Object catch (error) {
      _notice = describeError(error);
    } finally {
      _pendingCount = await pendingStore.countForHost(hostId);
      notifyListeners();
    }
  }

  @override
  Future<BatchSummary> finish() {
    final active = _finishFuture;
    if (active != null) return active;
    final future = _finish();
    _finishFuture = future;
    return future;
  }

  Future<BatchSummary> _finish() async {
    await flushPending();

    final current = _batch;
    if (current != null) {
      await _tryRelease(current.lease.id);
    }

    // 本批结束后桌面不再允许使用该批次；本地缓存也不再用。
    await batchStore.clear();
    _batch = null;

    SessionSnapshot? snapshot;
    if (_pendingCount == 0 && !_unauthorized) {
      snapshot = await _tryFetchSession();
    }

    final garden = snapshot?.garden;
    final summary = BatchSummary(
      statsSession: snapshot != null && snapshot.supportsStats && snapshot.profile.id == current?.profile.id && snapshot.group.id == current?.group.id ? snapshot : null,
      ratedCount: _ratedCount,
      totalCards: _totalCards,
      pendingCount: _pendingCount,
      noDue: false,
      rejected: _rejected,
      historyOnly: _historyOnlySeen,
      unauthorized: _unauthorized,
      offline: _offline,
      garden: garden,
      bloomingCount: garden?.bloomingCount,
      remainingDue: garden == null ? null : _remainingDue,
      notice: _notice,
    );
    notifyListeners();
    return summary;
  }

  Future<void> _tryRelease(String leaseId) async {
    try {
      await api.releaseLease(leaseId);
    } on ApiException catch (error) {
      if (error.unauthorized) {
        _unauthorized = true;
      }
      // 释放失败时本地也不再使用该批次；不阻塞结束页。
    } on Object {
      // 忽略网络/格式错误。
    }
  }

  Future<SessionSnapshot?> _tryFetchSession() async {
    try {
      final session = await api.fetchSession();
      _offline = false;
      _remainingDue = session.reviewCount;
      return session;
    } on ApiException catch (error) {
      if (error.unauthorized) _unauthorized = true;
      if (error.isNetwork) _offline = true;
      return null;
    } on Object {
      return null;
    }
  }

  ApiException _unauthorizedError() {
    return ApiException(
      code: 'unauthorized',
      message: '这台主机的配对已失效，请重新配对。',
    );
  }
}
