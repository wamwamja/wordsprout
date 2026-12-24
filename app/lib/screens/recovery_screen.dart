import 'package:flutter/material.dart';

import '../services/platform_service.dart';
import '../state/app_state.dart';
import '../theme/theme.dart';
import '../widgets/common.dart';
import '../widgets/layout.dart';
import '../widgets/sprout_logo.dart';

/// Shown when the core cannot open the user database (corrupt file, failed
/// migration or a newer schema). The rest of the app cannot work in that state,
/// so this screen offers the two recovery paths from product design 6.8:
/// the newest automatic snapshot, or a user-selected ZIP backup.
class RecoveryScreen extends StatelessWidget {
  const RecoveryScreen({super.key});

  Future<void> _restoreBackupFile(BuildContext context) async {
    final state = AppScope.of(context);
    final path = await PlatformService.pickBackupFile();
    if (path == null || path.isEmpty) {
      return;
    }
    await state.recoverFromBackupFile(path);
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final root = state.info?.dataRoot ?? '';
    final text = Theme.of(context).textTheme;
    final compact = context.isCompact;
    final openFolder = TextButton(
      onPressed: root.isEmpty ? null : () => PlatformService.openPath(root),
      child: const Text('打开数据文件夹'),
    );
    final retry = TextButton(
      onPressed: state.busy ? null : state.bootstrap,
      child: const Text('再试一次'),
    );
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: compact ? context.pagePadding : const EdgeInsets.all(32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: SproutLogo(size: 72)),
                  const SizedBox(height: 20),
                  Text(
                    '数据暂时打不开',
                    textAlign: TextAlign.center,
                    style: text.headlineMedium,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    state.recoveryReason.isEmpty
                        ? '本机数据库无法读取。'
                        : state.recoveryReason,
                    textAlign: TextAlign.center,
                    style: text.bodyMedium,
                  ),
                  const SizedBox(height: 20),
                  SoftCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('可以这样找回', style: text.titleMedium),
                        const SizedBox(height: 8),
                        Text(
                          '先试最近的自动快照。也可以选择之前导出的 ZIP 备份。'
                          '恢复会用备份整体替换本机数据；替换前不会改动当前目录，'
                          '失败时仍保留原数据。',
                          style: text.bodyMedium,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: state.busy
                        ? null
                        : state.recoverFromLatestSnapshot,
                    child: const Text('从最近的自动快照恢复'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: state.busy
                        ? null
                        : () => _restoreBackupFile(context),
                    child: const Text('从备份文件恢复…'),
                  ),
                  const SizedBox(height: 6),
                  if (compact)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!PlatformService.isAndroid) openFolder,
                        retry,
                      ],
                    )
                  else
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (!PlatformService.isAndroid) ...[
                          openFolder,
                          const SizedBox(width: 8),
                        ],
                        retry,
                      ],
                    ),
                  if (state.recoveryNotice.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: SproutColors.sun.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        state.recoveryNotice,
                        textAlign: TextAlign.center,
                        style: text.bodySmall,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
