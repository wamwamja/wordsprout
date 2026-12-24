import 'package:flutter/material.dart';
import 'package:wordsprout_study/records.dart';

import '../models/models.dart';
import '../state/app_state.dart';

String _time(int millis) {
  if (millis <= 0) return '—';
  return DateTime.fromMillisecondsSinceEpoch(millis)
      .toString()
      .substring(0, 16);
}

Future<void> showReviewHistory(
  BuildContext context,
  Profile profile,
  String id,
  String term,
) async {
  try {
    final logs = AppScope.of(context).client
        .cardHistory(profile.id, id, limit: 100);
    final reverted = logs.where((log) => log.isReverted).length;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$term 的复习历史',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (reverted > 0) Text('共 ${logs.length} 条 · 其中 $reverted 条已撤销'),
              const SizedBox(height: 12),
              if (logs.isEmpty)
                const Text('还没有复习记录。')
              else
                Flexible(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 480),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: logs.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final log = logs[index];
                        final state = log.isReverted
                            ? '已撤销'
                            : !log.applied
                            ? '仅记历史'
                            : '${log.stateBefore} → ${log.stateAfter}';
                        final lines = [
                          _time(log.reviewedAt),
                          if (log.recallMs != null)
                            '回忆 ${durationLabel(log.recallMs!)}',
                          if (log.answerMs != null)
                            '核对 ${durationLabel(log.answerMs!)}',
                          if (log.applied)
                            '下次 ${_time(log.dueAfter)}'
                          else
                            '不计入有效评分',
                        ];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text(
                            '${ratingLabel(log.rating, child: profile.isChild)} · $state',
                            style: log.isReverted
                                ? const TextStyle(
                                    decoration: TextDecoration.lineThrough,
                                  )
                                : null,
                          ),
                          subtitle: Text(lines.join(' · ')),
                        );
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(describeError(e))));
    }
  }
}
