import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/core_client.dart';
import '../../models/models.dart';
import '../../services/illustration_service.dart';
import '../../services/platform_service.dart';
import '../../state/app_state.dart';
import '../../theme/theme.dart';
import '../../widgets/card_visual.dart';
import '../../widgets/common.dart';
import '../../widgets/layout.dart';
import '../../widgets/profile_editor.dart';
import '../garden_screen.dart';
import '../replication_panel.dart';
import '../study_records_screen.dart';

enum ParentSection {
  overview,
  groups,
  settings,
  illustration,
  tv,
  replication,
  backup,
  about,
}

String parentSectionLabel(ParentSection section) {
  return switch (section) {
    ParentSection.overview => '概览',
    ParentSection.groups => '分组',
    ParentSection.settings => '学习设置',
    ParentSection.illustration => '生成配图',
    ParentSection.tv => '电视共享',
    ParentSection.replication => '多设备同步',
    ParentSection.backup => '备份与恢复',
    ParentSection.about => '关于',
  };
}

String _parentSectionSubtitle(ParentSection section) {
  return switch (section) {
    ParentSection.overview => '今天的情况、最近添加和需要照顾的内容',
    ParentSection.groups => '新建、重命名、归档或删除学习分组',
    ParentSection.settings => '卡片方向、每日数量和发音等学习设置',
    ParentSection.illustration => '配置生成配图的服务商、模型和 API Key',
    ParentSection.tv => '把这台设备的一个分组共享给电视复习',
    ParentSection.replication => '通过家庭局域网同步词库',
    ParentSection.backup => '导出完整备份、数据库快照和危险操作',
    ParentSection.about => '版本、数据目录和隐私说明',
  };
}

IconData _parentSectionIcon(ParentSection section) {
  return switch (section) {
    ParentSection.overview => Icons.dashboard_outlined,
    ParentSection.groups => Icons.folder_outlined,
    ParentSection.settings => Icons.tune_rounded,
    ParentSection.illustration => Icons.auto_awesome_outlined,
    ParentSection.tv => Icons.tv_outlined,
    ParentSection.replication => Icons.sync_outlined,
    ParentSection.backup => Icons.backup_outlined,
    ParentSection.about => Icons.help_outline_rounded,
  };
}

IconData _parentSectionSelectedIcon(ParentSection section) {
  return switch (section) {
    ParentSection.overview => Icons.dashboard_rounded,
    ParentSection.groups => Icons.folder_rounded,
    ParentSection.settings => Icons.tune_rounded,
    ParentSection.illustration => Icons.auto_awesome_rounded,
    ParentSection.tv => Icons.tv_rounded,
    ParentSection.replication => Icons.sync_rounded,
    ParentSection.backup => Icons.backup_rounded,
    ParentSection.about => Icons.help_rounded,
  };
}

/// One action row shared by the desktop dialogs and the phone bottom panels.
/// On a phone the actions stack and each one is a full-width 48 dp target; a
/// dangerous confirm is separated by a divider. Desktop keeps a right-aligned
/// row so the existing dialogs stay familiar.
Widget _panelActions(
  BuildContext context, {
  Widget? secondary,
  required Widget primary,
  bool danger = false,
}) {
  if (context.isCompact) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (danger) const Divider(height: 24),
        if (secondary != null) ...[
          SizedBox(height: sproutMinTouch, child: secondary),
          const SizedBox(height: 10),
        ],
        SizedBox(height: sproutMinTouch, child: primary),
      ],
    );
  }
  return Row(
    mainAxisAlignment: MainAxisAlignment.end,
    children: [
      if (secondary != null) ...[secondary, const SizedBox(width: 8)],
      primary,
    ],
  );
}

class ParentScreen extends StatefulWidget {
  const ParentScreen({super.key, this.initialSection = ParentSection.overview});

  final ParentSection initialSection;

  @override
  State<ParentScreen> createState() => _ParentScreenState();
}

class _ParentScreenState extends State<ParentScreen> {
  late ParentSection _section = widget.initialSection;
  ParentOverview? _overview;
  List<GroupSummary> _groups = const [];
  List<BackupSnapshot> _snapshots = const [];
  bool _loading = true;
  String? _error;

  AppState get _state => AppScope.of(context);
  CoreClient get _client => _state.client;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
  }

  /// Bumped whenever the shared parent data reloads, so a section page pushed
  /// on a phone rebuilds even while the section list below it is offstage.
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);

  @override
  void dispose() {
    _revision.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final profile = _state.profile;
    if (profile == null) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    _revision.value++;
    try {
      final overview = _client.parentOverview(profile.id);
      final groups = _client.listGroups(profile.id, includeArchived: true);
      final snapshots = _client.listSnapshots();
      if (!mounted) {
        return;
      }
      setState(() {
        _overview = overview;
        _groups = groups;
        _snapshots = snapshots;
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    } finally {
      if (mounted) {
        _revision.value++;
      }
    }
  }

  Future<void> _openContent() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const GardenScreen(manage: true)));
    await _reload();
  }

  /// Desktop swaps the panel inside the rail layout. Phone pushes a full-screen
  /// section page and keeps the list underneath, so the system back gesture
  /// returns to the seven-section list (plan 4.4).
  void _openSection(ParentSection section) {
    if (context.isCompact) {
      setState(() => _section = section);
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => _ParentSectionPage(host: this, section: section),
            ),
          )
          .then((_) {
            if (mounted) {
              _reload();
            }
          });
      return;
    }
    setState(() => _section = section);
    if (section == ParentSection.overview || section == ParentSection.backup) {
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = _state.profile;
    if (profile == null) {
      return const Scaffold(body: Center(child: Text('请先选择一个档案')));
    }
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const Text('家长区'),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                profile.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  color: SproutColors.inkSoft,
                ),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            tooltip: '内容管理',
            onPressed: _openContent,
            icon: const Icon(Icons.grid_view_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: context.isCompact ? _compactSectionList() : _railLayout(),
      ),
    );
  }

  Widget _railLayout() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NavigationRail(
          selectedIndex: _section.index,
          labelType: NavigationRailLabelType.all,
          onDestinationSelected: (index) =>
              _openSection(ParentSection.values[index]),
          destinations: [
            for (final section in ParentSection.values)
              NavigationRailDestination(
                icon: Icon(_parentSectionIcon(section)),
                selectedIcon: Icon(_parentSectionSelectedIcon(section)),
                label: Text(parentSectionLabel(section)),
              ),
          ],
        ),
        const VerticalDivider(width: 1),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(32, 22, 32, 40),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 900),
                      child: _sectionBody(_section),
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _compactSectionList() {
    // A single scroll view keeps every section mounted, so
    // the screen-reader order is stable and nothing is hidden behind a lazy
    // builder (plan 4.4).
    return SproutPageBody(
      child: Column(
        key: const ValueKey('parent-section-list'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final section in ParentSection.values)
            Padding(
              padding: EdgeInsets.only(bottom: context.cardGap),
              child: Material(
                color: SproutColors.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: const BorderSide(color: SproutColors.border),
                ),
                child: ListTile(
                  key: ValueKey<String>('parent-section-${section.name}'),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  leading: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: SproutColors.leafWash,
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Icon(
                      _parentSectionIcon(section),
                      color: SproutColors.leafDark,
                    ),
                  ),
                  title: Text(
                    parentSectionLabel(section),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  subtitle: Text(_parentSectionSubtitle(section)),
                  trailing: const Icon(
                    Icons.chevron_right_rounded,
                    color: SproutColors.inkSoft,
                  ),
                  onTap: () => _openSection(section),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _sectionBody(ParentSection section) {
    if (_error != null) {
      return SoftCard(
        child: Text(
          _error!,
          style: const TextStyle(color: SproutColors.danger),
        ),
      );
    }
    return switch (section) {
      ParentSection.overview => _OverviewPanel(
        overview: _overview,
        onGroups: () => _openSection(ParentSection.groups),
        onSettings: () => _openSection(ParentSection.settings),
        onBackup: () => _openSection(ParentSection.backup),
        onContent: _openContent,
        onCare: _openContent,
      ),
      ParentSection.groups => _GroupsPanel(groups: _groups, onChanged: _reload),
      ParentSection.settings => _SettingsPanel(
        profile: _state.profile!,
        onSaved: _reload,
      ),
      ParentSection.illustration => _IllustrationPanel(client: _client),
      ParentSection.tv => _TvPanel(profile: _state.profile!, groups: _groups),
      ParentSection.replication => const ReplicationPanel(),
      ParentSection.backup => _BackupPanel(
        snapshots: _snapshots,
        onSnapshotsChanged: _reload,
      ),
      ParentSection.about => const _AboutPanel(),
    };
  }
}

/// Phone-only full-screen section page. It listens to the parent host's
/// revision notifier so a reload on the list page also refreshes this page.
class _ParentSectionPage extends StatelessWidget {
  const _ParentSectionPage({required this.host, required this.section});

  final _ParentScreenState host;
  final ParentSection section;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(parentSectionLabel(section))),
      body: SafeArea(
        child: ValueListenableBuilder<int>(
          valueListenable: host._revision,
          builder: (context, revision, _) {
            if (host._loading) {
              return const Center(child: CircularProgressIndicator());
            }
            return SproutPageBody(child: host._sectionBody(section));
          },
        ),
      ),
    );
  }
}

class _OverviewPanel extends StatelessWidget {
  const _OverviewPanel({
    required this.overview,
    required this.onGroups,
    required this.onSettings,
    required this.onBackup,
    required this.onContent,
    required this.onCare,
  });

  final ParentOverview? overview;
  final VoidCallback onGroups;
  final VoidCallback onSettings;
  final VoidCallback onBackup;
  final VoidCallback onContent;
  final VoidCallback onCare;

  @override
  Widget build(BuildContext context) {
    final data = overview;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 18,
          children: [
            Text('今天的情况', style: Theme.of(context).textTheme.headlineMedium),
            TextButton.icon(
              onPressed: () => openStudyRecords(context),
              icon: const Icon(Icons.bar_chart_rounded),
              label: const Text('学习记录'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (data != null)
          Wrap(
            spacing: 14,
            runSpacing: 14,
            children: [
              _MetricCard(
                label: '条目',
                value: '${data.totalCount}',
                emoji: '🌱',
              ),
              _MetricCard(
                label: '现在到期',
                value: '${data.dueCount}',
                emoji: '🌼',
              ),
              _MetricCard(
                label: '待学',
                value: '${data.pendingCount}',
                emoji: '🌰',
              ),
              _MetricCard(
                label: '本周新增',
                value: '${data.addedThisWeek}',
                emoji: '🌿',
              ),
              _MetricCard(
                label: '需要照顾',
                value: '${data.needsCareCount}',
                emoji: '💛',
              ),
            ],
          ),
        if (data != null &&
            data.backlogCount >
                3 *
                    (AppScope.of(context).profile?.settings.sessionChunk ??
                        12)) ...[
          const SizedBox(height: 14),
          _InfoBanner(
            icon: Icons.schedule_rounded,
            text:
                '积压 ${data.backlogCount} 个，建议分 ${data.suggestedDays} 天消化。不着急，每次只和一小批见面。',
          ),
        ],
        const SizedBox(height: 24),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            FilledButton.tonalIcon(
              onPressed: onContent,
              icon: const Icon(Icons.grid_view_rounded),
              label: const Text('内容管理'),
            ),
            FilledButton.tonalIcon(
              onPressed: onGroups,
              icon: const Icon(Icons.folder_outlined),
              label: const Text('分组'),
            ),
            FilledButton.tonalIcon(
              onPressed: onSettings,
              icon: const Icon(Icons.tune_rounded),
              label: const Text('学习设置'),
            ),
            FilledButton.tonalIcon(
              onPressed: onBackup,
              icon: const Icon(Icons.backup_outlined),
              label: const Text('备份与恢复'),
            ),
          ],
        ),
        const SizedBox(height: 30),
        Row(
          children: [
            Text('最近添加', style: Theme.of(context).textTheme.titleLarge),
            const Spacer(),
            TextButton(onPressed: onContent, child: const Text('全部内容')),
          ],
        ),
        const SizedBox(height: 10),
        if (data == null || data.recent.isEmpty)
          const Text('还没有内容。')
        else
          ...data.recent.map((card) => _RecentRow(card: card)),
        const SizedBox(height: 26),
        if (context.isCompact)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('需要照顾', style: Theme.of(context).textTheme.titleLarge),
              Text(
                '（只在这里显示，不打扰学习者）',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: onCare,
                  child: const Text('打开内容管理'),
                ),
              ),
            ],
          )
        else
          Row(
            children: [
              Text('需要照顾', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(width: 8),
              Text(
                '（只在这里显示，不打扰学习者）',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const Spacer(),
              TextButton(onPressed: onCare, child: const Text('打开内容管理')),
            ],
          ),
        const SizedBox(height: 10),
        if (data == null || data.needsCare.isEmpty)
          const Text('暂时没有需要特别照顾的内容。')
        else
          ...data.needsCare.map((card) => _CareRow(card: card)),
      ],
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.label,
    required this.value,
    required this.emoji,
  });

  final String label;
  final String value;
  final String emoji;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 160,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: SproutColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: SproutColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(emoji, style: const TextStyle(fontSize: 22)),
          const SizedBox(height: 8),
          Text(
            value,
            style: const TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w700,
              color: SproutColors.ink,
            ),
          ),
          Text(
            label,
            style: const TextStyle(color: SproutColors.inkSoft, fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class _InfoBanner extends StatelessWidget {
  const _InfoBanner({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF4DC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFF0DDB2)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 19, color: const Color(0xFF9A7628)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text, style: const TextStyle(color: Color(0xFF6E5520))),
          ),
        ],
      ),
    );
  }
}

class _RecentRow extends StatelessWidget {
  const _RecentRow({required this.card});

  final WordCard card;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          CardVisual(card: card, size: 42, radius: 12),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  card.term,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
                if (card.meaningZh.isNotEmpty)
                  Text(
                    card.meaningZh,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
              ],
            ),
          ),
          StageBadge(stage: card.stage, paused: card.paused),
        ],
      ),
    );
  }
}

class _CareRow extends StatelessWidget {
  const _CareRow({required this.card});

  final WordCard card;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBF0),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFF0E3C4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CardVisual(card: card, size: 46, radius: 12),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '「${card.term}」已经忘了 ${card.state.lapses} 次。'
              '要不要换一张更清楚的图片、缩短释义，或先暂停它？',
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ),
        ],
      ),
    );
  }
}

class _GroupsPanel extends StatefulWidget {
  const _GroupsPanel({required this.groups, required this.onChanged});

  final List<GroupSummary> groups;
  final Future<void> Function() onChanged;

  @override
  State<_GroupsPanel> createState() => _GroupsPanelState();
}

class _GroupsPanelState extends State<_GroupsPanel> {
  bool _busy = false;

  AppState get _state => AppScope.of(context);

  Future<void> _create() async {
    final name = await _promptName('新建分组', '英语单词');
    if (name == null) {
      return;
    }
    await _run(() async {
      await _state.createGroup(name);
    }, '已创建分组');
  }

  Future<void> _rename(Group group) async {
    final name = await _promptName('重命名分组', group.name);
    if (name == null || name == group.name) {
      return;
    }
    await _run(() async {
      _state.client.renameGroup(group.profileId, group.id, name);
    }, '已重命名');
  }

  Future<String?> _promptName(String title, String initial) async {
    final controller = TextEditingController(text: initial);
    final result = await showSproutPanel<String>(
      context: context,
      title: title,
      builder: (panelContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            contextMenuBuilder: sproutTextSelectionMenu,
            controller: controller,
            autofocus: true,
            maxLength: 40,
            decoration: const InputDecoration(
              labelText: '分组名称',
              counterText: '',
            ),
          ),
          const SizedBox(height: 8),
          _panelActions(
            panelContext,
            secondary: TextButton(
              onPressed: () => Navigator.of(panelContext).pop(),
              child: const Text('取消'),
            ),
            primary: FilledButton(
              onPressed: () {
                final value = controller.text.trim();
                if (value.isNotEmpty) {
                  Navigator.of(panelContext).pop(value);
                }
              },
              child: const Text('保存'),
            ),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> _run(Future<void> Function() action, String message) async {
    setState(() => _busy = true);
    try {
      await action();
      await _state.refreshAll();
      await widget.onChanged();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _confirm({
    required String title,
    required String body,
    required String confirm,
    required Future<void> Function() action,
    bool danger = false,
  }) async {
    final ok = await showSproutPanel<bool>(
      context: context,
      title: title,
      builder: (panelContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(body),
          const SizedBox(height: 8),
          _panelActions(
            panelContext,
            danger: danger,
            secondary: TextButton(
              onPressed: () => Navigator.of(panelContext).pop(false),
              child: const Text('取消'),
            ),
            primary: FilledButton(
              style: danger
                  ? FilledButton.styleFrom(backgroundColor: SproutColors.danger)
                  : null,
              onPressed: () => Navigator.of(panelContext).pop(true),
              child: Text(confirm),
            ),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _run(action, '完成');
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.groups.where((g) => !g.group.isArchived).toList();
    final archived = widget.groups.where((g) => g.group.isArchived).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('学习分组', style: Theme.of(context).textTheme.headlineMedium),
            const Spacer(),
            FilledButton.icon(
              onPressed: _busy ? null : _create,
              icon: const Icon(Icons.add_rounded),
              label: const Text('新建分组'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'v1 只开放“英语单词”分组。一个分组只能有一种学习类型。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 18),
        ...active.map((summary) => _groupTile(summary, archived: false)),
        if (archived.isNotEmpty) ...[
          const SizedBox(height: 24),
          Text('已归档', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 10),
          ...archived.map((summary) => _groupTile(summary, archived: true)),
        ],
      ],
    );
  }

  Widget _groupTile(GroupSummary summary, {required bool archived}) {
    final profile = _state.profile!;
    final isCurrent = _state.group?.id == summary.group.id;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: SproutColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isCurrent ? SproutColors.leaf : SproutColors.border,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: SproutColors.leafWash,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.folder_outlined,
              color: SproutColors.leafDark,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        summary.group.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    if (isCurrent) ...[
                      const SizedBox(width: 8),
                      const Chip(
                        label: Text('当前'),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ],
                ),
                Text(
                  '${summary.cardCount} 个条目 · ${summary.dueCount} 个到期',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          ),
          if (!archived)
            TextButton(
              onPressed: _busy
                  ? null
                  : () async {
                      await _state.switchGroup(summary.group);
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('切换到「${summary.group.name}」')),
                        );
                      }
                    },
              child: Text(isCurrent ? '使用中' : '切换'),
            ),
          PopupMenuButton<String>(
            enabled: !_busy,
            onSelected: (value) async {
              switch (value) {
                case 'rename':
                  await _rename(summary.group);
                  break;
                case 'archive':
                  await _confirm(
                    title: '归档分组？',
                    body: '分组里的卡片和进度会保留，但不再出现在复习队列里。',
                    confirm: '归档',
                    action: () async {
                      _state.client.archiveGroup(profile.id, summary.group.id);
                    },
                  );
                  break;
                case 'restore':
                  await _run(() async {
                    _state.client.restoreGroup(profile.id, summary.group.id);
                  }, '已恢复分组');
                  break;
                case 'delete':
                  await _confirm(
                    title: '永久删除分组？',
                    body: '会删除分组里的所有卡片、学习状态和评分历史，无法撤销。',
                    confirm: '永久删除',
                    danger: true,
                    action: () async {
                      _state.client.deleteGroup(profile.id, summary.group.id);
                    },
                  );
                  break;
              }
            },
            itemBuilder: (context) => [
              if (!archived)
                const PopupMenuItem(value: 'rename', child: Text('重命名')),
              if (!archived)
                const PopupMenuItem(value: 'archive', child: Text('归档')),
              if (archived) ...[
                const PopupMenuItem(value: 'restore', child: Text('恢复')),
                const PopupMenuItem(value: 'delete', child: Text('永久删除')),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _SettingsPanel extends StatefulWidget {
  const _SettingsPanel({required this.profile, required this.onSaved});

  final Profile profile;
  final Future<void> Function() onSaved;

  @override
  State<_SettingsPanel> createState() => _SettingsPanelState();
}

class _SettingsPanelState extends State<_SettingsPanel> {
  late ProfileSettings _settings = widget.profile.settings;
  bool _saving = false;
  String? _error;

  @override
  void didUpdateWidget(covariant _SettingsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile != widget.profile) {
      _settings = widget.profile.settings;
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await AppScope.of(context).saveSettings(_settings);
      await widget.onSaved();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('学习设置已保存')));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _editProfile() async {
    final profile = widget.profile;
    final draft = await showSproutPanel<ProfileDraft>(
      context: context,
      title: '档案资料',
      builder: (panelContext) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: ProfileEditor(
          initial: ProfileDraft(
            name: profile.name,
            avatar: profile.avatar,
            mode: profile.mode,
          ),
          submitLabel: '保存',
          showCancel: true,
          onSubmit: (draft) async {
            await AppScope.of(panelContext).updateProfileDetails(
              name: draft.name,
              avatar: draft.avatar,
              mode: draft.mode,
            );
            if (panelContext.mounted) {
              Navigator.of(panelContext).pop(draft);
            }
          },
        ),
      ),
    );
    if (draft != null) {
      await widget.onSaved();
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.profile.isChild;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('学习设置', style: Theme.of(context).textTheme.headlineMedium),
            const Spacer(),
            OutlinedButton.icon(
              onPressed: _editProfile,
              icon: const Icon(Icons.person_outline_rounded, size: 18),
              label: const Text('档案资料'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '这些设置只影响当前档案：${widget.profile.name}。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 24),
        _settingBlock(
          title: '卡片方向',
          subtitle: '儿童通常看图说词；成人通常看词回忆含义。也可以随时切换。',
          child: SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'image_to_word', label: Text('看图说词')),
              ButtonSegment(value: 'word_to_meaning', label: Text('看词回忆含义')),
            ],
            selected: {_settings.direction},
            onSelectionChanged: (value) => setState(
              () => _settings = _settings.copyWith(direction: value.first),
            ),
          ),
        ),
        _settingBlock(
          title: '每日新条目：${_settings.newPerDay} 个',
          subtitle: '一次加很多也没关系，系统每天只介绍一小批。',
          child: Slider(
            value: _settings.newPerDay.toDouble(),
            min: 0,
            max: 10,
            divisions: 10,
            label: '${_settings.newPerDay}',
            onChanged: (value) => setState(
              () => _settings = _settings.copyWith(newPerDay: value.round()),
            ),
          ),
        ),
        _settingBlock(
          title: '每批条目：${_settings.sessionChunk} 张',
          subtitle: '复习按批次结束，中途可以随时休息。',
          child: Slider(
            value: _settings.sessionChunk.toDouble(),
            min: 4,
            max: 20,
            divisions: 16,
            label: '${_settings.sessionChunk}',
            onChanged: (value) => setState(
              () => _settings = _settings.copyWith(sessionChunk: value.round()),
            ),
          ),
        ),
        _settingBlock(
          title: '最长复习间隔：${_settings.maxIntervalDays} 天',
          subtitle: '7–3650 天。防止“太久不复习”，开花后的卡仍按这个上限复习。',
          child: Slider(
            value: _settings.maxIntervalDays.toDouble().clamp(7, 3650),
            min: 7,
            max: 3650,
            label: '${_settings.maxIntervalDays} 天',
            onChanged: (value) => setState(
              () => _settings = _settings.copyWith(
                maxIntervalDays: value.round().clamp(7, 3650),
              ),
            ),
          ),
        ),
        _switchTile(
          title: '自动播放答案发音',
          subtitle: '翻到答案面时自动播放一次。',
          value: _settings.autoPlayAudio,
          onChanged: (value) => setState(
            () => _settings = _settings.copyWith(autoPlayAudio: value),
          ),
        ),
        _switchTile(
          title: '更多评分',
          subtitle: child ? '开启后儿童模式也有四档评分；默认只有“再想想/记住了”。' : '成人模式固定四档评分。',
          value: child ? _settings.extraGrades : true,
          onChanged: child
              ? (value) => setState(
                  () => _settings = _settings.copyWith(extraGrades: value),
                )
              : null,
        ),
        _switchTile(
          title: '系统朗读',
          subtitle: '没有录音时使用本机离线 voice；没有可用语音时保持安静。',
          value: _settings.systemTts,
          onChanged: (value) =>
              setState(() => _settings = _settings.copyWith(systemTts: value)),
        ),
        _switchTile(
          title: '减少动画',
          subtitle: '关闭翻卡和生长动效，适合低刺激环境。',
          value: _settings.reduceMotion,
          onChanged: (value) => setState(
            () => _settings = _settings.copyWith(reduceMotion: value),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: const TextStyle(color: SproutColors.danger)),
        ],
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: _saving ? null : _save,
          icon: const Icon(Icons.check_rounded),
          label: const Text('保存设置'),
        ),
      ],
    );
  }

  Widget _settingBlock({
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: SproutColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SproutColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 3),
          Text(subtitle, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }

  Widget _switchTile({
    required String title,
    required String subtitle,
    required bool value,
    ValueChanged<bool>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: SproutColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: SproutColors.border),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(title, style: Theme.of(context).textTheme.titleMedium),
            subtitle: Text(subtitle),
            value: value,
            onChanged: onChanged,
          ),
        ),
      ),
    );
  }
}

class _IllustrationPanel extends StatefulWidget {
  const _IllustrationPanel({required this.client});

  final CoreClient client;

  @override
  State<_IllustrationPanel> createState() => _IllustrationPanelState();
}

class _IllustrationPanelState extends State<_IllustrationPanel> {
  final PlatformSecretStore _secrets = PlatformSecretStore();
  final TextEditingController _model = TextEditingController();
  final TextEditingController _customEndpoint = TextEditingController();
  final TextEditingController _key = TextEditingController();
  final Map<String, String> _modelDrafts = {};

  bool _loading = true;
  bool _savingKey = false;
  bool _savingSettings = false;
  bool _hasKey = false;
  String _maskedKey = '';
  String _customEndpointDraft = '';
  String _savedProviderId = IllustrationProvider.openai.id;
  IllustrationProvider _provider = IllustrationProvider.openai;
  String? _error;
  String? _notice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _model.dispose();
    _customEndpoint.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final config = widget.client.illustrationConfig();
      final provider =
          IllustrationProvider.tryById(config.provider) ??
          IllustrationProvider.openai;
      String? key;
      String? keyError;
      try {
        key = await _secrets.read(provider.keyAccount);
      } catch (error) {
        keyError = '$error';
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _provider = provider;
        _savedProviderId = provider.id;
        _model.text = config.model;
        _customEndpoint.text = config.baseUrl;
        _customEndpointDraft = config.baseUrl;
        _hasKey = key != null && key.trim().isNotEmpty;
        _maskedKey = _hasKey ? _mask(key!) : '';
        _loading = false;
        _error = keyError == null ? null : '无法读取 API Key（$keyError）';
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    }
  }

  Future<void> _loadKey(IllustrationProvider provider) async {
    String? key;
    String? keyError;
    try {
      key = await _secrets.read(provider.keyAccount);
    } catch (error) {
      keyError = '$error';
    }
    if (!mounted || provider.id != _provider.id) {
      return;
    }
    setState(() {
      _hasKey = key != null && key.trim().isNotEmpty;
      _maskedKey = _hasKey ? _mask(key!) : '';
      _error = keyError == null ? null : '无法读取 API Key（$keyError）';
    });
  }

  void _selectProvider(IllustrationProvider provider) {
    if (provider.id == _provider.id) {
      return;
    }
    _modelDrafts[_provider.id] = _model.text.trim();
    if (_provider.acceptsCustomEndpoint) {
      _customEndpointDraft = _customEndpoint.text.trim();
    }
    final draft = _modelDrafts[provider.id];
    setState(() {
      _provider = provider;
      _model.text = (draft == null || draft.isEmpty)
          ? provider.defaultModel
          : draft;
      if (provider.acceptsCustomEndpoint) {
        _customEndpoint.text = _customEndpointDraft;
      } else {
        _customEndpoint.clear();
      }
      _key.clear();
      _hasKey = false;
      _maskedKey = '';
      _error = null;
      _notice = '已切换到 ${provider.label}，点「保存生图设置」后生效。';
    });
    unawaited(_loadKey(provider));
  }

  bool get _providerDirty => _provider.id != _savedProviderId;

  String get _keySubtitle {
    if (_providerDirty) {
      return '先保存服务商设置，再填写 ${_provider.label} 的 API Key。';
    }
    if (_hasKey) {
      return '本机已保存 ${_provider.label} 的密钥 $_maskedKey。留空不会修改。';
    }
    return '还没有保存 ${_provider.label} 的密钥。可以从服务商控制台复制后粘贴到这里。';
  }

  String _mask(String key) {
    final value = key.trim();
    if (value.length <= 4) {
      return '••••';
    }
    return '••••${value.substring(value.length - 4)}';
  }

  Future<void> _saveKey() async {
    final provider = _provider;
    if (_providerDirty) {
      setState(() => _error = '先保存服务商设置，再保存它的 API Key。');
      return;
    }
    final value = _key.text.trim();
    if (value.isEmpty) {
      setState(() => _error = '请输入 API Key 再保存');
      return;
    }
    setState(() {
      _savingKey = true;
      _error = null;
      _notice = null;
    });
    try {
      final saved = await _secrets.save(provider.keyAccount, value);
      if (!mounted) {
        return;
      }
      if (!saved) {
        setState(() => _error = '未能保存 API Key，请重试。');
        return;
      }
      setState(() {
        if (provider.id == _provider.id) {
          _key.clear();
          _hasKey = true;
          _maskedKey = _mask(value);
        }
        _notice = '${provider.label} 的 API Key 已保存到 ${PlatformService.credentialStoreName}。';
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = '无法保存 API Key（$error）');
      }
    } finally {
      if (mounted) {
        setState(() => _savingKey = false);
      }
    }
  }

  Future<void> _deleteKey() async {
    final provider = _provider;
    final confirmed = await showSproutPanel<bool>(
      context: context,
      title: '删除本机的 API Key？',
      builder: (panelContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '只会删除 ${provider.label} 的密钥。删除后「生成配图」会暂停使用，'
            '直到你重新填写；已经保存的图片不受影响。',
          ),
          const SizedBox(height: 8),
          _panelActions(
            panelContext,
            secondary: TextButton(
              onPressed: () => Navigator.of(panelContext).pop(false),
              child: const Text('取消'),
            ),
            primary: FilledButton(
              onPressed: () => Navigator.of(panelContext).pop(true),
              child: const Text('删除'),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() {
      _savingKey = true;
      _error = null;
      _notice = null;
    });
    try {
      final deleted = await _secrets.delete(provider.keyAccount);
      if (!mounted) {
        return;
      }
      if (!deleted) {
        setState(() => _error = '未能删除 API Key，请重试。');
        return;
      }
      setState(() {
        if (provider.id == _provider.id) {
          _hasKey = false;
          _maskedKey = '';
        }
        _notice = '已从本机删除 ${provider.label} 的 API Key。';
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = '无法删除 API Key（$error）');
      }
    } finally {
      if (mounted) {
        setState(() => _savingKey = false);
      }
    }
  }

  Future<void> _saveSettings() async {
    final provider = _provider;
    final model = _model.text.trim();
    if (model.isEmpty) {
      setState(() => _error = '请输入生图模型名称');
      return;
    }
    var baseUrl = '';
    if (provider.acceptsCustomEndpoint) {
      baseUrl = _customEndpoint.text.trim();
      final uri = Uri.tryParse(baseUrl);
      if (baseUrl.isEmpty ||
          uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty) {
        setState(() => _error = '请填写完整的 https:// 接口地址');
        return;
      }
    }
    setState(() {
      _savingSettings = true;
      _error = null;
      _notice = null;
    });
    try {
      final config = widget.client.configureIllustration(
        provider: provider.id,
        model: model,
        baseUrl: baseUrl,
      );
      if (!mounted) {
        return;
      }
      final saved = IllustrationProvider.tryById(config.provider) ?? provider;
      setState(() {
        _provider = saved;
        _savedProviderId = saved.id;
        _model.text = config.model;
        _modelDrafts[saved.id] = config.model;
        if (saved.acceptsCustomEndpoint) {
          _customEndpoint.text = config.baseUrl;
          _customEndpointDraft = config.baseUrl;
        } else {
          _customEndpoint.clear();
          _customEndpointDraft = '';
        }
        _notice = '${saved.label} 的生图设置已保存。';
      });
    } on CoreException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _savingSettings = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(40),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('生成配图', style: Theme.of(context).textTheme.headlineMedium),
        const SizedBox(height: 8),
        Text(
          '新建或编辑卡片时，图片区可以用「生成配图」得到一张插图。'
          '生成时需要联网。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 18),
        SoftCard(
          color: SproutColors.leafWash,
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.lock_outline_rounded,
                color: SproutColors.leafDark,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '${PlatformService.illustrationKeyPrivacy}'
                  '各服务商的 API Key 分开保存。生成时用 API Key 验证身份。'
                  '发送的卡片内容包括英语单词、当前中文释义和你填写的画面描述。',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _card(
          title: '服务商与模型',
          subtitle: '选择与你的 API Key 对应的服务商。切换后点「保存生图设置」才会生效。',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DropdownButtonFormField<String>(
                // FormField keeps its initial value, so rebuild it when the
                // provider changes programmatically (load or switch).
                key: ValueKey(_provider.id),
                initialValue: _provider.id,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '服务商'),
                items: [
                  for (final provider in IllustrationProvider.values)
                    DropdownMenuItem(
                      value: provider.id,
                      child: Text(provider.label),
                    ),
                ],
                onChanged: (_savingKey || _savingSettings)
                    ? null
                    : (value) {
                        final selected = IllustrationProvider.tryById(
                          value ?? '',
                        );
                        if (selected != null) {
                          _selectProvider(selected);
                        }
                      },
              ),
              const SizedBox(height: 8),
              Text(
                _provider.description,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              if (_provider.acceptsCustomEndpoint) ...[
                const SizedBox(height: 10),
                TextField(
                  contextMenuBuilder: sproutTextSelectionMenu,
                  controller: _customEndpoint,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    labelText: '接口地址',
                    hintText: 'https://example.com/v1/images/generations',
                    helperText: '地址会随数据库和备份保存，请勿把密钥写进 URL。',
                  ),
                ),
              ],
              const SizedBox(height: 10),
              TextField(
                contextMenuBuilder: sproutTextSelectionMenu,
                controller: _model,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: '模型名称',
                  hintText: _provider.acceptsCustomEndpoint
                      ? '服务商的模型名'
                      : _provider.defaultModel,
                ),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: _savingSettings ? null : _saveSettings,
                icon: const Icon(Icons.check_rounded, size: 18),
                label: const Text('保存生图设置'),
              ),
            ],
          ),
        ),
        _card(
          title: 'API Key',
          subtitle: _keySubtitle,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                contextMenuBuilder: sproutTextSelectionMenu,
                controller: _key,
                enabled: !_providerDirty,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: _provider.keyLabel,
                  hintText: _provider.keyHint,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: (_savingKey || _providerDirty) ? null : _saveKey,
                    icon: const Icon(Icons.key_rounded, size: 18),
                    label: const Text('保存 API Key'),
                  ),
                  if (_hasKey)
                    TextButton(
                      onPressed: (_savingKey || _providerDirty)
                          ? null
                          : _deleteKey,
                      child: const Text('删除密钥'),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 10),
          Text(_error!, style: const TextStyle(color: SproutColors.danger)),
        ],
        if (_notice != null) ...[
          const SizedBox(height: 10),
          Text(_notice!, style: const TextStyle(color: SproutColors.leafDark)),
        ],
        const SizedBox(height: 16),
        Text(
          '关闭联网后，已经保存到卡片里的图片仍可正常显示和复习；完整备份也包含这些图片。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ],
    );
  }

  Widget _card({
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: SproutColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SproutColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 3),
          Text(subtitle, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

class _BackupPanel extends StatefulWidget {
  const _BackupPanel({
    required this.snapshots,
    required this.onSnapshotsChanged,
  });

  final List<BackupSnapshot> snapshots;
  final Future<void> Function() onSnapshotsChanged;

  @override
  State<_BackupPanel> createState() => _BackupPanelState();
}

class _BackupPanelState extends State<_BackupPanel> {
  bool _busy = false;
  String? _error;

  AppState get _state => AppScope.of(context);

  String _progress = '';

  Future<void> _run(Future<void> Function() action, {String? progress}) async {
    setState(() {
      _busy = true;
      _error = null;
      _progress = progress ?? '';
    });
    try {
      await action();
      await widget.onSnapshotsChanged();
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = '';
        });
      }
    }
  }

  Future<void> _createSnapshot() async {
    await _run(() async {
      final snapshot = await _state.client.createSnapshotInBackground();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已创建快照：${_fileName(snapshot.path)}')),
        );
      }
    }, progress: '正在创建数据库快照…');
  }

  Future<void> _export() async {
    final now = DateTime.now();
    final name = '词芽备份-${now.year}${_two(now.month)}${_two(now.day)}.zip';
    final path = await PlatformService.chooseExportPath(name);
    if (path == null) {
      return;
    }
    await _run(() async {
      final result = await _state.client.exportBackupInBackground(path);
      // Android writes into the app cache first, then streams the finished ZIP
      // into the SAF location the user picked.
      if (PlatformService.isAndroid) {
        final committed = await PlatformService.commitExport(path);
        if (!committed) {
          throw StateError('保存到所选位置失败，请重试');
        }
      }
      if (mounted) {
        await showSproutPanel<void>(
          context: context,
          title: '备份完成',
          builder: (panelContext) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '已保存 ${result.cardCount} 个条目、${result.mediaCount} 个媒体文件。\n\n'
                '备份包含孩子的昵称、图片和录音，请妥善保管。'
                '${PlatformService.isAndroid ? '请在文件管理器中查看所选位置。' : '\n\n$path'}',
              ),
              if (!PlatformService.isAndroid) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () {
                    Navigator.of(panelContext).pop();
                    PlatformService.openPath(File(path).parent.path);
                  },
                  child: const Text('打开所在文件夹'),
                ),
              ],
              const SizedBox(height: 8),
              _panelActions(
                panelContext,
                primary: FilledButton(
                  onPressed: () => Navigator.of(panelContext).pop(),
                  child: const Text('好'),
                ),
              ),
            ],
          ),
        );
      }
    }, progress: '正在导出完整备份…');
  }

  Future<void> _restoreZip() async {
    final path = await PlatformService.pickBackupFile();
    if (path == null) {
      return;
    }
    BackupPreflight preflight;
    try {
      preflight = await _state.client.preflightBackupInBackground(path);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
      return;
    }
    if (!mounted) {
      return;
    }
    final ok = await _confirmRestore(preflight, isZip: true);
    if (!ok) {
      return;
    }
    await _run(() async {
      final result = await _state.client.restoreBackupInBackground(path);
      if (mounted) {
        await showSproutPanel<void>(
          context: context,
          title: '恢复完成',
          builder: (panelContext) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '已恢复 ${result.profileCount} 个档案、${result.cardCount} 个条目。'
                '数据目录已切换。\n\n'
                '恢复后设备身份已重置，电视需要重新配对一次；'
                '两端之后各自独立，不会自动合并。',
              ),
              const SizedBox(height: 8),
              _panelActions(
                panelContext,
                primary: FilledButton(
                  onPressed: () => Navigator.of(panelContext).pop(),
                  child: const Text('好'),
                ),
              ),
            ],
          ),
        );
        await _state.bootstrap();
      }
    }, progress: '正在把备份恢复到本机…');
  }

  Future<void> _restoreSnapshot(BackupSnapshot snapshot) async {
    BackupPreflight preflight;
    try {
      preflight = await _state.client.preflightSnapshotInBackground(
        snapshot.path,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
      return;
    }
    if (!mounted) {
      return;
    }
    final ok = await _confirmRestore(preflight, isZip: false);
    if (!ok) {
      return;
    }
    await _run(() async {
      final result = await _state.client.restoreSnapshotInBackground(
        snapshot.path,
      );
      if (mounted) {
        await showSproutPanel<void>(
          context: context,
          title: '快照恢复完成',
          builder: (panelContext) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '已恢复 ${result.profileCount} 个档案、${result.cardCount} 个条目。'
                '媒体文件沿用当前数据目录。',
              ),
              const SizedBox(height: 8),
              _panelActions(
                panelContext,
                primary: FilledButton(
                  onPressed: () => Navigator.of(panelContext).pop(),
                  child: const Text('好'),
                ),
              ),
            ],
          ),
        );
        await _state.bootstrap();
      }
    }, progress: '正在恢复数据库快照…');
  }

  Future<bool> _confirmRestore(
    BackupPreflight preflight, {
    required bool isZip,
  }) async {
    final buffer = StringBuffer();
    buffer.writeln('将恢复：${preflight.profileNames.join('、')}');
    buffer.writeln('备份时间：${_formatTime(preflight.createdAt)}');
    buffer.writeln(
      '${preflight.profileCount} 个档案 · ${preflight.cardCount} 个条目 · ${preflight.mediaCount} 个媒体文件',
    );
    if (preflight.missingMedia.isNotEmpty) {
      buffer.writeln(
        '\n有 ${preflight.missingMedia.length} 个媒体文件缺失，相关卡片会暂时无法出题。',
      );
    }
    if (preflight.missingCards.isNotEmpty) {
      final shown = preflight.missingCards.take(5).join('、');
      final rest = preflight.missingCards.length > 5
          ? ' 等 ${preflight.missingCards.length} 张'
          : '';
      buffer.writeln('会暂时缺图或缺音：$shown$rest');
    }
    if (preflight.warnings.isNotEmpty) {
      buffer.writeln('\n${preflight.warnings.join('\n')}');
    }
    buffer.writeln('\n这会整体替换当前所有档案，不会与现有数据合并。'
        '原数据目录会保留，但请确认已经导出需要的数据。');
    if (!preflight.valid) {
      buffer.writeln('\n预检没有通过，无法恢复。');
    }
    final result = await showSproutPanel<bool>(
      context: context,
      title: isZip ? '从完整备份恢复？' : '从数据库快照恢复？',
      builder: (panelContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Text(buffer.toString()),
          ),
          const SizedBox(height: 8),
          _panelActions(
            panelContext,
            danger: true,
            secondary: TextButton(
              onPressed: () => Navigator.of(panelContext).pop(false),
              child: const Text('取消'),
            ),
            primary: FilledButton(
              style: preflight.valid
                  ? null
                  : FilledButton.styleFrom(
                      backgroundColor: SproutColors.danger,
                    ),
              onPressed: preflight.valid
                  ? () => Navigator.of(panelContext).pop(true)
                  : null,
              child: const Text('确认恢复'),
            ),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _deleteProfile() async {
    final profile = _state.profile;
    if (profile == null) {
      return;
    }
    final controller = TextEditingController();
    final confirmed = await showSproutPanel<bool>(
      context: context,
      title: '删除当前档案？',
      builder: (panelContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '会删除这个档案的所有分组、卡片、媒体和复习历史，无法撤销。'
                  '建议先导出完整备份。',
                ),
                const SizedBox(height: 14),
                TextField(
                  contextMenuBuilder: sproutTextSelectionMenu,
                  controller: controller,
                  decoration: InputDecoration(
                    labelText: '输入档案名以确认：${profile.name}',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          _panelActions(
            panelContext,
            danger: true,
            secondary: TextButton(
              onPressed: () => Navigator.of(panelContext).pop(false),
              child: const Text('取消'),
            ),
            primary: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: SproutColors.danger,
              ),
              onPressed: () {
                if (controller.text.trim() == profile.name) {
                  Navigator.of(panelContext).pop(true);
                }
              },
              child: const Text('永久删除'),
            ),
          ),
        ],
      ),
    );
    controller.dispose();
    if (confirmed != true) {
      return;
    }
    await _run(() async {
      await _state.deleteCurrentProfile(profile.name);
      if (mounted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    });
  }

  Future<void> _cleanupMedia() async {
    await _run(() async {
      final removed = _state.client.cleanupOrphanMedia();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              removed == 0 ? '没有需要清理的媒体文件。' : '已清理 $removed 个未使用的媒体文件。',
            ),
          ),
        );
      }
    }, progress: '正在检查未使用的媒体…');
  }

  Future<void> _wipeLocalData() async {
    final controller = TextEditingController();
    var canDelete = false;
    final confirmed = await showSproutPanel<bool>(
      context: context,
      title: '删除本机全部数据？',
      builder: (panelContext) => StatefulBuilder(
        builder: (context, setPanelState) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '会删除所有档案、卡片、媒体、数据库快照和本机备份，无法撤销。'
                    '导出的 ZIP 备份在你自己选择的位置，不受影响。',
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    contextMenuBuilder: sproutTextSelectionMenu,
                    controller: controller,
                    decoration: const InputDecoration(hintText: '输入“删除”以确认'),
                    onChanged: (value) =>
                        setPanelState(() => canDelete = value.trim() == '删除'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            _panelActions(
              panelContext,
              danger: true,
              secondary: TextButton(
                onPressed: () => Navigator.of(panelContext).pop(false),
                child: const Text('取消'),
              ),
              primary: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: SproutColors.danger,
                ),
                onPressed: canDelete
                    ? () => Navigator.of(panelContext).pop(true)
                    : null,
                child: const Text('永久删除'),
              ),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (confirmed != true) {
      return;
    }
    await _run(() async {
      await _state.wipeLocalData('删除');
      if (mounted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    }, progress: '正在删除本机全部数据…');
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('备份与恢复', style: Theme.of(context).textTheme.headlineMedium),
        const SizedBox(height: 8),
        Text(
          '应用会在每天第一次打开时自动保存数据库快照。完整备份包含所有档案、图片和录音。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 20),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            FilledButton.icon(
              onPressed: _busy ? null : _export,
              icon: const Icon(Icons.archive_outlined),
              label: const Text('导出完整备份'),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _createSnapshot,
              icon: const Icon(Icons.camera_outlined),
              label: const Text('立即创建快照'),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _restoreZip,
              icon: const Icon(Icons.restore_rounded),
              label: const Text('从完整备份恢复'),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _cleanupMedia,
              icon: const Icon(Icons.cleaning_services_outlined),
              label: const Text('清理未使用的媒体'),
            ),
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () => PlatformService.openPath(
                      _state.info?.dataRoot ?? _state.client.dataRoot,
                    ),
              icon: const Icon(Icons.folder_open_rounded),
              label: const Text('打开数据文件夹'),
            ),
          ],
        ),
        if ((_state.info?.lastWarning ?? '').isNotEmpty) ...[
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _InfoBanner(
                  icon: Icons.info_outline,
                  text: '上次自动快照：${_state.info!.lastWarning}',
                ),
              ),
              IconButton(
                tooltip: '关闭提醒',
                onPressed: _state.clearNotice,
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
        ],
        if (_busy && _progress.isNotEmpty) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Text(_progress, style: Theme.of(context).textTheme.bodyMedium),
            ],
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: const TextStyle(color: SproutColors.danger)),
        ],
        const SizedBox(height: 28),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 4,
          children: [
            Text('数据库快照', style: Theme.of(context).textTheme.titleLarge),
            Text('保留最近 7 份每日快照', style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
        const SizedBox(height: 10),
        if (widget.snapshots.isEmpty)
          const Text('还没有快照。')
        else
          ...widget.snapshots
              .take(12)
              .map(
                (snapshot) => Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: SproutColors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: SproutColors.border),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.save_outlined,
                        size: 18,
                        color: SproutColors.inkSoft,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _fileName(snapshot.path),
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              '${_formatTime(snapshot.createdAt)} · ${_size(snapshot.bytes)}',
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => _restoreSnapshot(snapshot),
                        child: const Text('恢复'),
                      ),
                    ],
                  ),
                ),
              ),
        const Divider(height: 42),
        _DangerZone(
          title: '删除当前档案',
          body: '只删除档案，不影响其他档案。建议先导出完整备份。',
          actionLabel: '删除档案',
          onAction: _busy ? null : _deleteProfile,
        ),
        const SizedBox(height: 14),
        _DangerZone(
          title: '删除本机全部数据',
          body:
              '清空所有档案、卡片、媒体、快照和本机备份，无法撤销。'
              '只移除应用包不会删除这些数据。导出的 ZIP 备份在你自己选择的位置，不受影响。',
          actionLabel: '删除本机数据',
          onAction: _busy ? null : _wipeLocalData,
        ),
      ],
    );
  }

  static String _two(int value) => value.toString().padLeft(2, '0');

  static String _fileName(String path) => path.split('/').last;

  static String _size(int bytes) {
    if (bytes > 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes > 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '$bytes B';
  }

  static String _formatTime(int millis) {
    if (millis <= 0) {
      return '—';
    }
    final date = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
    return '${date.year}-${_two(date.month)}-${_two(date.day)} '
        '${_two(date.hour)}:${_two(date.minute)}';
  }
}

class _DangerZone extends StatelessWidget {
  const _DangerZone({
    required this.title,
    required this.body,
    required this.actionLabel,
    required this.onAction,
  });

  final String title;
  final String body;
  final String actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final action = OutlinedButton(
      style: OutlinedButton.styleFrom(
        foregroundColor: SproutColors.danger,
        side: const BorderSide(color: SproutColors.danger),
        minimumSize: const Size(0, sproutMinTouch),
      ),
      onPressed: onAction,
      child: Text(actionLabel),
    );
    final description = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(color: SproutColors.danger),
        ),
        const SizedBox(height: 4),
        Text(body, style: Theme.of(context).textTheme.bodyMedium),
      ],
    );
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF4F0),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFF0D3C8)),
      ),
      // Plan 4.4: phone dangerous actions stack below the copy, full width and
      // separated by a divider so they are hard to tap by accident.
      child: context.isCompact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                description,
                const Divider(height: 24, color: Color(0xFFF0D3C8)),
                SizedBox(width: double.infinity, child: action),
              ],
            )
          : Row(
              children: [
                Expanded(child: description),
                const SizedBox(width: 12),
                action,
              ],
            ),
    );
  }
}

class _AboutPanel extends StatelessWidget {
  const _AboutPanel();

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final info = state.info;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('关于词芽', style: Theme.of(context).textTheme.headlineMedium),
        const SizedBox(height: 16),
        const Text(
          '词芽是一个只围绕你自己添加的英语单词运转的本地记忆卡工具。'
          '它不提供预设词库，不要求“学完”，只帮你把遇到的词记下来，按间隔重复再见几次。',
          style: TextStyle(height: 1.6),
        ),
        const SizedBox(height: 20),
        _AboutRow(label: '版本', value: info?.version ?? '1.0.0'),
        _AboutRow(label: '数据目录', value: info?.dataRoot ?? '—'),
        _AboutRow(label: '设备标识', value: info?.deviceId ?? '—'),
        _AboutRow(
          label: '离线语音',
          value: PlatformService.offlineSpeechName,
        ),
        const SizedBox(height: 20),
        const Text('隐私和数据', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Text(
          '家庭词库同步和电视共享使用局域网。主动生成配图时，词芽会向所选服务商发送'
          '单词、中文释义和画面描述。'
          '${PlatformService.illustrationKeyPrivacy}'
          '图片、录音和复习记录保存在本机。'
          '数据库默认不加密，建议开启系统磁盘加密。'
          '备份文件包含孩子的昵称、图片和录音，请妥善保管。',
          style: const TextStyle(height: 1.6),
        ),
        const SizedBox(height: 20),
        const Text('功能范围', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        const Text(
          '词芽用于学习英语单词。同一台设备最多创建 6 个档案，暂不支持批量导入、云同步或排行榜。'
          '可在「多设备同步」中加入家庭词库。',
          style: TextStyle(height: 1.6),
        ),
        if (!PlatformService.isAndroid) ...[
          const SizedBox(height: 20),
          OutlinedButton.icon(
            onPressed: () =>
                PlatformService.openPath(info?.dataRoot ?? state.client.dataRoot),
            icon: const Icon(Icons.folder_open_rounded, size: 18),
            label: const Text('打开数据文件夹'),
          ),
        ],
        const SizedBox(height: 20),
        Text(
          '词芽 / WordSprout · 给自己和家人用的本地记忆卡工具',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ],
    );
  }
}

class _AboutRow extends StatelessWidget {
  const _AboutRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 90,
            child: Text(
              label,
              style: const TextStyle(color: SproutColors.inkSoft),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              contextMenuBuilder: sproutTextSelectionMenu,
              style: const TextStyle(color: SproutColors.ink),
            ),
          ),
        ],
      ),
    );
  }
}

class _TvPanel extends StatefulWidget {
  const _TvPanel({required this.profile, required this.groups});

  final Profile profile;
  final List<GroupSummary> groups;

  @override
  State<_TvPanel> createState() => _TvPanelState();
}

class _TvPanelState extends State<_TvPanel> {
  final _port = TextEditingController(text: '47820');
  final _deviceName = TextEditingController();
  SyncStatus? _status;
  String? _selectedGroupId;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  CoreClient get _client => AppScope.of(context).client;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
  }

  @override
  void dispose() {
    _port.dispose();
    _deviceName.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final status = _client.syncStatus();
      final activeGroups = widget.groups
          .map((summary) => summary.group)
          .where((group) => !group.isArchived)
          .toList();
      String? selected = status.groupId;
      if (selected == null ||
          !activeGroups.any((group) => group.id == selected)) {
        selected = widget.profile.activeGroupId;
      }
      if (selected == null ||
          !activeGroups.any((group) => group.id == selected)) {
        selected = activeGroups.isEmpty ? null : activeGroups.first.id;
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _status = status;
        _selectedGroupId = selected;
        _port.text = '${status.port}';
        _deviceName.text = status.deviceName;
        _loading = false;
      });
      AppScope.of(context).applySyncStatus(status);
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    }
  }

  Future<void> _save({bool? enabled}) async {
    final current = _status;
    if (current == null) {
      return;
    }
    final groupId = _selectedGroupId;
    final shouldEnable = enabled ?? current.enabled;
    if (shouldEnable && groupId == null) {
      setState(() => _error = '请先创建一个英语单词分组，再共享给电视');
      return;
    }
    final port = int.tryParse(_port.text.trim());
    if (port == null || port < 1024 || port > 65535) {
      setState(() => _error = '端口需要是 1024 到 65535 之间的数字');
      return;
    }
    final name = _deviceName.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '电视上显示的名字不能为空');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await AppScope.of(context).setDeviceName(name);
      final status = _client.configureSync(
        enabled: shouldEnable,
        port: port,
        profileId: widget.profile.id,
        groupId: groupId,
      );
      var serviceWarning = '';
      if (PlatformService.isAndroid) {
        if (shouldEnable) {
          final granted =
              await PlatformService.requestNotificationPermission();
          await PlatformService.startTvHost();
          if (!granted) {
            serviceWarning = '通知权限被拒绝：后台共享可能被系统提前停止。';
          }
        } else {
          await PlatformService.stopTvHost();
        }
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _status = status;
        _port.text = '${status.port}';
        if (serviceWarning.isNotEmpty) {
          _error = serviceWarning;
        }
      });
      AppScope.of(context).applySyncStatus(status);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(shouldEnable ? '电视共享已开启' : '电视共享已关闭')),
      );
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _pairTv() async {
    final device = await showSproutPanel<SyncDevice>(
      context: context,
      title: '配对新电视',
      builder: (_) => const _PairTvDialog(),
    );
    if (device == null || !mounted) {
      return;
    }
    await _reload();
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已连接「${device.name}」')));
    }
  }

  Future<void> _revoke(SyncDevice device) async {
    final confirmed = await showSproutPanel<bool>(
      context: context,
      title: '移除「${device.name}」？',
      builder: (panelContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('移除后这台电视需要重新配对才能继续复习。'),
          const SizedBox(height: 8),
          _panelActions(
            panelContext,
            secondary: TextButton(
              onPressed: () => Navigator.of(panelContext).pop(false),
              child: const Text('保留'),
            ),
            primary: FilledButton(
              onPressed: () => Navigator.of(panelContext).pop(true),
              child: const Text('移除'),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    try {
      _client.revokeTv(device.id);
      await _reload();
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    }
  }

  Future<void> _endLease() async {
    try {
      _client.endTvLease();
      await _reload();
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    }
  }

  String _time(int millis) {
    if (millis <= 0) {
      return '—';
    }
    final value = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int number) => number.toString().padLeft(2, '0');
    return '${value.year}-${two(value.month)}-${two(value.day)} '
        '${two(value.hour)}:${two(value.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final status = _status;
    if (status == null) {
      return SoftCard(child: Text(_error ?? '无法读取电视共享状态'));
    }
    final activeGroups = widget.groups
        .map((summary) => summary.group)
        .where((group) => !group.isArchived)
        .toList();
    final lease = status.activeLease;
    final leaseDevice = lease == null
        ? null
        : status.deviceById(lease.deviceId);
    final groupField = DropdownButtonFormField<String>(
      value: _selectedGroupId,
      isExpanded: context.isCompact,
      decoration: const InputDecoration(
        labelText: '共享给电视的分组',
        helperText: '默认使用当前档案的当前分组',
      ),
      items: [
        for (final group in activeGroups)
          DropdownMenuItem(
            value: group.id,
            child: Text('${widget.profile.name} › ${group.name}'),
          ),
      ],
      onChanged: _saving
          ? null
          : (value) => setState(() => _selectedGroupId = value),
    );
    final portField = TextFormField(
      contextMenuBuilder: sproutTextSelectionMenu,
      controller: _port,
      keyboardType: TextInputType.number,
      decoration: const InputDecoration(labelText: '端口'),
    );
    final deviceNameField = TextFormField(
      contextMenuBuilder: sproutTextSelectionMenu,
      controller: _deviceName,
      maxLength: 32,
      decoration: const InputDecoration(
        labelText: '电视上显示的名字',
        helperText: '电视主机列表用它区分设备；改名无需重新配对',
        helperMaxLines: 2,
        counterText: '',
      ),
    );
    final saveButton = FilledButton(
      onPressed: _saving ? null : () => _save(),
      child: _saving
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Text('保存设置'),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('电视共享', style: Theme.of(context).textTheme.headlineMedium),
            const Spacer(),
            IconButton(
              tooltip: '刷新',
              onPressed: _saving ? null : _reload,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '这台设备负责录入和调度，电视负责一起复习。电视只能看到当前档案里选中的这一个分组，'
          '不会看到家长备注、其他档案或设置。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          _InfoBanner(icon: Icons.info_outline_rounded, text: _error!),
        ],
        const SizedBox(height: 18),
        SoftCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Material(
                type: MaterialType.transparency,
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: status.enabled,
                  onChanged: _saving ? null : (value) => _save(enabled: value),
                  title: const Text('允许电视复习'),
                  subtitle: Text(
                    status.enabled
                        ? status.running
                              ? '正在监听 ${status.address}'
                              : status.paused
                              ? '共享已暂停；在首页点电视图标可恢复'
                              : (status.error.isEmpty
                                    ? '共享已开启，但监听未启动'
                                    : status.error)
                        : '关闭时这台设备不开放任何局域网端口',
                  ),
                ),
              ),
              const SizedBox(height: 8),
              deviceNameField,
              const SizedBox(height: 12),
              if (context.isCompact)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    groupField,
                    const SizedBox(height: 12),
                    portField,
                    const SizedBox(height: 12),
                    SizedBox(height: sproutMinTouch, child: saveButton),
                  ],
                )
              else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: groupField),
                    const SizedBox(width: 14),
                    SizedBox(width: 150, child: portField),
                    const SizedBox(width: 14),
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: saveButton,
                    ),
                  ],
                ),
              if (!status.enabled) ...[
                const SizedBox(height: 10),
                Text(
                  '开启后，在电视上打开「词芽」，选择「配对新电视」，再回到这里输入电视上的 6 位码。',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 18),
        if (lease != null) ...[
          SoftCard(
            child: context.isCompact
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.play_circle_outline_rounded,
                            color: SproutColors.leafDark,
                            size: 28,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${leaseDevice?.name ?? '电视'}正在复习 ${lease.cardCount} 张卡',
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '约到 ${_time(lease.expiresAt)} 结束。电视复习时，主机这边先不开同一组的新批次。',
                                  style: Theme.of(context).textTheme.bodyMedium,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: sproutMinTouch,
                        child: OutlinedButton(
                          onPressed: _endLease,
                          child: const Text('结束电视复习'),
                        ),
                      ),
                    ],
                  )
                : Row(
                    children: [
                      const Icon(
                        Icons.play_circle_outline_rounded,
                        color: SproutColors.leafDark,
                        size: 28,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${leaseDevice?.name ?? '电视'}正在复习 ${lease.cardCount} 张卡',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '约到 ${_time(lease.expiresAt)} 结束。电视复习时，主机这边先不开同一组的新批次。',
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          ],
                        ),
                      ),
                      OutlinedButton(
                        onPressed: _endLease,
                        child: const Text('结束电视复习'),
                      ),
                    ],
                  ),
          ),
          const SizedBox(height: 18),
        ],
        SoftCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '已配对的电视',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonalIcon(
                    onPressed: status.running ? _pairTv : null,
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('配对新电视'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (status.devices.where((device) => !device.isRevoked).isEmpty)
                Text(
                  '还没有配对。电视和这台设备连同一个 Wi-Fi 后，点「配对新电视」。',
                  style: Theme.of(context).textTheme.bodyMedium,
                )
              else
                for (final device in status.devices.where(
                  (device) => !device.isRevoked,
                ))
                  Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(
                        Icons.tv_rounded,
                        color: SproutColors.inkSoft,
                      ),
                      title: Text(device.name),
                      subtitle: Text(
                        '配对于 ${_time(device.pairedAt)} · 最近连接 ${_time(device.lastSeenAt)}',
                      ),
                      trailing: TextButton(
                        onPressed: () => _revoke(device),
                        child: const Text('移除'),
                      ),
                    ),
                  ),
              if (!status.running && status.enabled) ...[
                const SizedBox(height: 8),
                const Text('监听未启动。可以换一个端口后保存，或检查是否有其他词芽窗口占用了端口。'),
              ],
            ],
          ),
        ),
        const SizedBox(height: 18),
        Text(
          '电视复习只使用家中局域网，数据不经过互联网。电视上的评分会回传到主机，由主机统一计算下一次复习时间。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ],
    );
  }
}

class _PairTvDialog extends StatefulWidget {
  const _PairTvDialog();

  @override
  State<_PairTvDialog> createState() => _PairTvDialogState();
}

class _PairTvDialogState extends State<_PairTvDialog> {
  final _code = TextEditingController();
  List<DiscoveredTv> _tvs = const [];
  String? _selectedPairingId;
  bool _loading = true;
  bool _connecting = false;
  String? _error;

  CoreClient get _client => AppScope.of(context).client;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _discover());
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _discover() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final tvs = _client.discoverTvs();
      if (!mounted) {
        return;
      }
      setState(() {
        _tvs = tvs;
        _selectedPairingId = tvs.isEmpty
            ? null
            : (_selectedPairingId ?? tvs.first.pairingId);
        _loading = false;
        if (tvs.isEmpty) {
          _error =
              '没有发现正在配对的电视。请在电视上打开「词芽」，'
              '点「配对新电视」，确认两台设备在同一个 Wi-Fi。';
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    }
  }

  Future<void> _connect() async {
    final pairingId = _selectedPairingId;
    final code = _code.text.trim();
    if (pairingId == null) {
      setState(() => _error = '请先选择一台电视');
      return;
    }
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() => _error = '请输入电视上显示的 6 位数字');
      return;
    }
    setState(() {
      _connecting = true;
      _error = null;
    });
    try {
      final device = _client.pairTv(pairingId, code);
      if (mounted) {
        Navigator.of(context).pop(device);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _connecting = false;
          _error = error.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('1. 在电视上打开「词芽」，选择「配对新电视」。'),
              const Text('2. 电视会显示一个 6 位码，在下面输入它。'),
              const SizedBox(height: 16),
              if (_loading)
                const Center(child: CircularProgressIndicator())
              else if (_tvs.isEmpty)
                Row(
                  children: [
                    Expanded(child: Text(_error ?? '没有发现电视')),
                    TextButton(onPressed: _discover, child: const Text('重新搜索')),
                  ],
                )
              else ...[
                DropdownButtonFormField<String>(
                  value: _selectedPairingId,
                  isExpanded: context.isCompact,
                  decoration: const InputDecoration(labelText: '发现的电视'),
                  items: [
                    for (final tv in _tvs)
                      DropdownMenuItem(
                        value: tv.pairingId,
                        child: Text('${tv.name} · ${tv.host}'),
                      ),
                  ],
                  onChanged: _connecting
                      ? null
                      : (value) => setState(() => _selectedPairingId = value),
                ),
                const SizedBox(height: 14),
                TextField(
                  contextMenuBuilder: sproutTextSelectionMenu,
                  controller: _code,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  decoration: const InputDecoration(
                    labelText: '电视上的 6 位码',
                    hintText: '042913',
                    counterText: '',
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    style: const TextStyle(color: SproutColors.danger),
                  ),
                ],
              ],
            ],
          ),
        ),
        const SizedBox(height: 8),
        _panelActions(
          context,
          secondary: TextButton(
            onPressed: _connecting ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          primary: FilledButton(
            onPressed: _connecting || _loading || _tvs.isEmpty
                ? null
                : _connect,
            child: _connecting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('连接'),
          ),
        ),
      ],
    );
  }
}
