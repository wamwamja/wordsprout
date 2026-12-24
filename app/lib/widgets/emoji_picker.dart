import 'package:flutter/material.dart';

import '../theme/theme.dart';

const _emojiGroups = <String, List<String>>{
  '动物': ['🐧', '🐱', '🐶', '🦊', '🐻', '🐰', '🐼', '🦁', '🐯', '🐮', '🐷', '🐸', '🐵', '🐔', '🦆', '🦉', '🐟', '🐳', '🐬', '🐙', '🦋', '🐝', '🐢', '🦕'],
  '食物': ['🍎', '🍌', '🍓', '🍇', '🍊', '🍋', '🍉', '🍑', '🍒', '🥕', '🌽', '🍞', '🧀', '🥚', '🍚', '🍜', '🍰', '🍪', '🍦', '🍫', '🥛', '☕', '🍵', '🍯'],
  '交通': ['🚗', '🚕', '🚌', '🚑', '🚒', '🚲', '🛴', '🚂', '✈️', '🚀', '⛵', '🚢', '🚁', '🚜', '🛵', '🚓', '🏍️', '🛺', '🚉', '🛸'],
  '日常': ['🏠', '🛏️', '🪑', '🚪', '🪟', '💡', '📚', '✏️', '🎒', '👟', '👕', '🧦', '🧸', '🎈', '🎁', '🔑', '⌚', '📱', '🖥️', '🧹'],
  '自然': ['🌳', '🌲', '🌴', '🌵', '🌻', '🌷', '🌹', '🍀', '🍁', '🌧️', '⛅', '🌞', '🌙', '⭐', '🌈', '❄️', '🔥', '🌊', '⛰️', '🌍'],
  '人物': ['👦', '👧', '👨', '👩', '👴', '👵', '👶', '🧑‍🏫', '🧑‍🍳', '🧑‍⚕️', '🧑‍🚀', '🧑‍🎨', '👮', '🧑‍🌾', '🤹', '🏃', '🧘', '👏', '🤝', '❤️'],
};

class EmojiPickerSheet extends StatefulWidget {
  const EmojiPickerSheet({super.key, this.selected});

  final String? selected;

  static Future<String?> show(BuildContext context, {String? selected}) {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (context) => EmojiPickerSheet(selected: selected),
    );
  }

  @override
  State<EmojiPickerSheet> createState() => _EmojiPickerSheetState();
}

class _EmojiPickerSheetState extends State<EmojiPickerSheet> {
  String _group = _emojiGroups.keys.first;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 18, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('选一个表情', style: Theme.of(context).textTheme.titleLarge),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 38,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _emojiGroups.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final name = _emojiGroups.keys.elementAt(index);
                  return ChoiceChip(
                    label: Text(name),
                    selected: _group == name,
                    onSelected: (_) => setState(() => _group = name),
                  );
                },
              ),
            ),
            const SizedBox(height: 14),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 300),
              child: GridView.builder(
                shrinkWrap: true,
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 66,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                ),
                itemCount: _emojiGroups[_group]!.length,
                itemBuilder: (context, index) {
                  final emoji = _emojiGroups[_group]![index];
                  final selected = emoji == widget.selected;
                  return InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => Navigator.of(context).pop(emoji),
                    child: Container(
                      decoration: BoxDecoration(
                        color: selected
                            ? SproutColors.leafWash
                            : Colors.white.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: selected
                              ? SproutColors.leaf
                              : SproutColors.border,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Text(emoji, style: const TextStyle(fontSize: 30)),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
