import 'dart:collection';
import 'dart:convert';

import 'app_storage.dart';
import 'errors.dart';
import 'file_utils.dart';
import 'json_utils.dart';
import 'models.dart';

/// pending/events.json 中的一条记录。协议上传时需要按租约分组，所以本地
/// 文件在事件字段之外多存一个 `lease_id`；v1.6 起还记录 `host_id`，
/// 保证 A 主机的评分绝不会发给 B 主机。
class PendingReview {
  const PendingReview({
    required this.leaseId,
    required this.event,
    this.hostId = '',
  });

  final String leaseId;
  final ReviewEvent event;

  /// 主机 `desktop_device_id`。旧版事件迁移前为空字符串。
  final String hostId;

  factory PendingReview.fromJson(Map<String, dynamic> json) {
    return PendingReview(
      leaseId: requireString(json, 'lease_id'),
      hostId: optionalString(json, 'host_id') ?? '',
      event: ReviewEvent.fromJson(json),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'lease_id': leaseId,
    'host_id': hostId,
    ...event.toJson(),
  };

  PendingReview withHostId(String value) => PendingReview(
    leaseId: leaseId,
    event: event,
    hostId: value,
  );
}

/// 按发生顺序保存未确认的评分事件。
///
/// 关键约束：
/// - 追加必须先落盘，UI 才允许前进；
/// - 同一 event_id 只保留第一次出现；
/// - 只有 applied / history_only / duplicate 才移除；
/// - rejected 也移除（不再重试），但调用方需要提示用户刷新；
/// - 回传/计数/清理都按 `host_id` 过滤，避免跨主机串数据。
class PendingStore {
  PendingStore(this.storage);

  final AppStorage storage;
  final SerialExecutor _executor = SerialExecutor();

  Future<List<PendingReview>> load() => _executor.run(_loadUnlocked);

  Future<List<PendingReview>> loadForHost(String hostId) async {
    final entries = await load();
    return entries.where((item) => item.hostId == hostId).toList(growable: false);
  }

  Future<List<PendingReview>> _loadUnlocked() async {
    final text = await readTextIfExists(storage.pendingFile);
    if (text.trim().isEmpty) return <PendingReview>[];

    try {
      final decoded = jsonDecode(text);
      List<dynamic> rawEvents;
      if (decoded is Map) {
        final list = decoded['events'];
        if (list is! List) {
          throw const FormatException('events 不是数组');
        }
        rawEvents = list;
      } else if (decoded is List) {
        // 兼容早期只存事件数组的格式。
        rawEvents = decoded;
      } else {
        throw const FormatException('pending 不是 JSON 对象');
      }

      final seen = <String>{};
      final result = <PendingReview>[];
      for (final raw in rawEvents) {
        final item = PendingReview.fromJson(
          requireJsonObject(raw, 'events[]'),
        );
        if (!seen.add(item.event.eventId)) continue;
        result.add(item);
      }
      return result;
    } on FormatException catch (error) {
      throw StorageException(
        '本机待同步评分文件已损坏，请先不要复习并联系维护者。（${error.message}）',
      );
    }
  }

  Future<bool> append(PendingReview review) {
    return _executor.run(() async {
      final current = await _loadUnlocked();
      if (current.any((item) => item.event.eventId == review.event.eventId)) {
        return false;
      }
      current.add(review);
      await _writeUnlocked(current);
      return true;
    });
  }

  Future<int> removeEventIds(Set<String> eventIds) {
    return _executor.run(() async {
      if (eventIds.isEmpty) return 0;
      final current = await _loadUnlocked();
      final before = current.length;
      current.removeWhere((item) => eventIds.contains(item.event.eventId));
      final removed = before - current.length;
      if (removed > 0) {
        await _writeUnlocked(current);
      }
      return removed;
    });
  }

  /// 移除某台主机的全部待同步评分（移除主机时调用）。
  Future<int> removeForHost(String hostId) {
    return _executor.run(() async {
      final current = await _loadUnlocked();
      final before = current.length;
      current.removeWhere((item) => item.hostId == hostId);
      final removed = before - current.length;
      if (removed > 0) {
        await _writeUnlocked(current);
      }
      return removed;
    });
  }

  /// 一次性把旧版没有 host_id 的事件归到迁移后的活动主机。
  /// 已有 host_id 的事件保持不变；返回本次迁移的条数。
  Future<int> migrateLegacy(String hostId) {
    return _executor.run(() async {
      if (hostId.isEmpty) return 0;
      final current = await _loadUnlocked();
      var migrated = 0;
      final updated = <PendingReview>[];
      for (final item in current) {
        if (item.hostId.isEmpty) {
          updated.add(item.withHostId(hostId));
          migrated++;
        } else {
          updated.add(item);
        }
      }
      if (migrated > 0) {
        await _writeUnlocked(updated);
      }
      return migrated;
    });
  }

  Future<int> clear() {
    return _executor.run(() async {
      final current = await _loadUnlocked();
      await _writeUnlocked(<PendingReview>[]);
      return current.length;
    });
  }

  Future<int> clearForHost(String hostId) => removeForHost(hostId);

  Future<int> count() async => (await load()).length;

  Future<int> countForHost(String hostId) async {
    final entries = await load();
    return entries.where((item) => item.hostId == hostId).length;
  }

  /// 按租约分组，保持每条租约内的事件顺序，也保持租约首次出现的顺序。
  /// 传入 [hostId] 时只返回该主机的事件。
  Future<Map<String, List<ReviewEvent>>> groupedByLease({String? hostId}) async {
    final entries = hostId == null
        ? await load()
        : await loadForHost(hostId);
    final grouped = LinkedHashMap<String, List<ReviewEvent>>();
    for (final entry in entries) {
      grouped.putIfAbsent(entry.leaseId, () => <ReviewEvent>[]).add(entry.event);
    }
    return grouped;
  }

  /// 缓存批次恢复时，pending 里已有事件的卡也算已评分，避免重复出题。
  Future<Set<String>> cardIdsForLease(String leaseId, {String? hostId}) async {
    final entries = hostId == null
        ? await load()
        : await loadForHost(hostId);
    return entries
        .where((entry) => entry.leaseId == leaseId)
        .map((entry) => entry.event.cardId)
        .toSet();
  }

  Future<void> _writeUnlocked(List<PendingReview> entries) async {
    await storage.ensure();
    final body = <String, dynamic>{
      'version': 1,
      'events': entries.map((entry) => entry.toJson()).toList(growable: false),
    };
    await writeStringAtomic(storage.pendingFile, jsonEncode(body));
  }
}
