import 'dart:io';

import 'package:flutter/material.dart';

import '../core/core_client.dart';
import '../models/models.dart';
import '../state/app_state.dart';
import '../theme/theme.dart';
import '../widgets/common.dart';
import '../widgets/layout.dart';
import 'card_edit_screen.dart';

/// Lists the current profile's inbox drafts. Drafts are only words captured
/// for later; they never enter the garden or the review queue until converted.
class InboxScreen extends StatefulWidget {
  const InboxScreen({super.key});

  @override
  State<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends State<InboxScreen> {
  List<InboxDraft> _drafts = const [];
  List<Group> _groups = const [];
  bool _loading = true;
  bool _working = false;
  String? _error;

  AppState get _state => AppScope.of(context);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _load();
      }
    });
  }

  Future<void> _load() async {
    final state = AppScope.of(context);
    final profile = state.profile;
    if (profile == null) {
      return;
    }
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final drafts = state.client.listInbox(profile.id);
      final groups = state.client
          .listGroups(profile.id)
          .map((summary) => summary.group)
          .where((group) => !group.isArchived)
          .toList();
      if (!mounted) {
        return;
      }
      setState(() {
        _drafts = drafts;
        _groups = groups;
        _loading = false;
      });
      await state.refreshInbox();
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = describeError(error);
        });
      }
    }
  }

  Group? _groupFor(InboxDraft draft) {
    final id = draft.groupId;
    if (id == null) {
      return null;
    }
    for (final group in _groups) {
      if (group.id == id) {
        return group;
      }
    }
    return null;
  }

  String _groupName(String? id) {
    if (id == null) {
      return '还没有建议分组';
    }
    for (final group in _groups) {
      if (group.id == id) {
        return '建议分组：${group.name}';
      }
    }
    return '建议分组已不可用';
  }

  String _formatTime(int millis) {
    if (millis <= 0) {
      return '';
    }
    final date = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} '
        '${two(date.hour)}:${two(date.minute)}';
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _continueDraft(InboxDraft draft) async {
    if (_working) {
      return;
    }
    final state = _state;
    final profile = state.profile;
    if (profile == null) {
      return;
    }
    final result = await Navigator.of(context).push<CardEditResult>(
      MaterialPageRoute(
        builder: (_) => CardEditScreen(
          profile: profile,
          group: _groupFor(draft),
          draft: draft,
        ),
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    await _load();
    if (!mounted) {
      return;
    }
    if (result.card != null) {
      await state.refreshAfterCardChange();
      if (!mounted) {
        return;
      }
      _snack('已保存为卡片「${result.card!.term}」');
    } else if (result.savedToInbox) {
      _snack('草稿已更新');
    }
  }

  Future<void> _convertDraft(InboxDraft draft) async {
    if (_working) {
      return;
    }
    if (_groups.isEmpty) {
      _snack('先在首页建一个分组，再把草稿保存为卡片');
      return;
    }
    final state = _state;
    final profile = state.profile;
    if (profile == null) {
      return;
    }
    String? initial = draft.groupId;
    if (initial == null || !_groups.any((group) => group.id == initial)) {
      initial = _groups.length == 1 ? _groups.first.id : null;
    }
    final groupId = await showDialog<String>(
      context: context,
      builder: (_) => _ConvertDraftDialog(
        term: draft.term,
        groups: _groups,
        initialGroupId: initial,
      ),
    );
    if (groupId == null || !mounted) {
      return;
    }
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final card = state.client.convertInboxDraft(
        profile.id,
        draft.id,
        groupId,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _drafts = _drafts.where((item) => item.id != draft.id).toList();
        _working = false;
      });
      await state.refreshAfterCardChange();
      if (!mounted) {
        return;
      }
      _snack('已保存为卡片「${card.term}」');
    } on CoreException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _working = false);
      if (error.isDuplicate) {
        await _showDuplicate(draft, error);
      } else {
        setState(() => _error = describeError(error));
        _snack(error.message);
      }
      await _load();
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _working = false;
        _error = describeError(error);
      });
    }
  }

  Future<void> _showDuplicate(InboxDraft draft, CoreException error) async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('目标分组里已经有这个词了'),
        content: Text('${error.message}\n\n草稿还留在收件箱，可以换一个分组再试，或直接删除。'),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('好'),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteDraft(InboxDraft draft) async {
    if (_working) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这条草稿？'),
        content: Text('「${draft.term}」还没有保存为卡片，删除后无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SproutColors.danger),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final state = _state;
    final profile = state.profile;
    if (profile == null) {
      return;
    }
    setState(() => _working = true);
    try {
      state.client.deleteInboxDraft(profile.id, draft.id);
      if (!mounted) {
        return;
      }
      setState(() {
        _drafts = _drafts.where((item) => item.id != draft.id).toList();
        _working = false;
      });
      await state.refreshInbox();
      if (!mounted) {
        return;
      }
      _snack('已删除草稿「${draft.term}」');
    } catch (error) {
      if (mounted) {
        setState(() {
          _working = false;
          _error = describeError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final count = _drafts.length;
    final compact = context.isCompact;
    final gutter = compact ? 16.0 : 28.0;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          count > 0 ? '生词收件箱 · $count' : '生词收件箱',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 4),
                  child: Text(
                    '先记下遇到的单词，之后再补释义、图片和分组。草稿不会出现在花园或复习里。',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: EdgeInsets.fromLTRB(gutter, 6, gutter, 0),
                    child: Text(
                      _error!,
                      style: const TextStyle(color: SproutColors.danger),
                    ),
                  ),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _drafts.isEmpty
                      ? const EmptyHint(
                          emoji: '📥',
                          title: '收件箱是空的',
                          body:
                              '在「记一个」里填上单词后点「存到收件箱」，'
                              '之后再慢慢补全就好。',
                        )
                      : ListView.builder(
                          padding: EdgeInsets.fromLTRB(
                            gutter,
                            12,
                            gutter,
                            compact ? 24 : 32,
                          ),
                          itemCount: _drafts.length,
                          itemBuilder: (context, index) {
                            final draft = _drafts[index];
                            return _InboxRow(
                              draft: draft,
                              working: _working,
                              groupLabel: _groupName(draft.groupId),
                              createdLabel: _formatTime(draft.createdAt),
                              onContinue: () => _continueDraft(draft),
                              onConvert: () => _convertDraft(draft),
                              onDelete: () => _deleteDraft(draft),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InboxRow extends StatelessWidget {
  const _InboxRow({
    required this.draft,
    required this.working,
    required this.groupLabel,
    required this.createdLabel,
    required this.onContinue,
    required this.onConvert,
    required this.onDelete,
  });

  final InboxDraft draft;
  final bool working;
  final String groupLabel;
  final String createdLabel;
  final VoidCallback onContinue;
  final VoidCallback onConvert;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final compact = context.isCompact;
    final continueButton = TextButton(
      onPressed: working ? null : onContinue,
      child: const Text('继续补全'),
    );
    final deleteButton = TextButton(
      onPressed: working ? null : onDelete,
      style: TextButton.styleFrom(foregroundColor: SproutColors.danger),
      child: const Text('删除'),
    );
    final convertButton = OutlinedButton(
      onPressed: working ? null : onConvert,
      child: const Text('保存为卡片'),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: SproutColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: SproutColors.border),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _thumb(context),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                draft.term,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (draft.reading.isNotEmpty)
                              compact
                                  ? Flexible(
                                      child: Text(
                                        draft.reading,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.right,
                                        style: const TextStyle(
                                          color: SproutColors.inkSoft,
                                          fontSize: 13,
                                        ),
                                      ),
                                    )
                                  : Text(
                                      draft.reading,
                                      style: const TextStyle(
                                        color: SproutColors.inkSoft,
                                        fontSize: 13,
                                      ),
                                    ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          draft.meaningZh.isNotEmpty
                              ? draft.meaningZh
                              : (draft.hasImage ? '已经有图片，还缺中文释义' : '还没填释义或图片'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            _hint(context, Icons.folder_outlined, groupLabel),
                            if (createdLabel.isNotEmpty)
                              _hint(
                                context,
                                Icons.schedule_rounded,
                                '创建于 $createdLabel',
                              ),
                            if (draft.imageMissing || draft.audioMissing)
                              _hint(
                                context,
                                Icons.error_outline_rounded,
                                '有媒体文件不见了，打开补全时请重新选择',
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (compact)
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 4,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [continueButton, deleteButton, convertButton],
                )
              else
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    continueButton,
                    const SizedBox(width: 4),
                    deleteButton,
                    const SizedBox(width: 8),
                    convertButton,
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _hint(BuildContext context, IconData icon, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: SproutColors.inkSoft),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
      ],
    );
  }

  Widget _thumb(BuildContext context) {
    Widget content;
    final emoji = draft.imageEmoji;
    final imagePath = draft.imageAbsolutePath;
    if (imagePath != null && !draft.imageMissing) {
      content = Image.file(
        File(imagePath),
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _emojiOrLetter(context),
      );
    } else if (imagePath != null && draft.imageMissing) {
      content = const Icon(
        Icons.broken_image_outlined,
        color: SproutColors.inkSoft,
        size: 26,
      );
    } else if (emoji != null && emoji.isNotEmpty) {
      content = Text(emoji, style: const TextStyle(fontSize: 30));
    } else {
      content = _emojiOrLetter(context);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: Container(
        width: 64,
        height: 64,
        color: SproutColors.leafWash,
        alignment: Alignment.center,
        child: content,
      ),
    );
  }

  Widget _emojiOrLetter(BuildContext context) {
    final term = draft.term;
    return Text(
      term.isEmpty ? '🌱' : term.substring(0, 1).toUpperCase(),
      style: const TextStyle(
        fontSize: 26,
        fontWeight: FontWeight.w700,
        color: SproutColors.leafDark,
      ),
    );
  }
}

class _ConvertDraftDialog extends StatefulWidget {
  const _ConvertDraftDialog({
    required this.term,
    required this.groups,
    this.initialGroupId,
  });

  final String term;
  final List<Group> groups;
  final String? initialGroupId;

  @override
  State<_ConvertDraftDialog> createState() => _ConvertDraftDialogState();
}

class _ConvertDraftDialogState extends State<_ConvertDraftDialog> {
  late String? _groupId = widget.initialGroupId;

  @override
  Widget build(BuildContext context) {
    final selected = _groupId;
    return AlertDialog(
      title: Text('把「${widget.term}」保存为卡片'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '选一个分组。保存后草稿会变成正式卡片，开始按复习计划出现。',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final group in widget.groups)
                  ChoiceChip(
                    label: Text(group.name),
                    selected: selected == group.id,
                    onSelected: (_) => setState(() => _groupId = group.id),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: selected == null
              ? null
              : () => Navigator.of(context).pop(selected),
          child: const Text('保存为卡片'),
        ),
      ],
    );
  }
}
