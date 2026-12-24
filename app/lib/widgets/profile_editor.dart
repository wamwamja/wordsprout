import 'package:flutter/material.dart';

import '../theme/theme.dart';

class ProfileDraft {
  const ProfileDraft({
    required this.name,
    required this.avatar,
    required this.mode,
  });

  final String name;
  final String avatar;
  final String mode;
}

class ProfileEditor extends StatefulWidget {
  const ProfileEditor({
    super.key,
    this.initial,
    this.submitLabel = '创建档案',
    required this.onSubmit,
    this.showCancel = false,
  });

  final ProfileDraft? initial;
  final String submitLabel;
  final Future<void> Function(ProfileDraft draft) onSubmit;
  final bool showCancel;

  @override
  State<ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<ProfileEditor> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late String _avatar;
  late String _mode;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.initial?.name ?? '');
    _avatar = widget.initial?.avatar ?? avatarChoices.first;
    _mode = widget.initial?.mode ?? 'child';
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSubmit(ProfileDraft(
        name: _name.text.trim(),
        avatar: _avatar,
        mode: _mode,
      ));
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

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            contextMenuBuilder: sproutTextSelectionMenu,
            controller: _name,
            autofocus: true,
            maxLength: 40,
            decoration: const InputDecoration(
              labelText: '昵称',
              hintText: '例如：小满',
              counterText: '',
            ),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return '请填写昵称';
              }
              return null;
            },
          ),
          const SizedBox(height: 22),
          Text('选一个头像', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: avatarChoices.map((emoji) {
              final selected = emoji == _avatar;
              return InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => setState(() => _avatar = emoji),
                child: Container(
                  width: 52,
                  height: 52,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: selected ? SproutColors.leafWash : Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: selected ? SproutColors.leaf : SproutColors.border,
                      width: selected ? 2 : 1,
                    ),
                  ),
                  child: Text(emoji, style: const TextStyle(fontSize: 26)),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 22),
          Text('你打算怎么用？', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _ModeCard(
                  selected: _mode == 'child',
                  emoji: '🧸',
                  title: '陪孩子学',
                  subtitle: '看图说词 · 两键评分\n每日 2 个新条目',
                  onTap: () => setState(() => _mode = 'child'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _ModeCard(
                  selected: _mode == 'adult',
                  emoji: '📖',
                  title: '我自己学',
                  subtitle: '看词回忆 · 四档评分\n每日 5 个新条目',
                  onTap: () => setState(() => _mode = 'adult'),
                ),
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Text(_error!, style: const TextStyle(color: SproutColors.danger)),
          ],
          const SizedBox(height: 24),
          Row(
            children: [
              if (widget.showCancel) ...[
                OutlinedButton(
                  onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: FilledButton(
                  onPressed: _saving ? null : _submit,
                  child: _saving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(widget.submitLabel),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    required this.selected,
    required this.emoji,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final bool selected;
  final String emoji;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: selected ? SproutColors.leafWash : Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected ? SproutColors.leaf : SproutColors.border,
            width: selected ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 28)),
            const SizedBox(height: 8),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(subtitle, style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }
}
