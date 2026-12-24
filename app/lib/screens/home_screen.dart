import 'dart:async';

import 'package:flutter/material.dart';

import '../core/core_client.dart';
import '../models/models.dart';
import '../services/platform_service.dart';
import '../state/app_state.dart';
import '../theme/theme.dart';
import '../widgets/common.dart';
import '../widgets/layout.dart';
import '../widgets/sprout_logo.dart';
import 'card_edit_screen.dart';
import 'garden_screen.dart';
import 'inbox_screen.dart';
import 'parent/parent_screen.dart';
import 'review_screen.dart';
import 'study_records_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  Timer? _dueTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _dueTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      AppScope.of(context).refreshCounts();
    });
  }

  @override
  void dispose() {
    _dueTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) {
      return;
    }
    if (state == AppLifecycleState.resumed) {
      AppScope.of(context).refreshCounts();
    }
  }

  @override
  Widget build(BuildContext context) => const _HomeContent();
}

class _HomeContent extends StatelessWidget {
  const _HomeContent();

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.profile;
    if (profile == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            SproutPageBody(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _header(context, state, profile),
                  if (state.notice != null) ...[
                    const SizedBox(height: 16),
                    _notice(context, state),
                  ],
                  SizedBox(height: context.isCompact ? 16 : 28),
                  if (state.group == null)
                    _noGroup(context, state)
                  else ...[
                    _actionCard(context, state, profile),
                    if (state.sync?.activeLease != null &&
                        state.sync?.profileId == profile.id) ...[
                      const SizedBox(height: 16),
                      _tvBanner(context, state),
                    ],
                    SizedBox(height: context.cardGap),
                    _groupDueCard(context, state),
                    SizedBox(height: context.cardGap),
                    _gardenCard(context, state),
                    SizedBox(height: context.cardGap),
                    _addCard(context, state),
                  ],
                  SizedBox(height: context.isCompact ? 16 : 28),
                  _footer(context),
                ],
              ),
            ),
            if (state.busy)
              const Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: LinearProgressIndicator(minHeight: 2),
              ),
            // 6.7: a thin profile-colour strip identifies whose home this is.
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: IgnorePointer(
                child: Container(
                  height: 5,
                  color: profileColorsForAvatar(profile.avatar)[1],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context, AppState state, Profile profile) {
    if (context.isCompact) {
      return _compactHeader(context, state, profile);
    }
    return Row(
      children: [
        const SproutLogo(size: 34),
        const SizedBox(width: 10),
        Text(
          '词芽',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: SproutColors.ink,
            letterSpacing: -0.4,
          ),
        ),
        const Spacer(),
        _profileButton(context, state, profile),
        const SizedBox(width: 10),
        if (state.group != null)
          _groupButton(context, state, state.group!)
        else
          OutlinedButton.icon(
            onPressed: () => _createGroup(context, state),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('新建分组'),
          ),
        const SizedBox(width: 14),
        if (_sharingConfigured(state)) ...[
          _sharingToggle(context, state),
          const SizedBox(width: 10),
        ],
        if (profile.isChild)
          HoldToOpen(
            onOpened: () => _openParent(context, state),
            child: _roundIcon(context, Icons.spa_outlined, '家长区'),
          )
        else
          _roundIcon(
            context,
            Icons.settings_outlined,
            '设置',
            onTap: () => _openParent(context, state),
          ),
      ],
    );
  }

  /// Phone header: brand and the parent/settings gate on the first row, the
  /// profile and group chips on a wrapping second row. Chips get the full page
  /// width as their cap so a long name ellipsizes instead of pushing the row
  /// past the screen edge (plan 4.4).
  Widget _compactHeader(BuildContext context, AppState state, Profile profile) {
    final chipWidth = MediaQuery.sizeOf(context).width - context.pageGutter * 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const SproutLogo(size: 30),
            const SizedBox(width: 8),
            const Text(
              '词芽',
              style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w700,
                color: SproutColors.ink,
                letterSpacing: -0.4,
              ),
            ),
            const Spacer(),
            if (_sharingConfigured(state)) ...[
              _sharingToggle(context, state),
              const SizedBox(width: 8),
            ],
            if (profile.isChild)
              HoldToOpen(
                onOpened: () => _openParent(context, state),
                child: _roundIcon(context, Icons.spa_outlined, '家长区'),
              )
            else
              _roundIcon(
                context,
                Icons.settings_outlined,
                '设置',
                onTap: () => _openParent(context, state),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: chipWidth),
              child: _profileButton(context, state, profile, compact: true),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: chipWidth),
              child: state.group != null
                  ? _groupButton(context, state, state.group!, compact: true)
                  : OutlinedButton.icon(
                      onPressed: () => _createGroup(context, state),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text(
                        '新建分组',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
            ),
          ],
        ),
      ],
    );
  }

  /// The home shortcut only exists while sharing is configured in settings.
  /// A paused host keeps the saved settings, so the icon stays visible but grey.
  bool _sharingConfigured(AppState state) {
    final sync = state.sync;
    return sync != null &&
        sync.enabled &&
        sync.profileId != null &&
        sync.groupId != null;
  }

  Widget _sharingToggle(BuildContext context, AppState state) {
    final sync = state.sync!;
    final active = sync.running && !sync.paused;
    return Semantics(
      button: true,
      toggled: active,
      label: active ? '暂停电视共享' : '恢复电视共享',
      child: Tooltip(
        message: active ? '电视共享进行中，点按暂停' : '电视共享已暂停，点按恢复',
        child: Material(
          color: active ? SproutColors.leafWash : Colors.white.withValues(alpha: 0.6),
          shape: CircleBorder(
            side: BorderSide(
              color: active
                  ? SproutColors.leaf.withValues(alpha: 0.45)
                  : SproutColors.border,
            ),
          ),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () async {
              final error = await state.toggleSyncSharing();
              if (error != null && context.mounted) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(error)));
              }
            },
            child: SizedBox(
              width: 42,
              height: 42,
              child: Icon(
                active ? Icons.connected_tv_rounded : Icons.tv_off_rounded,
                size: 20,
                color: active ? SproutColors.leafDark : SproutColors.inkSoft.withValues(alpha: 0.55),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _profileButton(
    BuildContext context,
    AppState state,
    Profile profile, {
    bool compact = false,
  }) {
    final label = Text(
      profile.name,
      maxLines: compact ? 1 : null,
      overflow: compact ? TextOverflow.ellipsis : null,
      style: const TextStyle(fontWeight: FontWeight.w600),
    );
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => _switchProfile(context, state),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: SproutColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ProfileAvatar(profile: profile, size: 30),
            const SizedBox(width: 8),
            if (compact) Flexible(child: label) else label,
            const SizedBox(width: 4),
            const Icon(
              Icons.expand_more_rounded,
              size: 18,
              color: SproutColors.inkSoft,
            ),
          ],
        ),
      ),
    );
  }

  Widget _groupButton(
    BuildContext context,
    AppState state,
    Group group, {
    bool compact = false,
  }) {
    final label = Text(
      group.name,
      maxLines: compact ? 1 : null,
      overflow: compact ? TextOverflow.ellipsis : null,
      style: const TextStyle(
        color: SproutColors.leafDark,
        fontWeight: FontWeight.w600,
      ),
    );
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => _switchGroup(context, state),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: SproutColors.leafWash.withValues(alpha: 0.8),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: SproutColors.leaf.withValues(alpha: 0.2)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.folder_outlined,
              size: 17,
              color: SproutColors.leafDark,
            ),
            const SizedBox(width: 6),
            if (compact) Flexible(child: label) else label,
            const SizedBox(width: 4),
            const Icon(
              Icons.expand_more_rounded,
              size: 18,
              color: SproutColors.leafDark,
            ),
          ],
        ),
      ),
    );
  }

  Widget _roundIcon(
    BuildContext context,
    IconData icon,
    String tooltip, {
    VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      triggerMode: TooltipTriggerMode.manual,
      child: Material(
        color: Colors.white.withValues(alpha: 0.6),
        shape: const CircleBorder(side: BorderSide(color: SproutColors.border)),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 42,
            height: 42,
            child: Icon(icon, size: 20, color: SproutColors.inkSoft),
          ),
        ),
      ),
    );
  }

  Widget _notice(BuildContext context, AppState state) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF3D8),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFF0DDB2)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.info_outline_rounded,
            size: 18,
            color: Color(0xFF9A7628),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              state.notice!,
              style: const TextStyle(color: Color(0xFF6E5520)),
            ),
          ),
          IconButton(
            onPressed: state.clearNotice,
            icon: const Icon(Icons.close_rounded, size: 18),
            color: const Color(0xFF9A7628),
          ),
        ],
      ),
    );
  }

  Widget _noGroup(BuildContext context, AppState state) {
    final compact = context.isCompact;
    final button = FilledButton.icon(
      onPressed: () => _createGroup(context, state),
      icon: const Icon(Icons.add_rounded),
      label: Text(
        '新建“英语单词”分组',
        maxLines: compact ? 2 : null,
        textAlign: compact ? TextAlign.center : null,
        overflow: compact ? TextOverflow.ellipsis : null,
      ),
    );
    return SoftCard(
      padding: compact ? const EdgeInsets.all(18) : const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('🌱', style: TextStyle(fontSize: 44)),
          const SizedBox(height: 14),
          Text('先建一个学习分组', style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 8),
          Text(
            '每个分组只放一种学习类型。v1 只开放“英语单词”，可以按课本、绘本或阅读来源分开。',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 20),
          if (compact)
            SizedBox(width: double.infinity, child: button)
          else
            button,
        ],
      ),
    );
  }

  Widget _actionCard(BuildContext context, AppState state, Profile profile) {
    final summary = state.home;
    if (summary == null) {
      return const SoftCard(
        child: SizedBox(
          height: 120,
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    final (title, body, buttonLabel, action) = _actionContent(
      context,
      state,
      summary,
    );
    final colors = profileColorsForAvatar(profile.avatar);
    final compact = context.isCompact;
    final primary = FilledButton.icon(
      onPressed: state.busy ? null : action,
      icon: Icon(
        summary.dueCount > 0 || summary.availableNewCount > 0
            ? Icons.play_arrow_rounded
            : Icons.eco_outlined,
      ),
      label: Text(buttonLabel),
    );
    final gardenLink =
        summary.dueCount == 0 &&
            summary.availableNewCount == 0 &&
            !summary.allowanceExhausted
        ? TextButton(
            onPressed: () => _openGarden(context, state),
            child: const Text('去花园看看'),
          )
        : null;
    return Container(
      width: double.infinity,
      padding: compact
          ? const EdgeInsets.fromLTRB(20, 20, 20, 20)
          : const EdgeInsets.fromLTRB(28, 26, 28, 26),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [colors[0], Color.lerp(colors[0], Colors.white, 0.65)!],
        ),
        border: Border.all(color: colors[1].withValues(alpha: 0.30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(_actionEmoji(summary), style: const TextStyle(fontSize: 34)),
              const Spacer(),
            ],
          ),
          const SizedBox(height: 14),
          Text(title, style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 8),
          Text(body, style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: 22),
          if (compact)
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [primary, if (gardenLink != null) gardenLink],
            )
          else
            Row(
              children: [
                primary,
                const SizedBox(width: 12),
                if (gardenLink != null) gardenLink,
              ],
            ),
        ],
      ),
    );
  }

  (String, String, String, VoidCallback) _actionContent(
    BuildContext context,
    AppState state,
    HomeSummary summary,
  ) {
    if (!summary.hasAnyCards) {
      return (
        '还没有内容',
        '记下今天遇到的第一个英语单词吧。之后它会在合适的时间再来见你。',
        '记一个',
        () => _addWord(context, state),
      );
    }
    if (summary.dueCount > 0) {
      // 6.3: the backlog copy names the batch size, never the total due count.
      if (summary.backlogged) {
        return (
          '好久不见',
          '先和 ${summary.batchSize} 个内容打个招呼，其他的慢慢来。',
          '开始复习 · ${summary.batchSize} 张',
          () => _startReview(context, state),
        );
      }
      return (
        '现在有 ${summary.dueCount} 个内容想见你',
        '大约 ${summary.estimatedMinutes} 分钟。每次只处理一小批，随时可以停。',
        '开始复习 · ${summary.batchSize} 张',
        () => _startReview(context, state),
      );
    }
    if (summary.availableNewCount > 0) {
      return (
        '有 ${summary.availableNewCount} 个新条目在等你',
        '认识一两个新单词，今天就很好了。',
        '认识新条目 · ${summary.batchSize} 张',
        () => _startReview(context, state),
      );
    }
    if (summary.allowanceExhausted) {
      return (
        '今天的新内容已经学完了',
        '明天继续。现在可以去花园看看，或记一个新单词。',
        '去花园',
        () => _openGarden(context, state),
      );
    }
    return (
      '今天已经见过面了',
      '去花园看看，或记一个新条目。',
      '记一个',
      () => _addWord(context, state),
    );
  }

  String _actionEmoji(HomeSummary summary) {
    if (!summary.hasAnyCards) return '🌱';
    if (summary.dueCount > 0) return '🌼';
    if (summary.availableNewCount > 0) return '🌿';
    return '🍃';
  }

  Widget _groupDueCard(BuildContext context, AppState state) {
    final groups = state.groups
        .where((summary) => !summary.group.isArchived)
        .toList();
    if (groups.isEmpty) {
      return const SizedBox.shrink();
    }
    final compact = context.isCompact;
    return SoftCard(
      padding: compact
          ? const EdgeInsets.fromLTRB(16, 14, 14, 10)
          : const EdgeInsets.fromLTRB(24, 18, 20, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('各组到期', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '点一个分组切过去',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final summary in groups) _groupDueRow(context, state, summary),
        ],
      ),
    );
  }

  Widget _groupDueRow(
    BuildContext context,
    AppState state,
    GroupSummary summary,
  ) {
    final isCurrent = state.group?.id == summary.group.id;
    final due = summary.dueCount;
    final compact = context.isCompact;
    final dueBadge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: due > 0
            ? const Color(0xFFFFF1D6)
            : Colors.white.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: due > 0 ? const Color(0xFFF0DDB2) : SproutColors.border,
        ),
      ),
      child: Text(
        '$due 张到期',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: due > 0 ? const Color(0xFF8A641B) : SproutColors.inkSoft,
        ),
      ),
    );
    final name = Text(
      summary.group.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontWeight: FontWeight.w600,
        color: isCurrent ? SproutColors.leafDark : SproutColors.ink,
      ),
    );
    final chevron = Icon(
      isCurrent ? Icons.check_circle_rounded : Icons.chevron_right_rounded,
      size: isCurrent ? 18 : 20,
      color: isCurrent ? SproutColors.leaf : SproutColors.inkSoft,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Material(
        color: isCurrent
            ? SproutColors.leafWash.withValues(alpha: 0.65)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () async {
            if (isCurrent) {
              return;
            }
            await state.switchGroup(summary.group);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: SproutColors.leafWash,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.folder_outlined,
                    size: 19,
                    color: SproutColors.leafDark,
                  ),
                ),
                const SizedBox(width: 12),
                if (compact) ...[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        name,
                        Text(
                          '${summary.cardCount} 个条目',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  dueBadge,
                  const SizedBox(width: 4),
                  chevron,
                ] else ...[
                  Expanded(child: name),
                  Text(
                    '${summary.cardCount} 个条目',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(width: 14),
                  dueBadge,
                  const SizedBox(width: 8),
                  chevron,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _gardenCard(BuildContext context, AppState state) {
    final garden = state.garden;
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(24, 20, 20, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            children: [
              Text('你的记忆花园', style: Theme.of(context).textTheme.titleLarge),
              Wrap(children: [
                TextButton.icon(
                  onPressed: () => openStudyRecords(context, simple: state.isChild),
                  icon: const Icon(Icons.bar_chart_rounded),
                  label: const Text('学习记录'),
                ),
                TextButton(
                  onPressed: () => _openGarden(context, state),
                  child: const Text('看看全部'),
                ),
              ]),
            ],
          ),
          const SizedBox(height: 6),
          if (garden == null)
            const SizedBox(height: 24)
          else
            Wrap(
              spacing: 18,
              runSpacing: 8,
              children: [
                _gardenStat('🌱', '${garden.totalCount} 个条目'),
                _gardenStat('🌿', '${garden.sproutingCount} 个在发芽'),
                _gardenStat('🌼', '${garden.bloomingCount} 个开花'),
              ],
            ),
        ],
      ),
    );
  }

  Widget _gardenStat(String emoji, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(emoji, style: const TextStyle(fontSize: 18)),
        const SizedBox(width: 5),
        Text(
          text,
          style: const TextStyle(
            color: SproutColors.inkSoft,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }

  Widget _addCard(BuildContext context, AppState state) {
    final inboxCount = state.inboxCount;
    final addButton = OutlinedButton.icon(
      onPressed: () => _addWord(context, state),
      icon: const Icon(Icons.add_rounded),
      label: const Text('记一个'),
    );
    final inboxButton = OutlinedButton.icon(
      onPressed: () => _openInbox(context, state),
      icon: const Icon(Icons.inbox_rounded),
      label: Text(
        inboxCount > 0 ? '收件箱 $inboxCount' : '生词收件箱',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
    if (context.isCompact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [addButton, const SizedBox(height: 10), inboxButton],
      );
    }
    return Row(
      children: [
        Expanded(child: addButton),
        const SizedBox(width: 12),
        Expanded(child: inboxButton),
      ],
    );
  }

  Widget _footer(BuildContext context) {
    return Center(
      child: Text(
        PlatformService.isAndroid
            ? '内容保存在这台手机上 · 电视复习只在家中局域网'
            : '内容保存在这台电脑上 · 电视复习只在家中局域网',
        style: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(color: SproutColors.inkSoft.withValues(alpha: 0.7)),
      ),
    );
  }

  Future<void> _startReview(BuildContext context, AppState state) async {
    final profile = state.profile;
    final group = state.group;
    if (profile == null || group == null) {
      return;
    }
    try {
      final plan = await _buildSession(context, state, profile, group);
      if (plan == null || !context.mounted) {
        return;
      }
      final destination = await Navigator.of(context).push<String>(
        MaterialPageRoute(
          builder: (_) =>
              ReviewScreen(plan: plan, profile: profile, groupId: group.id),
        ),
      );
      // Go to the garden first: the summary's "go to garden" shortcut must not
      // depend on the follow-up refresh succeeding.
      if (destination == 'garden' && context.mounted) {
        await _openGarden(context, state);
      }
      await state.refreshAfterCardChange();
    } catch (error) {
      if (context.mounted) {
        _showError(context, error);
      }
    }
  }

  Future<SessionPlan?> _buildSession(
    BuildContext context,
    AppState state,
    Profile profile,
    Group group, {
    String? cardId,
  }) async {
    try {
      return state.client.buildSession(profile.id, group.id, cardId: cardId);
    } on CoreException catch (error) {
      if (error.code != 3 || !context.mounted) {
        rethrow;
      }
      final takeOver = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('电视正在复习这一组'),
          content: const Text(
            '现在在主机上开始，会让电视结束当前这一批。'
            '已经传回的评分会保留；电视上还没传回的评分只记入历史。\n\n'
            '要现在接管吗？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('等电视结束'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(PlatformService.isAndroid ? '在这台手机上开始' : '在电脑上开始'),
            ),
          ],
        ),
      );
      if (takeOver != true || !context.mounted) {
        return null;
      }
      return state.client.buildSession(
        profile.id,
        group.id,
        cardId: cardId,
        force: true,
      );
    }
  }

  Widget _tvBanner(BuildContext context, AppState state) {
    final lease = state.sync!.activeLease!;
    final device = state.sync!.deviceById(lease.deviceId);
    return SoftCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Row(
        children: [
          const Icon(Icons.tv_rounded, color: SproutColors.leafDark),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '${device?.name ?? '电视'}正在一起复习 ${lease.cardCount} 张卡。'
              '主机这边可以稍后再开始，或直接接管。',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          TextButton(
            onPressed: () async {
              try {
                state.client.endTvLease();
                await state.refreshAfterCardChange();
              } catch (error) {
                if (context.mounted) {
                  _showError(context, error);
                }
              }
            },
            child: const Text('结束电视复习'),
          ),
        ],
      ),
    );
  }

  Future<void> _addWord(BuildContext context, AppState state) async {
    final profile = state.profile;
    final group = state.group;
    if (profile == null) {
      return;
    }
    if (group == null) {
      await _createGroup(context, state);
      return;
    }
    final result = await Navigator.of(context).push<CardEditResult>(
      MaterialPageRoute(
        builder: (_) => CardEditScreen(profile: profile, group: group),
      ),
    );
    if (result == null || !context.mounted) {
      return;
    }
    await state.refreshAfterCardChange();
    if (!context.mounted) {
      return;
    }
    if (result.savedToInbox) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已存到收件箱，可以稍后再补全。')));
      return;
    }
    final card = result.card;
    if (card == null) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已种下 `${card.term}`'),
        persist: false,
        action: SnackBarAction(
          label: '现在学这个',
          onPressed: () => _studyOne(context, state, card),
        ),
      ),
    );
  }

  Future<void> _openInbox(BuildContext context, AppState state) async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const InboxScreen()));
    await state.refreshAfterCardChange();
  }

  Future<void> _studyOne(
    BuildContext context,
    AppState state,
    WordCard card,
  ) async {
    final profile = state.profile;
    final group = state.group;
    if (profile == null || group == null) {
      return;
    }
    try {
      final plan = await _buildSession(
        context,
        state,
        profile,
        group,
        cardId: card.id,
      );
      if (plan == null || !context.mounted) {
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ReviewScreen(
            plan: plan,
            profile: profile,
            groupId: group.id,
            explicitExtra: true,
          ),
        ),
      );
      await state.refreshAfterCardChange();
    } catch (error) {
      if (context.mounted) {
        _showError(context, error);
      }
    }
  }

  Future<void> _openGarden(BuildContext context, AppState state) async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const GardenScreen()));
    await state.refreshAfterCardChange();
  }

  Future<void> _openParent(BuildContext context, AppState state) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ParentScreen(initialSection: ParentSection.overview),
      ),
    );
    await state.refreshAfterCardChange();
  }

  Future<void> _createGroup(BuildContext context, AppState state) async {
    final controller = TextEditingController(text: '英语单词');
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('新建分组'),
        content: SizedBox(
          width: 380,
          child: TextField(
            contextMenuBuilder: sproutTextSelectionMenu,
            controller: controller,
            autofocus: true,
            maxLength: 40,
            decoration: const InputDecoration(
              labelText: '分组名称',
              hintText: '例如：英语单词 · 绘本',
              counterText: '',
            ),
            onSubmitted: (value) {
              if (value.trim().isNotEmpty) {
                Navigator.of(context).pop(value.trim());
              }
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (controller.text.trim().isNotEmpty) {
                Navigator.of(context).pop(controller.text.trim());
              }
            },
            child: const Text('创建'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || !context.mounted) {
      return;
    }
    try {
      await state.createGroup(name);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已创建分组「$name」')));
      }
    } catch (error) {
      if (context.mounted) {
        _showError(context, error);
      }
    }
  }

  Future<void> _switchGroup(BuildContext context, AppState state) async {
    final selected = await showModalBottomSheet<Group>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('切换分组', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 12),
                ...state.groups.map(
                  (summary) => ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    leading: Container(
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
                    title: Text(
                      summary.group.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${summary.cardCount} 个条目 · ${summary.dueCount} 个到期',
                    ),
                    trailing: state.group?.id == summary.group.id
                        ? const Icon(
                            Icons.check_circle_rounded,
                            color: SproutColors.leaf,
                          )
                        : null,
                    onTap: () => Navigator.of(context).pop(summary.group),
                  ),
                ),
                const SizedBox(height: 8),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  leading: const Icon(Icons.add_rounded),
                  title: const Text('新建分组'),
                  onTap: () => Navigator.of(context).pop(
                    Group(
                      id: '__new__',
                      profileId: state.profile?.id ?? '',
                      name: '新建分组',
                      learningType: 'en_word',
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!context.mounted) {
      return;
    }
    if (selected == null) {
      return;
    }
    if (selected.id == '__new__') {
      await _createGroup(context, state);
      return;
    }
    if (selected.id == state.group?.id) {
      return;
    }
    await state.switchGroup(selected);
  }

  Future<void> _switchProfile(BuildContext context, AppState state) async {
    final selected = await showModalBottomSheet<Profile>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('谁在学？', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 12),
                ...state.profiles.map(
                  (summary) => ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    leading: ProfileAvatar(profile: summary.profile, size: 42),
                    title: Text(
                      summary.profile.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(summary.profile.isChild ? '陪孩子学' : '我自己学'),
                    trailing: state.profile?.id == summary.profile.id
                        ? const Icon(
                            Icons.check_circle_rounded,
                            color: SproutColors.leaf,
                          )
                        : null,
                    onTap: () => Navigator.of(context).pop(summary.profile),
                  ),
                ),
                const Divider(height: 20),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  leading: const Icon(Icons.people_outline_rounded),
                  title: const Text('管理所有档案'),
                  onTap: () {
                    Navigator.of(context).pop();
                    state.backToProfiles();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
    if (selected == null || !context.mounted) {
      return;
    }
    await state.selectProfile(selected);
  }

  void _showError(BuildContext context, Object error) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(describeError(error))));
  }
}
