import 'dart:io';

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/media_service.dart';
import '../services/platform_service.dart';
import '../state/app_state.dart';
import '../theme/theme.dart';
import '../widgets/common.dart';
import '../widgets/emoji_picker.dart';
import '../widgets/layout.dart';
import '../widgets/profile_editor.dart';
import '../widgets/sprout_logo.dart';
import 'garden_screen.dart';
import 'review_screen.dart';
import 'replication_panel.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  int _step = 0;
  Profile? _profile;
  Group? _group;
  WordCard? _firstCard;
  String? _error;
  bool _working = false;

  bool goToGarden = false;

  /// v1.6: a phone can start as a copy of a macOS backup. The core replaces the
  /// whole database (never merges) and resets the device identity, so the TV
  /// must pair again afterwards.
  Future<void> _restoreFromBackup() async {
    final path = await PlatformService.pickBackupFile();
    if (path == null || !mounted) {
      return;
    }
    final state = AppScope.of(context);
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final preflight =
          await state.client.preflightBackupInBackground(path);
      if (!mounted) {
        return;
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('从备份开始'),
          content: Text(
            '备份里有 ${preflight.profileCount} 个档案、${preflight.cardCount} 个条目、'
            '${preflight.mediaCount} 个媒体文件。\n\n'
            '导入是整库替换，不会和这台设备现有数据合并；恢复后设备身份会重置，'
            '电视需要重新配对一次。两端之后各自独立，不会自动同步。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('导入备份'),
            ),
          ],
        ),
      );
      if (ok != true) {
        return;
      }
      await state.client.restoreBackupInBackground(path);
      await state.bootstrap();
    } catch (error) {
      if (mounted) {
        setState(() => _error = describeError(error));
      }
    } finally {
      if (mounted) {
        setState(() => _working = false);
      }
    }
  }

  Future<void> _createProfile(ProfileDraft draft) async {
    final state = AppScope.of(context);
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final profile = await state.createProfile(
        name: draft.name,
        avatar: draft.avatar,
        mode: draft.mode,
      );
      setState(() {
        _profile = profile;
        _step = 2;
      });
    } catch (error) {
      setState(() => _error = describeError(error));
    } finally {
      setState(() => _working = false);
    }
  }

  Future<void> _createGroup(String name) async {
    final profile = _profile;
    if (profile == null) {
      return;
    }
    final state = AppScope.of(context);
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final group = state.client.createGroup(profile.id, name);
      state.client.setActiveGroup(profile.id, group.id);
      setState(() {
        _group = group;
        _step = 3;
      });
    } catch (error) {
      setState(() => _error = describeError(error));
    } finally {
      setState(() => _working = false);
    }
  }

  Future<void> _saveFirstCard(CardDraft draft) async {
    final profile = _profile;
    if (profile == null) {
      return;
    }
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final card = AppScope.of(context).client.addCard(profile.id, draft);
      setState(() {
        _firstCard = card;
        _step = 4;
      });
    } catch (error) {
      setState(() => _error = describeError(error));
    } finally {
      setState(() => _working = false);
    }
  }

  Future<void> _finish({required bool tryReview}) async {
    final profile = _profile;
    if (profile == null) {
      return;
    }
    final state = AppScope.of(context);
    final card = _firstCard;
    final group = _group;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      if (tryReview && card != null && group != null) {
        final plan = state.client.buildSession(
          profile.id,
          group.id,
          cardId: card.id,
        );
        if (!mounted) {
          return;
        }
        final destination = await Navigator.of(context).push<String>(
          MaterialPageRoute(
            builder: (_) => ReviewScreen(
              plan: plan,
              explicitExtra: true,
              profile: profile,
              groupId: group.id,
            ),
          ),
        );
        goToGarden = destination == 'garden';
      }
      if (!mounted) {
        return;
      }
      await state.completeOnboarding(createdProfile: profile);
      if (goToGarden && mounted) {
        await Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const GardenScreen()));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = describeError(error));
      }
    } finally {
      if (mounted) {
        setState(() => _working = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _WelcomeStep(
        onNext: () => setState(() => _step = 1),
        onRestoreBackup: _restoreFromBackup,
        onJoinLibrary: () => ReplicationPanel.open(context),
      ),
      _profileStep(),
      _groupStep(),
      _cardStep(),
      _doneStep(),
    ];
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: context.isCompact
                ? const EdgeInsets.fromLTRB(16, 16, 16, 24)
                : const EdgeInsets.symmetric(horizontal: 32, vertical: 36),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 700),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const SproutLogo(size: 34, showName: true),
                      const Spacer(),
                      if (_step > 0 && _step < 4)
                        Text(
                          '${_step.clamp(1, 3)} / 3',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                    ],
                  ),
                  const SizedBox(height: 28),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: KeyedSubtree(
                      key: ValueKey(_step),
                      child: pages[_step],
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 18),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFEFEA),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.info_outline_rounded,
                            color: SproutColors.coral,
                          ),
                          const SizedBox(width: 10),
                          Expanded(child: Text(_error!)),
                        ],
                      ),
                    ),
                  ],
                  if (_working) ...[
                    const SizedBox(height: 16),
                    const LinearProgressIndicator(minHeight: 2),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _profileStep() {
    return SoftCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('先给这个档案起个名字', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 6),
          Text('昵称就好，不需要真实姓名。', style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 22),
          ProfileEditor(submitLabel: '下一步：创建分组', onSubmit: _createProfile),
        ],
      ),
    );
  }

  Widget _groupStep() {
    return _GroupStep(
      busy: _working,
      onSubmit: _createGroup,
      onBack: () => setState(() => _step = 1),
    );
  }

  Widget _cardStep() {
    final group = _group;
    if (group == null) {
      return const SizedBox.shrink();
    }
    return _FirstCardStep(
      group: group,
      mode: _profile?.mode ?? 'child',
      busy: _working,
      onSubmit: _saveFirstCard,
      onSkip: () => setState(() => _step = 4),
    );
  }

  Widget _doneStep() {
    final card = _firstCard;
    final reviewButton = card != null
        ? FilledButton.icon(
            onPressed: _working ? null : () => _finish(tryReview: true),
            icon: const Icon(Icons.play_arrow_rounded),
            label: const Text('试一次复习'),
          )
        : null;
    final homeButton = OutlinedButton(
      onPressed: _working ? null : () => _finish(tryReview: false),
      child: const Text('先看看首页'),
    );
    return SoftCard(
      padding: context.isCompact
          ? const EdgeInsets.all(20)
          : const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('第一颗种子已经种下', style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 8),
          Text(
            card == null
                ? '先记住从哪里开始，随时可以记下今天遇到的第一个单词。'
                : '「${card.term}」会在合适的时间再和你见面。一次不用记很多，3–5 个就很好。',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 24),
          if (context.isCompact)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (reviewButton != null) ...[
                  reviewButton,
                  const SizedBox(height: 10),
                ],
                homeButton,
              ],
            )
          else
            Row(
              children: [
                if (reviewButton != null) Expanded(child: reviewButton),
                if (reviewButton != null) const SizedBox(width: 12),
                Expanded(child: homeButton),
              ],
            ),
        ],
      ),
    );
  }
}

class _WelcomeStep extends StatelessWidget {
  const _WelcomeStep({required this.onNext, required this.onRestoreBackup,
    required this.onJoinLibrary});

  final VoidCallback onNext;
  final VoidCallback onRestoreBackup;
  final VoidCallback onJoinLibrary;

  @override
  Widget build(BuildContext context) {
    final start = FilledButton.icon(
      onPressed: onNext,
      icon: const Icon(Icons.arrow_forward_rounded),
      label: const Text('开始'),
    );
    final restore = OutlinedButton.icon(
      onPressed: onRestoreBackup,
      icon: const Icon(Icons.settings_backup_restore_rounded, size: 18),
      label: const Text('从备份开始'),
    );
    final join = OutlinedButton.icon(
      onPressed: onJoinLibrary,
      icon: const Icon(Icons.sync, size: 18),
      label: const Text('加入家庭词库'),
    );
    return SoftCard(
      padding: EdgeInsets.all(context.isCompact ? 22 : 36),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('🌱', style: TextStyle(fontSize: 54)),
          const SizedBox(height: 18),
          Text(
            '只记录你们真正遇到的英语单词。',
            style: Theme.of(context).textTheme.displaySmall,
          ),
          const SizedBox(height: 14),
          Text(
            '每天几分钟，看看今天到期的内容，认识一两个新词。\n'
            '没有词库，没有打卡惩罚，也不需要网络。',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 28),
          if (context.isCompact)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [start, restore, join],
            )
          else ...[
            start,
            const SizedBox(height: 12),
            Wrap(spacing: 12, runSpacing: 12, children: [restore, join]),
          ],
          const SizedBox(height: 18),
          Text(
            '词芽可以离线使用。加入家庭词库后，回到家中局域网即可同步。',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

class _GroupStep extends StatefulWidget {
  const _GroupStep({
    required this.busy,
    required this.onSubmit,
    required this.onBack,
  });

  final bool busy;
  final Future<void> Function(String name) onSubmit;
  final VoidCallback onBack;

  @override
  State<_GroupStep> createState() => _GroupStepState();
}

class _GroupStepState extends State<_GroupStep> {
  final _controller = TextEditingController(text: '英语单词');

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('创建一个学习分组', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 6),
          Text(
            '分组可以按课本、绘本或阅读来源来建。v1 只开放“英语单词”分组；以后加入汉字和词组时会各建独立分组。',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 20),
          TextField(
            contextMenuBuilder: sproutTextSelectionMenu,
            controller: _controller,
            autofocus: true,
            maxLength: 40,
            decoration: const InputDecoration(
              labelText: '分组名称',
              hintText: '例如：英语单词 · 绘本',
              counterText: '',
            ),
            onSubmitted: (value) => _submit(),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Icon(
                Icons.lock_outline_rounded,
                size: 16,
                color: SproutColors.inkSoft,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '学习类型：英语单词（创建后不可更改）',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          if (context.isCompact)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OutlinedButton(
                  onPressed: widget.onBack,
                  child: const Text('上一步'),
                ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: widget.busy ? null : _submit,
                  child: const Text('下一步：记第一个单词'),
                ),
              ],
            )
          else
            Row(
              children: [
                OutlinedButton(
                  onPressed: widget.onBack,
                  child: const Text('上一步'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: widget.busy ? null : _submit,
                    child: const Text('下一步：记第一个单词'),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isEmpty) {
      return;
    }
    widget.onSubmit(name);
  }
}

class _FirstCardStep extends StatefulWidget {
  const _FirstCardStep({
    required this.group,
    required this.mode,
    required this.busy,
    required this.onSubmit,
    required this.onSkip,
  });

  final Group group;
  final String mode;
  final bool busy;
  final Future<void> Function(CardDraft draft) onSubmit;
  final VoidCallback onSkip;

  @override
  State<_FirstCardStep> createState() => _FirstCardStepState();
}

class _FirstCardStepState extends State<_FirstCardStep> {
  final _term = TextEditingController();
  final _meaning = TextEditingController();
  String _emoji = '';
  String? _imagePath;
  bool _preparing = false;

  @override
  void dispose() {
    _term.dispose();
    _meaning.dispose();
    super.dispose();
  }

  Future<void> _pickEmoji() async {
    final emoji = await EmojiPickerSheet.show(context, selected: _emoji);
    if (emoji != null) {
      setState(() {
        _emoji = emoji;
        _imagePath = null;
      });
    }
  }

  Future<void> _pickImage() async {
    final path = await PlatformService.pickImage();
    if (path == null) {
      return;
    }
    setState(() => _preparing = true);
    try {
      final prepared = await MediaService.prepareImage(path);
      setState(() {
        _imagePath = prepared;
        _emoji = '';
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) {
        setState(() => _preparing = false);
      }
    }
  }

  void _submit() {
    final term = _term.text.trim();
    if (term.isEmpty) {
      return;
    }
    if (_meaning.text.trim().isEmpty && _emoji.isEmpty && _imagePath == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('再填一个中文释义，或选一张图片/表情')));
      return;
    }
    widget.onSubmit(
      CardDraft(
        groupId: widget.group.id,
        term: term,
        meaningZh: _meaning.text.trim(),
        imageEmoji: _emoji,
        imageSourcePath: _imagePath,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('记下第一个单词', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 6),
          Text(
            '从今天读过的绘本、课文或文章里选一个。',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 20),
          TextField(
            contextMenuBuilder: sproutTextSelectionMenu,
            controller: _term,
            autofocus: true,
            maxLength: 100,
            decoration: const InputDecoration(
              labelText: '英语单词',
              hintText: '例如：penguin',
              counterText: '',
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            contextMenuBuilder: sproutTextSelectionMenu,
            controller: _meaning,
            maxLength: 500,
            decoration: const InputDecoration(
              labelText: '中文释义（或选一个表情/图片）',
              hintText: '例如：企鹅',
              counterText: '',
            ),
          ),
          const SizedBox(height: 12),
          if (context.isCompact)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OutlinedButton.icon(
                  onPressed: _preparing ? null : _pickEmoji,
                  icon: const Text('🙂'),
                  label: Text(_emoji.isEmpty ? '选表情' : '表情 $_emoji'),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _preparing ? null : _pickImage,
                  icon: const Icon(Icons.image_outlined, size: 20),
                  label: const Text('从文件选择'),
                ),
              ],
            )
          else
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _preparing ? null : _pickEmoji,
                  icon: const Text('🙂'),
                  label: Text(_emoji.isEmpty ? '选表情' : '表情 $_emoji'),
                ),
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: _preparing ? null : _pickImage,
                  icon: const Icon(Icons.image_outlined, size: 20),
                  label: const Text('从文件选择'),
                ),
              ],
            ),
          if (_preparing) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(minHeight: 2),
          ],
          if (_imagePath != null) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Image.file(
                File(_imagePath!),
                height: 120,
                fit: BoxFit.cover,
              ),
            ),
          ],
          const SizedBox(height: 24),
          if (context.isCompact)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OutlinedButton(
                  onPressed: widget.onSkip,
                  child: const Text('先跳过'),
                ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: widget.busy ? null : _submit,
                  child: const Text('保存'),
                ),
              ],
            )
          else
            Row(
              children: [
                TextButton(onPressed: widget.onSkip, child: const Text('先跳过')),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    onPressed: widget.busy ? null : _submit,
                    child: const Text('保存'),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
