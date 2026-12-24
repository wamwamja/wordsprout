import 'package:flutter/material.dart';

import '../services/platform_service.dart';
import '../theme/theme.dart';
import 'layout.dart';

/// One source the phone image chooser can return. The caller performs the
/// platform call so the sheet stays free of state and easy to test.
enum ImageSourceAction { gallery, camera, clipboard, illustration }

/// Bottom-sheet source chooser for the phone card editor (plan 4.4).
///
/// Four entries: gallery, camera, clipboard and the existing illustration
/// flow. The camera entry is omitted unless the platform reports
/// `takePhoto`; tests can force it with [canTakePhoto].
class ImageSourceSheet extends StatelessWidget {
  const ImageSourceSheet({
    super.key,
    this.canTakePhoto,
    this.includeIllustration = true,
    this.busy = false,
  });

  /// Overrides the platform capability bit when non-null.
  final bool? canTakePhoto;

  /// The illustration entry is part of the phone flow; keep it configurable
  /// so the sheet is still useful in tests/other hosts without generation.
  final bool includeIllustration;

  /// Disables every action while a previous image is still being prepared.
  final bool busy;

  static Future<ImageSourceAction?> show(
    BuildContext context, {
    bool? canTakePhoto,
    bool includeIllustration = true,
    bool busy = false,
  }) {
    return showModalBottomSheet<ImageSourceAction>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final media = MediaQuery.of(sheetContext);
        return Padding(
          // Keep the sheet above an open IME (the word field may still hold
          // focus when the chooser is opened).
          padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
          child: ImageSourceSheet(
            canTakePhoto: canTakePhoto,
            includeIllustration: includeIllustration,
            busy: busy,
          ),
        );
      },
    );
  }

  bool get _showCamera =>
      canTakePhoto ?? PlatformService.capabilities['takePhoto'] == true;

  @override
  Widget build(BuildContext context) {
    final options = <_SourceOption>[
      const _SourceOption(
        action: ImageSourceAction.gallery,
        title: '相册',
        subtitle: '从手机照片里选一张',
        icon: Icons.photo_library_outlined,
      ),
      if (_showCamera)
        const _SourceOption(
          action: ImageSourceAction.camera,
          title: '拍照',
          subtitle: '打开系统相机拍一张',
          icon: Icons.photo_camera_outlined,
        ),
      const _SourceOption(
        action: ImageSourceAction.clipboard,
        title: '粘贴',
        subtitle: '粘贴剪贴板里的截图',
        icon: Icons.content_paste_rounded,
      ),
      if (includeIllustration)
        const _SourceOption(
          action: ImageSourceAction.illustration,
          title: '生成配图',
          subtitle: '按单词生成一张图',
          icon: Icons.auto_awesome_rounded,
        ),
    ];
    final media = MediaQuery.of(context);
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: media.size.height * 0.9),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('添加图片', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 4),
              Text(
                '图片和表情二选一。选好后可以预览和裁剪。',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 14),
              for (final option in options)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _SourceTile(
                    option: option,
                    enabled: !busy,
                    onTap: () => Navigator.of(context).pop(option.action),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SourceOption {
  const _SourceOption({
    required this.action,
    required this.title,
    required this.subtitle,
    required this.icon,
  });

  final ImageSourceAction action;
  final String title;
  final String subtitle;
  final IconData icon;
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({
    required this.option,
    required this.enabled,
    required this.onTap,
  });

  final _SourceOption option;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SproutColors.leafWash,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: enabled ? onTap : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: sproutMinTouch + 8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: SproutColors.surface,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    option.icon,
                    size: 22,
                    color: enabled
                        ? SproutColors.leafDark
                        : SproutColors.inkSoft,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        option.title,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        option.subtitle,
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
        ),
      ),
    );
  }
}
