import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/api_client.dart';
import 'package:wordsprout_tv/src/core/app_storage.dart';
import 'package:wordsprout_tv/src/core/batch_store.dart';
import 'package:wordsprout_tv/src/core/errors.dart';
import 'package:wordsprout_tv/src/core/host_heartbeat.dart';
import 'package:wordsprout_tv/src/core/models.dart';
import 'package:wordsprout_tv/src/core/pending_store.dart';
import 'package:wordsprout_tv/src/ui/home_page.dart';
import 'package:wordsprout_tv/src/ui/records_page.dart';
import 'package:wordsprout_tv/src/ui/material.dart';
import 'package:wordsprout_tv/src/ui/tv_ui.dart';

class FakeBatchStore extends BatchStore {
  FakeBatchStore(super.storage);

  @override
  Future<CachedBatch?> load() async => null;
}

class FakePendingStore extends PendingStore {
  FakePendingStore(super.storage, {this.pendingCount = 0});

  final int pendingCount;

  @override
  Future<int> count() async => pendingCount;

  @override
  Future<int> countForHost(String hostId) async => pendingCount;

  @override
  Future<Set<String>> cardIdsForLease(String leaseId, {String? hostId}) async =>
      <String>{};
}

class FakeApi implements DesktopApi {
  FakeApi(this.session);

  SessionSnapshot session;
  int leaseRequests = 0;
  Future<SessionSnapshot> Function()? onFetch;

  @override
  Future<Map<String, dynamic>> fetchStudyStats() async => {
    'today':'2026-12-24','generated_at':123456789,'profile_id':'p','group_id':statsGroup,
    'days':{'2026-12-24':{'total':18,'new':2},'2026-12-23':{'total':22,'new':5}},
    'due':{'2026-12-25':12}
  };
  String statsGroup='g';
  @override
  Future<SessionSnapshot> fetchSession() async => onFetch?.call() ?? session;

  @override
  Future<LeaseBundle> acquireLease({bool force = false}) async {
    leaseRequests += 1;
    throw ApiException(code: 'no_due', message: '没有到期内容');
  }

  @override
  Future<PracticeBundle> fetchPractice({int count = 5}) async {
    throw ApiException(code: 'no_practice', message: '没有可练习的图卡');
  }

  @override
  Future<void> releaseLease(String leaseId) async {}

  @override
  Future<ReviewUploadResult> submitReviews(
    String leaseId,
    List<ReviewEvent> events,
  ) async {
    return const ReviewUploadResult(serverTimeMs: 0, results: []);
  }

  @override
  Future<MediaDownload> downloadMedia(MediaRef media) async {
    throw ApiException(code: 'media_missing', message: '缺少媒体');
  }

  @override
  Future<void> ping() async {
    pings++;
    await onPing?.call();
  }

  int pings = 0;
  Future<void> Function()? onPing;

  @override
  void close() {}
}

SessionSnapshot session() => const SessionSnapshot(
  desktopName: 'MacBook',
  serverTimeMs: 1,
  profile: Profile(id: 'p', name: '小满', avatar: '🌱', mode: 'child'),
  group: GroupRef(id: 'g', name: '英语单词'),
  dueCount: 4,
  totalCount: 37,
  garden: Garden(totalCount: 37, sproutingCount: 8, bloomingCount: 9),
  activeLease: null,
);

void main() {
  for(final size in [const Size(960,540),const Size(1280,720),const Size(1920,1080)]){
    testWidgets('records respond to the remote without a lease at $size',(tester)async{
      await tester.binding.setSurfaceSize(size);
      addTearDown(()=>tester.binding.setSurfaceSize(null));
      final api=FakeApi(session());
      final heartbeat=HostHeartbeat();
      await tester.pumpWidget(MaterialApp(theme:TvTheme.data,home:RecordsPage(
        session:api.session,api:()=>api,pending:2,heartbeat:heartbeat)));
      await tester.pumpAndSettle();
      expect(find.text('18 次'),findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.text('22 次'),findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('12 张'),findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('22 次'),findsOneWidget);
      heartbeat.value=HostLink.offline;
      await tester.pumpAndSettle();
      expect(find.textContaining('主机离线'),findsOneWidget);
      api.statsGroup='changed';
      heartbeat.value=HostLink.connected;
      await tester.pumpAndSettle();
      expect(find.text('22 次'),findsNothing);
      expect(find.textContaining('共享分组已更改'),findsOneWidget);
      expect(api.leaseRequests,0);
      await tester.pumpWidget(const SizedBox());
      heartbeat.dispose();
    });
  }
  testWidgets('home shows the shared profile, group and due count', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('tv-home-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    var started = 0;
    var switched = 0;
    final api = FakeApi(session());
    final heartbeat = HostHeartbeat()..watch(api);
    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: HomePage(
          config: const TvConfig(
            deviceId: 'd',
            deviceName: '客厅电视',
            desktopDeviceId: 'dd',
            desktopName: 'MacBook',
            desktopHost: '192.168.1.5',
            desktopPort: 47820,
            deviceToken: '0123456789abcdef0123456789abcdef',
            pairedAtMs: 0,
          ),
          api: api,
          heartbeat: heartbeat,
          batchStore: FakeBatchStore(storage),
          pendingStore: FakePendingStore(storage),
          onStartReview: () async => started += 1,
          onStartPractice: () async {},
          onSyncPending: () async {},
          onRepair: () async {},
          onUnauthorized: () async {},
          onSwitchHost: () async => switched++,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('小满  ·  英语单词'), findsOneWidget);
    expect(find.text('学习记录'), findsNothing);
    expect(find.text('4 张待复习'), findsOneWidget);
    expect(find.text('当前主机 · MacBook'), findsOneWidget);
    expect(find.text('已连接'), findsOneWidget);
    expect(find.textContaining('广播'), findsNothing);
    expect(find.text('在线'), findsNothing);
    expect(find.text('切换主机').hitTestable(), findsOneWidget);
    expect(find.text('开始复习').hitTestable(), findsOneWidget);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      TvColors.background,
    );
    final startButton = tester.widget<AnimatedContainer>(
      find.ancestor(
        of: find.text('开始复习'),
        matching: find.byType(AnimatedContainer),
      ),
    );
    final decoration = startButton.decoration! as BoxDecoration;
    expect(decoration.color, TvColors.primary);
    expect(decoration.boxShadow!.single.color, TvColors.focus);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(started, 1);

    await tester.tap(find.text('切换主机'));
    await tester.pump();
    expect(switched, 1);
    heartbeat.dispose();
  });

  testWidgets('three missed pings go offline and recovery reloads progress', (
    tester,
  ) async {
    final storage = AppStorage(Directory.systemTemp);
    final api = FakeApi(session());
    final first = Completer<SessionSnapshot>();
    api.onFetch = () => first.future;
    final heartbeat = HostHeartbeat()..watch(api);
    Widget home() => MaterialApp(
      theme: TvTheme.data,
      home: HomePage(
        config: const TvConfig(
          deviceId: 'd',
          deviceName: '客厅电视',
          desktopDeviceId: 'dd',
          desktopName: 'Mac',
          desktopHost: '192.168.1.5',
          desktopPort: 47820,
          deviceToken: 'token',
          pairedAtMs: 0,
        ),
        api: api,
        heartbeat: heartbeat,
        batchStore: FakeBatchStore(storage),
        pendingStore: FakePendingStore(storage),
        onStartReview: () async {},
        onStartPractice: () async {},
        onSyncPending: () async {},
        onRepair: () async {},
        onUnauthorized: () async {},
      ),
    );

    await tester.pumpWidget(home());
    expect(find.text('连接中'), findsOneWidget);
    first.complete(session());
    await tester.pumpAndSettle();
    expect(find.text('已连接'), findsOneWidget);
    api.onPing = () async => throw ApiException(code: 'network', message: '断开');
    for (var i = 1; i <= 2; i++) {
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(api.pings, i);
      expect(find.text('已连接'), findsOneWidget);
      expect(find.text('学习记录'), findsNothing);
    expect(find.text('4 张待复习'), findsOneWidget);
    }
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('已离线'), findsOneWidget);
    expect(find.text('重试连接'), findsOneWidget);
    expect(find.text('4 张待复习'), findsNothing);

    api.onPing = null;
    var fetched = 0;
    api.onFetch = () async {
      fetched++;
      return session();
    };
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('已连接'), findsOneWidget);
    expect(find.text('学习记录'), findsNothing);
    expect(find.text('4 张待复习'), findsOneWidget);
    expect(fetched, 1);
    expect(api.leaseRequests, 0);
    heartbeat.dispose();
  });

  testWidgets('heartbeat times out, ignores old hosts and stops on revoke', (
    tester,
  ) async {
    final old = FakeApi(session());
    final stale = Completer<void>();
    old.onPing = () => stale.future;
    final heartbeat = HostHeartbeat()..watch(old);
    await tester.pump(const Duration(seconds: 5));
    final api = FakeApi(session());
    heartbeat.watch(api);
    stale.complete();
    await tester.pump();
    expect(heartbeat.value, HostLink.connecting);
    api.onPing = () async => throw ApiException(code: 'busy', message: '忙');
    await tester.pump(const Duration(seconds: 5));
    expect(heartbeat.value, HostLink.connected);
    api.onPing = () => Completer<void>().future;
    await tester.pump(const Duration(seconds: 17));
    expect(heartbeat.value, HostLink.connected);
    await tester.pump(const Duration(seconds: 1));
    expect(heartbeat.value, HostLink.offline);
    api.onPing = () async =>
        throw ApiException(code: 'unauthorized', message: '失效');
    await tester.pump(const Duration(seconds: 2));
    expect(heartbeat.value, HostLink.unauthorized);
    await tester.pump(const Duration(seconds: 10));
    expect(old.pings, 1);
    expect(api.pings, 5);
    heartbeat.dispose();
  });

  testWidgets('idle TV picks up new words and host review progress', (
    tester,
  ) async {
    final storage = AppStorage(Directory.systemTemp);
    SessionSnapshot progress(int count, int fresh) => SessionSnapshot.fromJson({
      'profile': session().profile.toJson(),
      'group': session().group.toJson(),
      'due_count': count,
      'available_new_count': fresh,
    });
    final api = FakeApi(progress(0, 0));
    var started = 0;
    final heartbeat = HostHeartbeat()..watch(api);
    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: HomePage(
          config: const TvConfig(
            deviceId: 'd',
            deviceName: '客厅电视',
            desktopDeviceId: 'dd',
            desktopName: 'Windows',
            desktopHost: '192.168.1.5',
            desktopPort: 47820,
            deviceToken: 'token',
            pairedAtMs: 0,
          ),
          api: api,
          heartbeat: heartbeat,
          batchStore: FakeBatchStore(storage),
          pendingStore: FakePendingStore(storage),
          onStartReview: () async => started++,
          onStartPractice: () async {},
          onSyncPending: () async {},
          onRepair: () async {},
          onUnauthorized: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('暂无待复习'), findsOneWidget);
    api.session = progress(2, 2);
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(find.text('2 个新词待学'), findsOneWidget);
    await tester.tap(find.text('开始学新词'));
    expect(started, 1);
    api.session = progress(2, 1);
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(find.text('1 张复习 · 1 个新词'), findsOneWidget);
    expect(find.text('开始复习'), findsOneWidget);
    expect(api.leaseRequests, 0);
    heartbeat.dispose();
  });

  testWidgets('pending ratings can sync while reviews are still due', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('tv-home-sync-');
    addTearDown(() => root.deleteSync(recursive: true));
    final storage = AppStorage(root);
    var synced = 0;
    final api = FakeApi(session());
    final heartbeat = HostHeartbeat()..watch(api);
    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: HomePage(
          config: const TvConfig(
            deviceId: 'd',
            deviceName: '客厅电视',
            desktopDeviceId: 'dd',
            desktopName: 'MacBook',
            desktopHost: '192.168.1.5',
            desktopPort: 47820,
            deviceToken: 'token',
            pairedAtMs: 0,
          ),
          api: api,
          heartbeat: heartbeat,
          batchStore: FakeBatchStore(storage),
          pendingStore: FakePendingStore(storage, pendingCount: 5),
          onStartReview: () async {},
          onStartPractice: () async {},
          onSyncPending: () async => synced++,
          onRepair: () async {},
          onUnauthorized: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('开始复习').hitTestable(), findsOneWidget);
    expect(find.text('同步评分').hitTestable(), findsOneWidget);
    await tester.tap(find.text('同步评分'));
    await tester.pump();
    expect(synced, 1);

    await tester.pump(const Duration(seconds: 15));
    expect(synced, 2);
    heartbeat.dispose();
  });
}
