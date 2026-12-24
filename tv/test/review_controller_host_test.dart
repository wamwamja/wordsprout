import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/api_client.dart';
import 'package:wordsprout_tv/src/core/app_storage.dart';
import 'package:wordsprout_tv/src/core/audio.dart';
import 'package:wordsprout_tv/src/core/batch_store.dart';
import 'package:wordsprout_tv/src/core/errors.dart';
import 'package:wordsprout_tv/src/core/media_cache.dart';
import 'package:wordsprout_tv/src/core/models.dart';
import 'package:wordsprout_tv/src/core/pending_store.dart';
import 'package:wordsprout_tv/src/core/review_controller.dart';

ReviewEvent event(String id, String card) => ReviewEvent(
  eventId: id,
  cardId: card,
  itemId: 'item-$id',
  prompt: 'meaning_to_word',
  promptVersion: 1,
  stateVersion: 2,
  schedulerVersion: 'sprout-srs-1',
  rating: 'good',
  reviewedAtMs: 3,
  elapsedMs: 200,
);

class UploadApi implements DesktopApi {
  UploadApi({this.unauthorized = false});

  final bool unauthorized;
  final List<String> uploadedLeases = <String>[];
  final List<String> uploadedEventIds = <String>[];

  @override
  Future<ReviewUploadResult> submitReviews(
    String leaseId,
    List<ReviewEvent> events,
  ) async {
    uploadedLeases.add(leaseId);
    uploadedEventIds.addAll(events.map((item) => item.eventId));
    if (unauthorized) {
      throw ApiException(
        code: 'unauthorized',
        statusCode: 401,
        message: '这台主机的配对已失效',
      );
    }
    return ReviewUploadResult(
      serverTimeMs: 0,
      results: events
          .map(
            (item) => ReviewResult(
              eventId: item.eventId,
              status: 'applied',
              duplicate: false,
            ),
          )
          .toList(growable: false),
    );
  }

  @override
  Future<Map<String, dynamic>> fetchStudyStats() async => throw UnimplementedError();
  @override
  Future<SessionSnapshot> fetchSession() async => throw UnimplementedError();

  @override
  Future<LeaseBundle> acquireLease({bool force = false}) async =>
      throw UnimplementedError();

  @override
  Future<PracticeBundle> fetchPractice({int count = 5}) async =>
      throw UnimplementedError();

  @override
  Future<void> releaseLease(String leaseId) async {}

  @override
  Future<MediaDownload> downloadMedia(MediaRef media) async =>
      throw UnimplementedError();

  @override
  Future<void> ping() async {}

  @override
  void close() {}
}

class DelayedUploadApi extends UploadApi {
  final started = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<ReviewUploadResult> submitReviews(
    String leaseId,
    List<ReviewEvent> events,
  ) async {
    if (!started.isCompleted) {
      started.complete();
      await resume.future;
    }
    return super.submitReviews(leaseId, events);
  }
}

TvConfig host(String id, {String name = '主机'}) => TvConfig(
  deviceId: 'tv-$id',
  deviceName: '客厅电视',
  desktopDeviceId: id,
  desktopName: name,
  desktopHost: '192.168.1.8',
  desktopPort: 47820,
  deviceToken: 'a' * 64,
  pairedAtMs: 100,
);

void main() {
  test('a rating queued during upload is flushed before finish', () async {
    final root = Directory.systemTemp.createTempSync('tv-controller-upload-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    final pending = PendingStore(storage);
    await pending.append(
      PendingReview(
        hostId: 'host-a',
        leaseId: 'lease-a',
        event: event('e1', 'c1'),
      ),
    );
    final api = DelayedUploadApi();
    final controller = ReviewController(
      api: api,
      batchStore: BatchStore(storage, hostId: 'host-a'),
      pendingStore: pending,
      mediaCache: MediaCache(storage),
      audio: const NoopAudio(),
      hostId: 'host-a',
    );
    addTearDown(controller.dispose);

    final firstUpload = controller.flushPending();
    await api.started.future;
    await pending.append(
      PendingReview(
        hostId: 'host-a',
        leaseId: 'lease-a',
        event: event('e2', 'c2'),
      ),
    );
    final finished = controller.finish();
    api.resume.complete();
    await firstUpload;
    final summary = await finished;

    expect(api.uploadedEventIds, ['e1', 'e2']);
    expect(summary.pendingCount, 0);
    expect(await pending.countForHost('host-a'), 0);
  });

  test('401 marks only one host and leaves the other host usable', () async {
    final root = Directory.systemTemp.createTempSync('tv-controller-hosts-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    await storage.ensure();
    final pending = PendingStore(storage);
    await pending.append(
      PendingReview(
        hostId: 'host-a',
        leaseId: 'lease-a',
        event: event('e1', 'c1'),
      ),
    );
    await pending.append(
      PendingReview(
        hostId: 'host-b',
        leaseId: 'lease-b',
        event: event('e2', 'c2'),
      ),
    );

    final apiA = UploadApi(unauthorized: true);
    final controllerA = ReviewController(
      api: apiA,
      batchStore: BatchStore(storage, hostId: 'host-a'),
      pendingStore: pending,
      mediaCache: MediaCache(storage),
      audio: const NoopAudio(),
      hostId: 'host-a',
    );
    addTearDown(controllerA.dispose);

    await controllerA.flushPending();

    expect(controllerA.unauthorized, isTrue);
    expect(controllerA.unauthorizedHostId, 'host-a');
    expect(apiA.uploadedLeases, ['lease-a']);
    // A 的评分没有丢，B 的评分也没被 A 回传。
    expect(await pending.countForHost('host-a'), 1);
    expect(await pending.countForHost('host-b'), 1);
    expect(apiA.uploadedEventIds, ['e1']);

    final book = HostBook(
      hosts: <TvConfig>[
        host('host-a', name: '爸爸的手机'),
        host('host-b', name: '妈妈的手机'),
      ],
      activeHostId: 'host-a',
    );
    book.markNeedsRepair('host-a');
    expect(book.hostById('host-a')!.needsRepair, isTrue);
    expect(book.hostById('host-b')!.needsRepair, isFalse);

    // 切到健康主机后仍能正常回传，只上传 B 的租约。
    book.setActive('host-b', usedAtMs: 200);
    final apiB = UploadApi();
    final controllerB = ReviewController(
      api: apiB,
      batchStore: BatchStore(storage, hostId: 'host-b'),
      pendingStore: pending,
      mediaCache: MediaCache(storage),
      audio: const NoopAudio(),
      hostId: 'host-b',
    );
    addTearDown(controllerB.dispose);

    await controllerB.flushPending();

    expect(controllerB.unauthorized, isFalse);
    expect(apiB.uploadedLeases, ['lease-b']);
    expect(apiB.uploadedEventIds, ['e2']);
    expect(await pending.countForHost('host-b'), 0);
    expect(await pending.countForHost('host-a'), 1);
  });
}
