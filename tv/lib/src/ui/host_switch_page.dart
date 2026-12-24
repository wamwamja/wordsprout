import 'dart:async';

import 'package:flutter/services.dart';

import '../core/models.dart';
import '../core/time.dart';
import 'material.dart';
import 'study_ui.dart';
import 'tv_ui.dart';

/// 主机列表的一行：主机本身 + 该主机待同步的评分数。
class HostSwitchEntry {
  const HostSwitchEntry({required this.host, required this.pendingCount});

  final TvConfig host;
  final int pendingCount;
}

/// 主机列表快照；active 由 main 实时给出，移除/切换后重新加载。
class HostSwitchSnapshot {
  const HostSwitchSnapshot({required this.entries, required this.activeHostId});

  final List<HostSwitchEntry> entries;
  final String? activeHostId;
}

/// 电视多主机切换页：大字号、整行可聚焦，遥控器上下选中、中键切换。
class HostSwitchPage extends StatefulWidget {
  const HostSwitchPage({
    super.key,
    required this.loadEntries,
    required this.isOnline,
    required this.unfinishedBatchCount,
    required this.onSwitch,
    required this.onAddHost,
    required this.onRemoveHost,
    required this.onRepairCurrent,
    this.presence,
    this.nowMs,
  });

  final Future<HostSwitchSnapshot> Function() loadEntries;
  final bool Function(String hostId) isOnline;

  /// 当前主机缓存里还有多少张未复习的卡；用于“结束本批并切换”确认。
  final Future<int> Function() unfinishedBatchCount;

  /// 返回是否切换成功；成功时页面自动回到首页。
  final Future<bool> Function(String hostId, {required bool finishBatch})
  onSwitch;

  final Future<void> Function() onAddHost;
  final Future<void> Function(String hostId) onRemoveHost;
  final Future<void> Function() onRepairCurrent;

  /// 传入 HostDirectory，在线状态变化时自动刷新列表。
  final Listenable? presence;

  /// 测试注入了固定时钟；生产用系统时间。
  final NowMs? nowMs;

  @override
  State<HostSwitchPage> createState() => _HostSwitchPageState();
}

class _HostSwitchPageState extends State<HostSwitchPage> {
  HostSwitchSnapshot? _snapshot;
  String? _selectedHostId;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.presence?.addListener(_onPresenceChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.presence?.removeListener(_onPresenceChanged);
    super.dispose();
  }

  void _onPresenceChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final snapshot = await widget.loadEntries();
      if (!mounted) return;
      final ids = snapshot.entries.map((entry) => entry.host.hostId).toSet();
      final selected = _selectedHostId;
      setState(() {
        _snapshot = snapshot;
        _selectedHostId = selected != null && ids.contains(selected)
            ? selected
            : snapshot.activeHostId ??
                  (snapshot.entries.isEmpty
                      ? null
                      : snapshot.entries.first.host.hostId);
        _loading = false;
        _busy = false;
      });
    } on Object catch (failure) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _busy = false;
        _error = '读取主机列表失败：$failure';
      });
    }
  }

  HostSwitchEntry? get _selectedEntry {
    final snapshot = _snapshot;
    final id = _selectedHostId;
    if (snapshot == null || id == null) return null;
    for (final entry in snapshot.entries) {
      if (entry.host.hostId == id) return entry;
    }
    return null;
  }

  Future<void> _switchTo(HostSwitchEntry entry) async {
    if (_busy) return;
    final activeId = _snapshot?.activeHostId;
    if (entry.host.hostId == activeId) return;

    var unfinished = 0;
    try {
      unfinished = await widget.unfinishedBatchCount();
    } on Object {
      unfinished = 0;
    }
    if (!mounted) return;

    if (unfinished > 0) {
      final confirmed = await showStudyConfirm(
        context,
        title: '结束本批并切换？',
        message:
            '当前还有 $unfinished 张卡片没复习。结束本批后这些卡片不会保留；'
            '已经评分但没同步的评分仍会留在电视上。',
        confirmLabel: '结束本批并切换',
        cancelLabel: '取消',
      );
      if (!confirmed || !mounted) return;
    }

    setState(() => _busy = true);
    bool ok;
    try {
      ok = await widget.onSwitch(
        entry.host.hostId,
        finishBatch: unfinished > 0,
      );
    } on Object {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '切换主机失败，请重试。';
      });
      return;
    }
    if (!mounted) return;
    if (ok) {
      final popped = await Navigator.of(context).maybePop();
      if (!popped && mounted) {
        setState(() => _busy = false);
        await _load();
      }
    } else {
      setState(() {
        _busy = false;
        _error = '切换主机失败，请重试。';
      });
    }
  }

  Future<void> _addHost() async {
    if (_busy) return;
    setState(() => _busy = true);
    final navigator = Navigator.of(context);
    final callback = widget.onAddHost;
    final popped = await navigator.maybePop();
    try {
      await callback();
    } on Object {
      if (mounted) setState(() => _error = '打开配对失败，请重试。');
    } finally {
      if (!popped && mounted) setState(() => _busy = false);
    }
  }

  Future<void> _repairCurrent() async {
    if (_busy) return;
    setState(() => _busy = true);
    final navigator = Navigator.of(context);
    final callback = widget.onRepairCurrent;
    final popped = await navigator.maybePop();
    try {
      await callback();
    } on Object {
      if (mounted) setState(() => _error = '打开配对失败，请重试。');
    } finally {
      if (!popped && mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(HostSwitchEntry entry) async {
    if (_busy) return;
    final pendingText = entry.pendingCount > 0
        ? '这 ${entry.pendingCount} 条未同步评分'
        : '这台主机的缓存批次';
    final confirmed = await showStudyConfirm(
      context,
      title: '移除「${entry.host.displayName}」？',
      message:
          '电视上保存的配对、$pendingText 会一起删除，且无法恢复。'
          '主机端的记录不会删除，需要时可在主机上重新配对。',
      confirmLabel: '移除主机',
      cancelLabel: '取消',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    Object? failure;
    try {
      await widget.onRemoveHost(entry.host.hostId);
    } on Object catch (error) {
      failure = error;
    }
    if (!mounted) return;
    await _load();
    if (failure != null && mounted) {
      setState(() => _error = '移除主机失败：$failure');
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    if (_loading && snapshot == null) {
      return const StudyPage(child: TvLoading(message: '正在读取主机列表…'));
    }
    return StudyPage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          const SizedBox(height: 14),
          Expanded(
            child: snapshot == null || snapshot.entries.isEmpty
                ? _empty()
                : ListView.separated(
                    itemCount: snapshot.entries.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final entry = snapshot.entries[index];
                      final active = entry.host.hostId == snapshot.activeHostId;
                      return _HostRow(
                        key: ValueKey<String>(entry.host.hostId),
                        entry: entry,
                        active: active,
                        online: widget.isOnline(entry.host.hostId),
                        selected: entry.host.hostId == _selectedHostId,
                        nowMs: (widget.nowMs ?? systemNowMs)(),
                        onSelect: () {
                          if (_selectedHostId == entry.host.hostId) return;
                          setState(() => _selectedHostId = entry.host.hostId);
                        },
                        onActivate: () => unawaited(_switchTo(entry)),
                      );
                    },
                  ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            TvNotice(kind: TvNoticeKind.error, message: _error!),
          ],
          const SizedBox(height: 14),
          _actions(snapshot),
        ],
      ),
    );
  }

  Widget _header() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('切换主机', style: TvText.heading),
              const SizedBox(height: 4),
              Text(
                '评分和缓存批次按主机分开保存；同一时间只有一台主机在电视上生效。',
                style: TvText.bodySoft.copyWith(fontSize: 20),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        if (_busy) ...[
          const SizedBox(width: 16),
          const SizedBox.square(
            dimension: 28,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: TvColors.primary,
            ),
          ),
        ],
      ],
    );
  }

  Widget _empty() {
    return Center(
      child: Text(
        '还没有配对的主机。\n点「添加主机」，用 6 位码配对手机或电脑。',
        textAlign: TextAlign.center,
        style: TvText.bodySoft.copyWith(fontSize: 24),
      ),
    );
  }

  Widget _actions(HostSwitchSnapshot? snapshot) {
    final selected = _selectedEntry;
    final hasHosts = snapshot != null && snapshot.entries.isNotEmpty;
    return Wrap(
      spacing: 12,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        StudyButton(
          label: '添加主机',
          icon: Icons.add_rounded,
          compact: true,
          primary: true,
          autofocus: !hasHosts,
          onPressed: _busy ? null : _addHost,
        ),
        StudyButton(
          label: '为当前主机重新配对',
          icon: Icons.settings_outlined,
          compact: true,
          onPressed: _busy || !hasHosts ? null : _repairCurrent,
        ),
        StudyButton(
          label: '移除选中主机',
          icon: Icons.delete_outline,
          compact: true,
          onPressed: _busy || selected == null ? null : () => _remove(selected),
        ),
        StudyButton(
          label: '返回',
          icon: Icons.arrow_back_rounded,
          compact: true,
          onPressed: _busy ? null : () => Navigator.of(context).maybePop(),
        ),
      ],
    );
  }
}

class _HostRow extends StatefulWidget {
  const _HostRow({
    super.key,
    required this.entry,
    required this.active,
    required this.online,
    required this.selected,
    required this.nowMs,
    required this.onSelect,
    required this.onActivate,
  });

  final HostSwitchEntry entry;
  final bool active;
  final bool online;
  final bool selected;
  final int nowMs;
  final VoidCallback onSelect;
  final VoidCallback onActivate;

  @override
  State<_HostRow> createState() => _HostRowState();
}

class _HostRowState extends State<_HostRow> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final host = widget.entry.host;
    final pending = widget.entry.pendingCount;
    return Semantics(
      button: true,
      selected: widget.selected,
      label:
          '${host.displayName}，${widget.online ? '在线' : '离线'}，待同步 $pending 条',
      child: Focus(
        autofocus: widget.active,
        onFocusChange: (value) {
          if (mounted) setState(() => _focused = value);
          if (value) widget.onSelect();
        },
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent && isTvActivateKey(event.logicalKey)) {
            widget.onActivate();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onActivate,
          child: AnimatedScale(
            scale: _focused ? 1.01 : 1.0,
            duration: const Duration(milliseconds: 120),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              decoration: BoxDecoration(
                color: widget.active ? TvColors.surfaceAlt : TvColors.surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: _focused
                      ? TvColors.focus
                      : widget.selected
                      ? TvColors.primaryDeep
                      : TvColors.backgroundDeep,
                  width: _focused ? 5 : 2,
                ),
                boxShadow: _focused
                    ? const [BoxShadow(color: TvColors.focus, spreadRadius: 2)]
                    : const [],
              ),
              child: Row(
                children: [
                  Icon(
                    widget.online ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                    size: 30,
                    color: widget.online ? TvColors.green : TvColors.inkFaint,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                host.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 28,
                                  fontWeight: FontWeight.w800,
                                  color: TvColors.ink,
                                ),
                              ),
                            ),
                            if (widget.active) ...[
                              const SizedBox(width: 12),
                              const _Badge(
                                text: '当前主机',
                                background: TvColors.greenSoft,
                                foreground: TvColors.green,
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${formatHostLastUsed(host, active: widget.active, nowMs: widget.nowMs)}'
                          ' · 待同步 $pending 条',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 18,
                            color: TvColors.inkSoft,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  if (host.needsRepair)
                    const TvStatusPill(text: '需要重新配对', online: false)
                  else
                    TvStatusPill(
                      text: widget.online ? '在线' : '离线',
                      online: widget.online,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({
    required this.text,
    required this.background,
    required this.foreground,
  });

  final String text;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: foreground,
        ),
      ),
    );
  }
}

/// 主机列表里的“上次使用”文案。
String formatHostLastUsed(
  TvConfig host, {
  required bool active,
  required int nowMs,
}) {
  if (active) return '当前使用';
  final usedAt = host.lastUsedAtMs ?? host.pairedAtMs;
  if (usedAt <= 0) return '还没用过';
  final diff = nowMs - usedAt;
  if (diff < 0 || diff < 60 * 1000) return '刚刚用过';
  if (diff < 60 * 60 * 1000) return '${diff ~/ (60 * 1000)} 分钟前';
  if (diff < 24 * 60 * 60 * 1000) {
    return '${diff ~/ (60 * 60 * 1000)} 小时前';
  }
  return '${diff ~/ (24 * 60 * 60 * 1000)} 天前';
}
