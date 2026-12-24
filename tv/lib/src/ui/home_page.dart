import 'dart:async';

import '../core/api_client.dart';
import '../core/batch_store.dart';
import '../core/errors.dart';
import '../core/host_heartbeat.dart';
import '../core/models.dart';
import '../core/pending_store.dart';
import 'material.dart';
import 'study_ui.dart';
import 'records_page.dart';
import 'tv_ui.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.config,
    required this.api,
    required this.batchStore,
    required this.pendingStore,
    required this.onStartReview,
    required this.onStartPractice,
    required this.onSyncPending,
    required this.onRepair,
    required this.onUnauthorized,
    this.onSwitchHost,
    required this.heartbeat,
    this.starting = false,
    this.notice,
  });

  final TvConfig config;
  final DesktopApi api;
  final BatchStore batchStore;
  final PendingStore pendingStore;
  final Future<void> Function() onStartReview;
  final Future<void> Function() onStartPractice;
  final Future<void> Function() onSyncPending;
  final Future<void> Function() onRepair;
  final Future<void> Function() onUnauthorized;

  /// 打开“切换主机”页；为空时不显示入口（旧测试/嵌入场景）。
  final Future<void> Function()? onSwitchHost;

  final HostHeartbeat heartbeat;

  final bool starting;
  final String? notice;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _loading = false;
  bool _refreshing = false;
  bool _initialLoad = true;
  bool get _connected => widget.heartbeat.value == HostLink.connected;
  SessionSnapshot? _session;
  CachedBatch? _cachedBatch;
  String? _error;
  bool _offline = false;
  bool _notConfigured = false;
  int _cachedRemaining = 0;
  int _pendingCount = 0;
  Timer? _syncTimer;

  @override
  void initState() {
    super.initState();
    widget.heartbeat.addListener(_onHeartbeat);
    unawaited(_load());
    _syncTimer = Timer.periodic(const Duration(seconds: 15), (timer) {
      if (_refreshing ||
          widget.starting ||
          widget.config.needsRepair ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
      if (_pendingCount > 0) {
        unawaited(widget.onSyncPending());
      } else if (timer.tick.isEven && _connected) {
        // Keep the Start button in sync when the host adds or studies cards.
        unawaited(_load(silent: true));
      }
    });
  }

  void _onHeartbeat() {
    if (!mounted || widget.config.needsRepair) return;
    final status = widget.heartbeat.value;
    if (status == HostLink.connecting) return;
    final active =
        !widget.starting && ModalRoute.of(context)?.isCurrent == true;
    if (status == HostLink.unauthorized) {
      if (active && !_refreshing) unawaited(widget.onUnauthorized());
      return;
    }
    if (status == HostLink.offline) {
      setState(() {
        _session = null;
        _offline = true;
        _notConfigured = false;
      });
    } else if (active && !_refreshing) {
      // On recovery reload the real queue, without opening a review lease.
      unawaited(_load());
    }
  }

  @override
  void didUpdateWidget(HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.heartbeat != widget.heartbeat) {
      oldWidget.heartbeat.removeListener(_onHeartbeat);
      widget.heartbeat.addListener(_onHeartbeat);
    }
    if (identical(widget.api, oldWidget.api)) return;
    if (widget.config.needsRepair || widget.starting || _refreshing) return;
    if (ModalRoute.of(context)?.isCurrent == true) unawaited(_load());
  }

  @override
  void dispose() {
    widget.heartbeat.removeListener(_onHeartbeat);
    _syncTimer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      if (!silent || !_connected) setState(() => _loading = true);
      // An address change closes the old client. Ignore its late response.
      DesktopApi api;
      do {
        api = widget.api;
        await _readSession(api);
      } while (mounted && !identical(api, widget.api));
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _readSession(DesktopApi api) async {
    CachedBatch? batch;
    var remaining = 0;
    var pending = 0;
    String? error;
    try {
      batch = await widget.batchStore.load();
      if (batch != null) {
        final pendingCards = await widget.pendingStore.cardIdsForLease(
          batch.lease.id,
          hostId: widget.config.hostId,
        );
        remaining = batch.remainingCards
            .where((card) => !pendingCards.contains(card.cardId))
            .length;
      }
      pending = await widget.pendingStore.countForHost(widget.config.hostId);
    } on StorageException {
      error = '本机缓存无法读取，联网后可以开始新的一批。';
    }

    if (!mounted || !identical(api, widget.api)) return;
    SessionSnapshot? session;
    var connected = false;
    var offline = false;
    var notConfigured = false;
    if (widget.config.needsRepair) {
      error = '这台主机的配对已失效，请重新配对后再复习。';
    } else {
      try {
        session = await api.fetchSession();
        connected = true;
      } on ApiException catch (failure) {
        if (!mounted || !identical(api, widget.api)) return;
        if (failure.unauthorized) {
          await widget.onUnauthorized();
          return;
        }
        offline = failure.isNetwork;
        notConfigured = failure.notConfigured;
        // The host can answer even when it has no shared group yet.
        connected = notConfigured || failure.busy;
        error = failure.message;
      } on Object catch (failure, stack) {
        debugPrint('Failed to load TV session: $failure\n$stack');
        error = '暂时无法读取共享内容，请重试。';
      }
    }

    if (!mounted || !identical(api, widget.api)) return;
    if (widget.heartbeat.value == HostLink.unauthorized) {
      await widget.onUnauthorized();
      return;
    }
    if (connected) widget.heartbeat.confirm(api);
    setState(() {
      // A single failed refresh must not discard an otherwise live session.
      if (offline && _connected && _session != null) {
        _loading = false;
        return;
      }
      _session = session;
      _cachedBatch = batch;
      _cachedRemaining = remaining;
      _pendingCount = pending;
      _offline = offline;
      _notConfigured = notConfigured;
      _error = error;
      _loading = false;
      _initialLoad = false;
    });
  }

  Future<void> _confirmRepair() async {
    final confirmed = await showStudyConfirm(
      context,
      title: '重新配对当前主机？',
      message: '请在「${widget.config.displayName}」上重新确认这台电视。'
          '电视上已保存的评分会保留，其他主机不受影响。',
      confirmLabel: '重新配对',
      cancelLabel: '取消',
    );
    if (confirmed && mounted) await widget.onRepair();
  }

  @override
  Widget build(BuildContext context) {
    if (_initialLoad) {
      return const StudyPage(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                color: TvColors.primary,
              ),
            ),
            SizedBox(width: 14),
            Text('连接中', style: TextStyle(fontSize: 24, color: TvColors.ink)),
          ],
        ),
      );
    }

    final session = _session;
    final canReview = session != null
        ? session.reviewCount > 0
        : _offline && _cachedRemaining > 0;
    final canSync = !widget.config.needsRepair && _pendingCount > 0;
    final canPractice = session != null && session.reviewCount == 0;
    final practiceFirst = canPractice && !canSync;
    final profile = session?.profile ?? _cachedBatch?.profile;
    final group = session?.group ?? _cachedBatch?.group;
    final title = switch ((session, _offline, _notConfigured)) {
      (final snapshot?, _, _) when snapshot.reviewCount == 0 => '暂无待复习',
      (final snapshot?, _, _) when snapshot.dueCount == 0 =>
        '${snapshot.availableNewCount} 个新词待学',
      (final snapshot?, _, _) when snapshot.availableNewCount > 0 =>
        '${snapshot.dueCount} 张复习 · ${snapshot.availableNewCount} 个新词',
      (final snapshot?, _, _) => '${snapshot.dueCount} 张待复习',
      (null, true, _) when canReview => '$_cachedRemaining 张可离线复习',
      (null, true, _) => '暂时连不上主机',
      (null, _, true) => '还没选共享分组',
      _ => '暂时无法加载',
    };
    final detail = switch ((session, _offline, _notConfigured)) {
      (_?, _, _) => null,
      (null, true, _) when canReview => '可以继续复习已缓存的卡片。',
      (null, true, _) => '确认主机上的词芽已打开，再试一次。',
      (null, _, true) => '请在主机词芽的「电视共享」里选择分组。',
      _ => _error,
    };
    final notice = widget.notice ?? (session != null ? _error : null);
    final needsRepair = widget.config.needsRepair;
    final actionLabel = switch ((canReview, canSync, widget.starting)) {
      _ when needsRepair => '重新配对当前主机',
      (true, _, true) => '正在准备卡片…',
      (_, true, true) => '正在同步评分…',
      _ when practiceFirst && widget.starting => '正在准备练习…',
      (true, _, _) when session?.dueCount == 0 => '开始学新词',
      (true, _, _) => _offline ? '继续复习' : '开始复习',
      (_, true, _) => '同步评分',
      _ when practiceFirst => '随机看图练习',
      _ when _loading => '正在刷新…',
      _ => session == null ? '重试连接' : '刷新进度',
    };
    final actionIcon = needsRepair
        ? Icons.settings_outlined
        : canReview
        ? Icons.play_arrow_rounded
        : practiceFirst
        ? Icons.image_outlined
        : Icons.refresh_rounded;
    final Future<void> Function()? primaryAction = needsRepair
        ? _confirmRepair
        : canReview
        ? widget.onStartReview
        : canSync
        ? widget.onSyncPending
        : practiceFirst
        ? widget.onStartPractice
        : _load;

    return StudyPage(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(6),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 660;
            final reviewPanel = Container(
              width: double.infinity,
              padding: EdgeInsets.all(wide ? 30 : 20),
              decoration: BoxDecoration(
                color: TvColors.surface,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: TvColors.backgroundDeep),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    profile == null
                        ? '今天的复习'
                        : '${profile.avatar.isEmpty ? '🌱' : profile.avatar}  ${profile.name}  ·  ${group?.name ?? '共享复习'}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 21,
                      color: TvColors.inkSoft,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    title,
                    style: TextStyle(
                      color: TvColors.ink,
                      fontSize: wide ? 46 : 34,
                      height: 1.1,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (detail != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      detail,
                      style: const TextStyle(
                        fontSize: 20,
                        color: TvColors.inkSoft,
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  StudyButton(
                    label: actionLabel,
                    icon: actionIcon,
                    primary: true,
                    autofocus: true,
                    busy: widget.starting || _loading,
                    onPressed: primaryAction,
                  ),
                  if (canPractice) ...[
                    const SizedBox(height: 12),
                    StudyButton(
                      label: practiceFirst ? '刷新进度' : '随机看图练习',
                      icon: practiceFirst ? Icons.refresh_rounded : Icons.image_outlined,
                      onPressed: widget.starting || _loading
                          ? null
                          : practiceFirst ? _load : widget.onStartPractice,
                    ),
                  ],
                  if (notice != null) ...[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        notice,
                        style: const TextStyle(
                          fontSize: 18,
                          color: TvColors.amber,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            );

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _HomeHeader(
                  connected: _connected,
                  desktopName: widget.config.displayName,
                  loading:
                      _loading || widget.heartbeat.value == HostLink.connecting,
                ),
                const SizedBox(height: 22),
                if (session != null && wide)
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(flex: 3, child: reviewPanel),
                        const SizedBox(width: 18),
                        Expanded(
                          flex: 2,
                          child: _GardenPanel(garden: session.garden),
                        ),
                      ],
                    ),
                  )
                else
                  reviewPanel,
                const SizedBox(height: 20),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 20,
                  runSpacing: 12,
                  children: [
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        if (session != null && session.supportsStats)
                          StudyButton(
                            label: '学习记录',
                            compact: true,
                            icon: Icons.bar_chart_rounded,
                            onPressed: widget.starting ? null : () async {
                              await Navigator.of(context).push(MaterialPageRoute<void>(
                                builder: (_) => RecordsPage(
                                  session: session,
                                  api: () => widget.api,
                                  heartbeat: widget.heartbeat,
                                  pending: _pendingCount,
                                ),
                              ));
                              if (mounted) await _load(silent: true);
                            },
                          ),
                        if (canReview || canSync)
                          StudyButton(
                            label: '刷新',
                            icon: Icons.refresh_rounded,
                            compact: true,
                            busy: _loading,
                            onPressed: widget.starting ? null : _load,
                          ),
                        if (canReview && canSync)
                          StudyButton(
                            label: '同步评分',
                            icon: Icons.sync_rounded,
                            compact: true,
                            onPressed: widget.starting || _loading
                                ? null
                                : widget.onSyncPending,
                          ),
                        if (widget.onSwitchHost != null)
                          StudyButton(
                            label: '切换主机',
                            icon: Icons.swap_horiz_rounded,
                            compact: true,
                            onPressed: widget.starting
                                ? null
                                : widget.onSwitchHost,
                          ),
                        StudyButton(
                          label: '重新配对',
                          icon: Icons.settings_outlined,
                          compact: true,
                          onPressed: widget.starting ? null : _confirmRepair,
                        ),
                      ],
                    ),
                    if (_pendingCount > 0)
                      Text(
                        '$_pendingCount 条评分待同步',
                        style: const TextStyle(
                          fontSize: 18,
                          color: TvColors.amber,
                        ),
                      ),
                  ],
                ),
                if (session != null && !wide) ...[
                  const SizedBox(height: 20),
                  _GardenPanel(garden: session.garden),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _HomeHeader extends StatelessWidget {
  const _HomeHeader({
    required this.connected,
    required this.desktopName,
    required this.loading,
  });

  final bool connected;
  final String desktopName;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final status = loading
        ? '连接中'
        : connected
        ? '已连接'
        : '已离线';
    return Row(
      children: [
        const Icon(Icons.eco_rounded, color: TvColors.green, size: 30),
        const SizedBox(width: 8),
        const Text(
          '词芽',
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w800,
            color: TvColors.ink,
          ),
        ),
        const SizedBox(width: 18),
        Expanded(
          child: Text(
            '当前主机 · $desktopName',
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: TvColors.ink,
            ),
          ),
        ),
        const SizedBox(width: 14),
        TvStatusPill(text: status, online: connected && !loading),
      ],
    );
  }
}

class _GardenPanel extends StatelessWidget {
  const _GardenPanel({required this.garden});

  final Garden garden;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: TvColors.surfaceAlt,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: TvColors.backgroundDeep),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '分组花园',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              color: TvColors.ink,
            ),
          ),
          const SizedBox(height: 18),
          _count(Icons.eco_outlined, '正在发芽', garden.sproutingCount),
          const SizedBox(height: 12),
          _count(Icons.local_florist_outlined, '已经开花', garden.bloomingCount),
        ],
      ),
    );
  }

  Widget _count(IconData icon, String label, int count) {
    return Row(
      children: [
        Icon(icon, size: 25, color: TvColors.green),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(fontSize: 20, color: TvColors.inkSoft),
          ),
        ),
        Text(
          '$count',
          style: const TextStyle(
            fontSize: 30,
            fontWeight: FontWeight.w700,
            color: TvColors.ink,
          ),
        ),
      ],
    );
  }
}
