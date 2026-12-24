import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../theme/theme.dart';
import '../widgets/common.dart';
import '../widgets/layout.dart';
import '../widgets/profile_editor.dart';
import '../widgets/sprout_logo.dart';

class ProfileSelectScreen extends StatelessWidget {
  const ProfileSelectScreen({super.key});

  Future<void> _addProfile(BuildContext context, AppState state) async {
    Future<void> create(ProfileDraft draft, BuildContext panelContext) async {
      final created = await state.createProfile(
        name: draft.name,
        avatar: draft.avatar,
        mode: draft.mode,
      );
      if (panelContext.mounted) {
        Navigator.of(panelContext).pop(draft);
        await state.selectProfile(created);
      }
    }

    if (context.isCompact) {
      // Phones get the tall profile form as a bottom sheet; desktop keeps the
      // existing dialog.
      await showSproutPanel<ProfileDraft>(
        context: context,
        title: '新档案',
        builder: (panelContext) => ProfileEditor(
          submitLabel: '创建档案',
          showCancel: true,
          onSubmit: (draft) => create(draft, panelContext),
        ),
      );
      return;
    }
    await showDialog<ProfileDraft>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('新档案'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: ProfileEditor(
              submitLabel: '创建档案',
              showCancel: true,
              onSubmit: (draft) => create(draft, dialogContext),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profiles = state.profiles;
    final compact = context.isCompact;
    final cards = <Widget>[
      for (final summary in profiles)
        _ProfileCard(
          summary: summary,
          compact: compact,
          onTap: () => state.selectProfile(summary.profile),
        ),
      if (profiles.length < 6)
        _AddProfileCard(
          compact: compact,
          onTap: () => _addProfile(context, state),
        ),
    ];
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: compact
                ? context.pagePadding
                : const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Column(
                children: [
                  SproutLogo(size: compact ? 44 : 54, showName: true),
                  const SizedBox(height: 28),
                  Text('谁在学？', style: Theme.of(context).textTheme.displaySmall),
                  const SizedBox(height: 8),
                  Text(
                    '每个档案有自己的内容、进度和复习计划。',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 36),
                  if (compact)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < cards.length; i++) ...[
                          if (i > 0) const SizedBox(height: 12),
                          cards[i],
                        ],
                      ],
                    )
                  else
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 18,
                      runSpacing: 18,
                      children: cards,
                    ),
                  const SizedBox(height: 32),
                  Text(
                    '一台设备上最多 6 个档案。没有密码，选择只是“谁在学”。',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium,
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

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.summary,
    required this.onTap,
    this.compact = false,
  });

  final ProfileSummary summary;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = profileColorsForAvatar(summary.profile.avatar);
    final decoration = BoxDecoration(
      color: colors[0].withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(24),
      border: Border.all(color: colors[1].withValues(alpha: 0.35)),
    );
    if (compact) {
      return InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: decoration,
          child: Row(
            children: [
              ProfileAvatar(profile: summary.profile, size: 52, showRing: true),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      summary.profile.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      summary.profile.isChild ? '陪孩子学' : '我自己学',
                      style: TextStyle(color: colors[1], fontSize: 13),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${summary.cardCount} 个条目 · ${summary.groupCount} 个分组',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                color: SproutColors.inkSoft,
              ),
            ],
          ),
        ),
      );
    }
    return InkWell(
      borderRadius: BorderRadius.circular(24),
      onTap: onTap,
      child: Container(
        width: 180,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
        decoration: decoration,
        child: Column(
          children: [
            ProfileAvatar(profile: summary.profile, size: 76, showRing: true),
            const SizedBox(height: 14),
            Text(
              summary.profile.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 4),
            Text(
              summary.profile.isChild ? '陪孩子学' : '我自己学',
              style: TextStyle(color: colors[1], fontSize: 13),
            ),
            const SizedBox(height: 10),
            Text(
              '${summary.cardCount} 个条目 · ${summary.groupCount} 个分组',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}

class _AddProfileCard extends StatelessWidget {
  const _AddProfileCard({required this.onTap, this.compact = false});

  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final plus = Container(
      width: compact ? 48 : 64,
      height: compact ? 48 : 64,
      decoration: const BoxDecoration(
        color: SproutColors.leafWash,
        shape: BoxShape.circle,
      ),
      child: Icon(
        Icons.add_rounded,
        size: compact ? 26 : 34,
        color: SproutColors.leafDark,
      ),
    );
    if (compact) {
      return InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: SproutColors.border),
          ),
          child: Row(
            children: [
              plus,
              const SizedBox(width: 14),
              Text('新档案', style: Theme.of(context).textTheme.titleMedium),
            ],
          ),
        ),
      );
    }
    return InkWell(
      borderRadius: BorderRadius.circular(24),
      onTap: onTap,
      child: Container(
        width: 180,
        height: 222,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: SproutColors.border),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            plus,
            const SizedBox(height: 12),
            Text('新档案', style: Theme.of(context).textTheme.titleMedium),
          ],
        ),
      ),
    );
  }
}
