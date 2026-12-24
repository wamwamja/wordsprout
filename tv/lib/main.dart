import 'dart:async';
import 'dart:io';

import 'src/core/api_client.dart';
import 'src/core/app_storage.dart';
import 'src/core/audio.dart';
import 'src/core/batch_store.dart';
import 'src/core/errors.dart';
import 'src/core/host_directory.dart';
import 'src/core/host_heartbeat.dart';
import 'src/core/host_store.dart';
import 'src/core/media_cache.dart';
import 'src/core/models.dart';
import 'src/core/pairing_service.dart';
import 'src/core/pending_store.dart';
import 'src/core/practice_controller.dart';
import 'src/core/review_controller.dart';
import 'src/core/time.dart';
import 'src/ui/home_page.dart';
import 'src/ui/host_switch_page.dart';
import 'src/ui/material.dart';
import 'src/ui/pairing_page.dart';
import 'src/ui/practice_page.dart';
import 'src/ui/review_page.dart';
import 'src/ui/tv_ui.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const WordsproutTvApp());
}

/// 电视端根组件。负责多主机 book、首页/复习页/切换主机页之间的切换，
/// 以及 UDP 主机发现的依赖装配。
class WordsproutTvApp extends StatefulWidget {
  const WordsproutTvApp({super.key, this.storage});

  /// 测试注入固定的存储目录；生产环境从 Android 文档目录解析。
  final AppStorage? storage;

  @override
  State<WordsproutTvApp> createState() => _WordsproutTvAppState();
}

class _WordsproutTvAppState extends State<WordsproutTvApp>
    with WidgetsBindingObserver {
  final _navigatorKey = GlobalKey<NavigatorState>();
  AppStorage? _storage;
  HostStore? _hostStore;
  HostBook? _book;
  TvConfig? _config;
  HostDirectory? _directory;
  final _heartbeat = HostHeartbeat();
  PairingService? _pairingService;
  DesktopApi? _api;
  BatchStore? _batchStore;
  PendingStore? _pendingStore;
  MediaCache? _mediaCache;
  ReviewController? _review;

  bool _loading = true;
  bool _pairing = false;
  bool _starting = false;
  bool _reviewOpen = false;
  String? _bootError;
  String? _notice;
  int _homeEpoch = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_boot());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pairingService?.dispose();
    final directory = _directory;
    _directory = null;
    if (directory != null) {
      directory.removeListener(_onDirectoryChanged);
      directory.dispose();
    }
    unawaited(releaseMulticastLock());
    _disposeServices();
    _heartbeat.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _heartbeat.watch(
      state == AppLifecycleState.resumed && !_pairing ? _api : null,
    );
    if (state == AppLifecycleState.resumed &&
        !_pairing &&
        !_starting &&
        !_reviewOpen &&
        _config != null) {
      // 从后台回来时让首页重新请求一次，避免显示过期到期数。
      setState(() => _homeEpoch++);
    }
  }

  Future<void> _boot() async {
    try {
      final storage = widget.storage ?? await AppStorage.resolve();
      final hostStore = HostStore(storage);
      final book = await hostStore.load();
      final active = book.activeHost;
      var warning = hostStore.lastWarning;
      if (active != null) {
        warning ??= await _migrateLegacyData(storage, active.hostId);
      }

      // 即使还没有主机也先监听广播；配对成功后直接就能看到在线状态。
      final directory = HostDirectory();
      await directory.start();
      directory.setKnownHosts(book.hosts.map((host) => host.hostId));
      directory.addListener(_onDirectoryChanged);
      unawaited(requestMulticastLock());

      if (!mounted) {
        directory.dispose();
        return;
      }
      setState(() {
        _storage = storage;
        _hostStore = hostStore;
        _book = book;
        _config = active;
        _directory = directory;
        _pairing = active == null;
        _loading = false;
        _notice = warning;
        _homeEpoch++;
      });
      if (active != null) {
        _ensureServices(active);
      } else {
        _openPairing();
      }
    } on StorageException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _bootError = error.message;
        _pairing = true;
      });
      _openPairing();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _bootError = '电视无法打开本地存储：$error';
      });
    }
  }

  /// 旧版单主机数据迁移到当前活动主机；返回给用户看的一次性提示。
  Future<String?> _migrateLegacyData(AppStorage storage, String hostId) async {
    String? warning;
    try {
      final migrated = await PendingStore(storage).migrateLegacy(hostId);
      if (migrated > 0) {
        warning = '已把 $migrated 条旧评分归到当前主机。';
      }
    } on StorageException catch (error) {
      warning = error.message;
    } on Object {
      warning = '旧评分迁移失败，已保留原文件。';
    }
    try {
      final moved = await BatchStore(storage, hostId: hostId).migrateLegacy();
      if (moved) {
        warning ??= '已把旧缓存批次迁移到当前主机。';
      }
    } on StorageException catch (error) {
      warning ??= error.message;
    } on Object {
      warning ??= '旧缓存批次迁移失败，已保留原文件。';
    }
    return warning;
  }

  void _ensureServices(TvConfig config) {
    _disposeServices();
    final storage = _storage;
    if (storage == null) return;
    final api = HttpDesktopApi(config: config);
    _api = api;
    _watchActiveHost();
    _batchStore = BatchStore(storage, hostId: config.hostId);
    _pendingStore = PendingStore(storage);
    _mediaCache = MediaCache(storage);
  }

  /// 活动主机地址变化时只换 HTTP 客户端，保留当前批次的 pending 与进度。
  void _replaceApi() {
    final config = _config;
    if (config == null) return;
    final previous = _api;
    final next = HttpDesktopApi(config: config);
    _api = next;
    _watchActiveHost();
    _review?.replaceApi(next);
    previous?.close();
  }

  void _watchActiveHost() {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!_pairing && (state == null || state == AppLifecycleState.resumed)) {
      _heartbeat.watch(_api);
    }
  }

  void _disposeServices() {
    _heartbeat.watch(null);
    _review?.dispose();
    _review = null;
    _api?.close();
    _api = null;
    _batchStore = null;
    _pendingStore = null;
    _mediaCache = null;
  }

  void _openPairing() {
    _heartbeat.watch(null);
    final storage = _storage;
    if (storage == null) return;
    _pairingService?.dispose();
    _pairingService = PairingService(storage: storage, deviceName: '客厅电视');
  }

  Future<void> _onPaired(TvConfig config) async {
    final store = _hostStore;
    final storage = _storage;
    HostBook book;
    String? warning;
    if (store != null && storage != null) {
      try {
        book = await store.load();
      } on Object {
        book = HostBook(hosts: <TvConfig>[config], activeHostId: config.hostId);
      }
      final active = book.activeHost ?? config;
      // 只有“第一次配对”才需要收编可能残留的旧版 pending/batch；
      // 添加第二台主机时不能把旧数据误归到新主机。
      if (book.hosts.length == 1) {
        warning = await _migrateLegacyData(storage, active.hostId);
      }
    } else {
      book = HostBook(hosts: <TvConfig>[config], activeHostId: config.hostId);
    }
    final active = book.activeHost ?? config;
    final service = _pairingService;
    _pairingService = null;
    service?.dispose();
    if (!mounted) return;
    _book = book;
    _directory?.setKnownHosts(book.hosts.map((host) => host.hostId));
    setState(() {
      _config = active;
      _pairing = false;
      _starting = false;
      _notice = warning;
      _homeEpoch++;
    });
    _ensureServices(active);
  }

  Future<void> _cancelPairing() async {
    if (_config == null) return;
    final service = _pairingService;
    _pairingService = null;
    service?.dispose();
    if (mounted) {
      setState(() {
        _pairing = false;
        _homeEpoch++;
      });
      _watchActiveHost();
    }
  }

  Future<void> _beginAddHost() async {
    if (!mounted) return;
    setState(() {
      _pairing = true;
      _notice = null;
    });
    _openPairing();
  }

  Future<void> _repair() async {
    if (!mounted) return;
    setState(() {
      _pairing = true;
      _notice = null;
    });
    _openPairing();
  }

  /// 401 只标记当前主机；有别的健康主机时自动切过去，否则停在配对页。
  Future<void> _handleUnauthorized() async {
    final book = _book;
    final current = _config;
    final store = _hostStore;
    if (book == null || current == null || store == null) return;

    final updated = book.copy()..markNeedsRepair(current.hostId);
    final candidates = updated.hosts
        .where((host) => host.hostId != current.hostId && !host.needsRepair)
        .toList();
    candidates.sort((a, b) {
      final aTime = a.lastUsedAtMs ?? a.pairedAtMs;
      final bTime = b.lastUsedAtMs ?? b.pairedAtMs;
      return bTime.compareTo(aTime);
    });
    final fallback = candidates.isEmpty ? null : candidates.first;
    if (fallback != null) {
      updated.setActive(fallback.hostId, usedAtMs: systemNowMs());
    }
    var saveFailed = false;
    try {
      await store.save(updated);
    } on Object {
      saveFailed = true;
    }
    if (!mounted) return;
    _book = updated;
    _starting = false;
    if (fallback != null) {
      final active = updated.activeHost ?? fallback;
      _config = active;
      setState(() {
        _pairing = false;
        _notice = saveFailed
            ? '「${current.displayName}」需要重新配对，但主机列表保存失败。'
            : '「${current.displayName}」的配对已失效，已切换到「${fallback.displayName}」。需要时可重新配对该主机。';
        _homeEpoch++;
      });
      _ensureServices(active);
    } else {
      _config = updated.activeHost ?? current;
      setState(() {
        _pairing = true;
        _notice = '「${current.displayName}」的配对已失效，请重新配对。其他主机不受影响。';
        _homeEpoch++;
      });
      _openPairing();
    }
  }

  Future<void> _openHostSwitch() async {
    final navigator = _navigatorKey.currentState;
    final book = _book;
    if (navigator == null || book == null) return;
    final directory = _directory;
    final presence = Listenable.merge([directory, _heartbeat]);
    await navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => HostSwitchPage(
          loadEntries: _loadHostEntries,
          isOnline: (hostId) => hostId == _config?.hostId
              ? _heartbeat.value == HostLink.connected
              : directory?.isOnline(hostId) ?? false,
          presence: presence,
          unfinishedBatchCount: _unfinishedBatchCount,
          onSwitch: _switchHost,
          onAddHost: _beginAddHost,
          onRemoveHost: _removeHost,
          onRepairCurrent: _repair,
        ),
      ),
    );
    if (!mounted) return;
    setState(() => _homeEpoch++);
  }

  Future<HostSwitchSnapshot> _loadHostEntries() async {
    final book = _book;
    final storage = _storage;
    if (book == null || storage == null) {
      return const HostSwitchSnapshot(
        entries: <HostSwitchEntry>[],
        activeHostId: null,
      );
    }
    final pending = PendingStore(storage);
    final entries = <HostSwitchEntry>[];
    for (final host in book.hosts) {
      entries.add(
        HostSwitchEntry(
          host: host,
          pendingCount: await pending.countForHost(host.hostId),
        ),
      );
    }
    entries.sort((a, b) {
      final aActive = a.host.hostId == book.activeHostId;
      final bActive = b.host.hostId == book.activeHostId;
      if (aActive != bActive) return aActive ? -1 : 1;
      final aTime = a.host.lastUsedAtMs ?? a.host.pairedAtMs;
      final bTime = b.host.lastUsedAtMs ?? b.host.pairedAtMs;
      return bTime.compareTo(aTime);
    });
    return HostSwitchSnapshot(
      entries: entries,
      activeHostId: book.activeHostId,
    );
  }

  Future<int> _unfinishedBatchCount() async {
    final store = _batchStore;
    if (store == null) return 0;
    try {
      return await store.remainingCount();
    } on StorageException {
      return 0;
    }
  }

  Future<void> _flushPendingForActiveHost() async {
    final config = _config;
    final api = _api;
    final storage = _storage;
    if (config == null || api == null || storage == null) return;
    final controller = ReviewController(
      api: api,
      batchStore: BatchStore(storage, hostId: config.hostId),
      pendingStore: PendingStore(storage),
      mediaCache: MediaCache(storage),
      audio: const MethodChannelAudio(),
      hostId: config.hostId,
    );
    try {
      await controller.flushPending();
    } on Object {
      // 切换主机不因为一次回传失败而阻塞；评分留在 pending。
    } finally {
      controller.dispose();
    }
  }

  Future<void> _finishActiveBatch() async {
    final store = _batchStore;
    if (store == null) return;
    CachedBatch? batch;
    try {
      batch = await store.load();
    } on StorageException {
      batch = null;
    }
    if (batch != null) {
      try {
        await _api?.releaseLease(batch.lease.id);
      } on Object {
        // 租约释放失败就等 15 分钟自然过期。
      }
    }
    try {
      await store.clear();
    } on Object {
      // 清不掉本地缓存不阻塞切换。
    }
  }

  Future<bool> _switchHost(
    String hostId, {
    required bool finishBatch,
  }) async {
    final book = _book;
    final store = _hostStore;
    if (book == null || store == null) return false;
    if (book.activeHostId == hostId) return true;
    if (book.hostById(hostId) == null) return false;

    await _flushPendingForActiveHost();
    if (finishBatch) await _finishActiveBatch();
    final updated = book.copy()..setActive(hostId, usedAtMs: systemNowMs());
    try {
      await store.save(updated);
    } on Object {
      return false;
    }
    if (!mounted) return true;
    final next = updated.activeHost;
    if (next == null) return false;
    _book = updated;
    setState(() {
      _config = next;
      _starting = false;
      _notice = null;
      _homeEpoch++;
    });
    _ensureServices(next);
    return true;
  }

  Future<void> _removeHost(String hostId) async {
    final book = _book;
    final storage = _storage;
    final store = _hostStore;
    if (book == null || storage == null || store == null) return;
    if (book.hostById(hostId) == null) return;

    final wasActive = book.activeHostId == hostId;
    if (wasActive) {
      await _flushPendingForActiveHost();
      await _finishActiveBatch();
    }
    final updated = book.copy()..remove(hostId);
    try {
      await store.save(updated);
    } on Object {
      // 保存失败时保留主机和它的 pending/批次，避免两处状态不一致。
      if (mounted) setState(() => _notice = '移除主机失败，请重试。');
      return;
    }
    _book = updated;
    _directory?.setKnownHosts(updated.hosts.map((host) => host.hostId));
    try {
      await PendingStore(storage).removeForHost(hostId);
    } on StorageException {
      // 损坏的 pending 文件无法按主机拆分；移除主机时一并清掉。
      try {
        if (await storage.pendingFile.exists()) {
          await storage.pendingFile.delete();
        }
      } on FileSystemException {
        // 忽略。
      }
    }
    try {
      await BatchStore(storage, hostId: hostId).clear();
    } on Object {
      // 主机已经从 hosts.json 移除；孤儿缓存不影响使用。
    }
    if (!mounted) return;
    if (!wasActive) {
      setState(() => _homeEpoch++);
      return;
    }
    final next = updated.activeHost;
    if (next == null) {
      _disposeServices();
      setState(() {
        _config = null;
        _pairing = true;
        _notice = '已经移除所有主机，请配对一台新的。';
        _homeEpoch++;
      });
      _openPairing();
    } else {
      setState(() {
        _config = next;
        _pairing = false;
        _notice = '已切换到「${next.displayName}」。';
        _homeEpoch++;
      });
      _ensureServices(next);
    }
  }

  void _onDirectoryChanged() {
    if (!mounted) return;
    final directory = _directory;
    final book = _book;
    if (directory == null || book == null) {
      setState(() {});
      return;
    }
    var bookChanged = false;
    var activeAddressChanged = false;
    for (final host in book.hosts) {
      final presence = directory.presenceFor(host.hostId);
      if (presence == null) continue;
      final addressChanged =
          presence.address != host.desktopHost ||
          presence.port != host.desktopPort;
      final nameChanged =
          presence.name.isNotEmpty && presence.name != host.desktopName;
      final seenChanged = host.lastSeenAtMs != presence.lastSeenAtMs;
      if (!addressChanged && !nameChanged && !seenChanged) continue;
      // Presence arrives every 2 s. Keep last_seen in memory, but only persist
      // hosts.json when the address or name actually changed, so the TV does
      // not rewrite the file every couple of seconds.
      if (addressChanged || nameChanged) bookChanged = true;
      book.replace(
        host.copyWith(
          desktopHost: addressChanged ? presence.address : host.desktopHost,
          desktopPort: addressChanged ? presence.port : host.desktopPort,
          desktopName: nameChanged ? presence.name : host.desktopName,
          lastSeenAtMs: presence.lastSeenAtMs,
        ),
      );
      if (book.activeHostId == host.hostId && addressChanged) {
        activeAddressChanged = true;
      }
    }
    if (activeAddressChanged) {
      _config = book.activeHost;
      _replaceApi();
    }
    if (bookChanged) {
      unawaited(_hostStore?.save(book));
    }
    setState(() {
      _config = book.activeHost;
    });
  }

  Future<void> _startReview({bool syncOnly = false}) async {
    if (_starting || _reviewOpen) return;
    final config = _config;
    final api = _api;
    final navigator = _navigatorKey.currentState;
    if (config == null || api == null || navigator == null) return;
    setState(() {
      _starting = true;
      _notice = null;
    });
    _review?.dispose();
    final controller = ReviewController(
      api: api,
      batchStore: _batchStore!,
      pendingStore: _pendingStore!,
      mediaCache: _mediaCache!,
      audio: const MethodChannelAudio(),
      hostId: config.hostId,
    );
    _review = controller;

    try {
      if (syncOnly) {
        await controller.flushPending();
        if (!mounted) return;
        if (controller.unauthorized) {
          await _handleUnauthorized();
          return;
        }
        setState(() {
          _notice = controller.notice;
          _homeEpoch++;
          _starting = false;
        });
        return;
      }
      final result = await controller.startReview();
      if (!mounted) return;
      if (result.mode == StartMode.noDue) {
        setState(() {
          _homeEpoch++;
          _starting = false;
        });
        return;
      }
      final route = MaterialPageRoute<ReviewExit>(
        builder: (_) => ReviewPage(
          session: controller,
          api: () => controller.api,
          heartbeat: _heartbeat,
          onKeepScreenOn: const MethodChannelAudio().setKeepScreenOn,
        ),
      );
      _reviewOpen = true;
      setState(() => _starting = false);
      final ReviewExit? exit;
      try {
        exit = await navigator.push(route);
        await route.completed;
      } finally {
        _reviewOpen = false;
      }
      if (!mounted) return;
      if (controller.unauthorized) {
        await _handleUnauthorized();
        return;
      }
      if (exit == ReviewExit.another) {
        await _startReview();
      } else if (exit == ReviewExit.practice) {
        await _startPractice();
      } else {
        setState(() => _homeEpoch++);
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      if (error.unauthorized) {
        await _handleUnauthorized();
        return;
      }
      setState(() {
        _starting = false;
        _notice = error.message;
      });
    } on StorageException catch (error) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _notice = error.message;
      });
    } on Object catch (error, stack) {
      if (!mounted) return;
      debugPrint('Failed to start TV review: $error\n$stack');
      setState(() {
        _starting = false;
        _notice = '暂时无法开始复习，请重试。';
      });
    }
  }

  Future<void> _startPractice() async {
    if (_starting || _reviewOpen) return;
    final config = _config;
    final api = _api;
    final mediaCache = _mediaCache;
    final navigator = _navigatorKey.currentState;
    if (config == null || api == null || mediaCache == null || navigator == null) {
      return;
    }
    setState(() {
      _starting = true;
      _notice = null;
    });
    final controller = PracticeController(
      api: api,
      mediaCache: mediaCache,
      audio: const MethodChannelAudio(),
    );
    try {
      await controller.load();
      if (!mounted) return;
      if (controller.cards.isEmpty) {
        setState(() {
          _starting = false;
          _notice = '这个分组还没有可练习的图卡。图卡需要图片或表情，以及发音。';
          _homeEpoch++;
        });
        return;
      }
      final route = MaterialPageRoute<PracticeExit>(
        builder: (_) => PracticePage(
          controller: controller,
          onKeepScreenOn: const MethodChannelAudio().setKeepScreenOn,
        ),
      );
      _reviewOpen = true;
      setState(() => _starting = false);
      final PracticeExit? exit;
      try {
        exit = await navigator.push(route);
        await route.completed;
      } finally {
        _reviewOpen = false;
      }
      if (!mounted) return;
      if (exit == PracticeExit.again) {
        await _startPractice();
      } else {
        setState(() => _homeEpoch++);
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      if (error.unauthorized) {
        await _handleUnauthorized();
        return;
      }
      setState(() {
        _starting = false;
        _notice = error.message;
        _homeEpoch++;
      });
    } on Object catch (error, stack) {
      if (!mounted) return;
      debugPrint('Failed to start TV practice: $error\n$stack');
      setState(() {
        _starting = false;
        _notice = '暂时无法开始练习，请重试。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '词芽',
      debugShowCheckedModeBanner: false,
      theme: TvTheme.data,
      navigatorKey: _navigatorKey,
      home: _buildHome(),
    );
  }

  Widget _buildHome() {
    if (_loading) {
      return const TvPage(
        hint: '遥控器：方向键选择 · 中键确认',
        child: TvLoading(message: '正在打开词芽…'),
      );
    }
    if (_bootError != null && _config == null && !_pairing) {
      return TvPage(
        hint: '遥控器：返回键退出',
        child: Center(
          child: TvNotice(kind: TvNoticeKind.error, message: _bootError!),
        ),
      );
    }
    final storage = _storage;
    if (_pairing) {
      if (storage == null) {
        return TvPage(
          hint: '遥控器：返回键退出',
          child: Center(
            child: _bootError == null
                ? const TvLoading(message: '正在准备配对…')
                : TvNotice(
                    kind: TvNoticeKind.error,
                    message: _bootError!,
                  ),
          ),
        );
      }
      final service = _pairingService;
      if (service == null) {
        return const TvPage(
          hint: '遥控器：返回键退出',
          child: TvLoading(message: '正在准备配对…'),
        );
      }
      return PairingPage(
        controller: service,
        initialNotice: _notice ?? _bootError,
        onPaired: (config) => unawaited(_onPaired(config)),
        onCancel: _config == null ? null : () => unawaited(_cancelPairing()),
      );
    }
    final config = _config;
    final api = _api;
    final batchStore = _batchStore;
    final pendingStore = _pendingStore;
    if (config == null ||
        api == null ||
        batchStore == null ||
        pendingStore == null) {
      return const TvPage(
        hint: '遥控器：返回键退出',
        child: TvLoading(message: '正在准备…'),
      );
    }
    return HomePage(
      key: ValueKey<int>(_homeEpoch),
      config: config,
      api: api,
      batchStore: batchStore,
      pendingStore: pendingStore,
      onStartReview: _startReview,
      onStartPractice: _startPractice,
      onSyncPending: () => _startReview(syncOnly: true),
      onRepair: _repair,
      onUnauthorized: _handleUnauthorized,
      onSwitchHost: _openHostSwitch,
      heartbeat: _heartbeat,
      starting: _starting,
      notice: _notice,
    );
  }
}
