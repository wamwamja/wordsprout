import 'dart:convert';
import 'dart:io';

import 'app_storage.dart';
import 'errors.dart';
import 'file_utils.dart';
import 'models.dart';

/// 当前租约与卡片，用于断网继续复习。
///
/// v1.6 起缓存按主机隔离：`cache/hosts/<host_id>/batch.json`。
/// 仍保留旧 `cache/batch.json` 作为迁移来源和测试/旧数据的读取回退。
class BatchStore {
  BatchStore(this.storage, {this.hostId});

  final AppStorage storage;

  /// 为空时使用旧版全局路径（兼容旧调用方与测试）。
  final String? hostId;

  final SerialExecutor _executor = SerialExecutor();

  bool get isHostScoped => hostId != null;

  File get _primaryFile =>
      hostId == null ? storage.legacyBatchFile : storage.batchFileForHost(hostId!);

  File get file => _primaryFile;

  List<File> get _readCandidates => hostId == null
      ? <File>[_primaryFile]
      : <File>[_primaryFile, storage.legacyBatchFile];

  Future<CachedBatch?> load() => _executor.run(_loadUnlocked);

  Future<CachedBatch?> _loadUnlocked() async {
    for (final candidate in _readCandidates) {
      final text = await readTextIfExists(candidate);
      if (text.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(text);
        if (decoded is! Map) {
          throw const FormatException('batch 不是 JSON 对象');
        }
        return CachedBatch.fromJson(decoded.cast<String, dynamic>());
      } on FormatException catch (error) {
        throw StorageException('本机缓存批次已损坏，请重新开始一批。（${error.message}）');
      }
    }
    return null;
  }

  Future<void> save(CachedBatch batch) {
    return _executor.run(() async {
      await storage.ensure();
      await writeStringAtomic(
        _primaryFile,
        jsonEncode(batch.toJson()),
      );
    });
  }

  /// 评分事件先写入 pending，再调用这里；崩溃后最多重放，不会丢评分。
  Future<CachedBatch?> markRated(String cardId) {
    return _executor.run(() async {
      final current = await _loadUnlocked();
      if (current == null) return null;
      if (current.ratedCardIds.contains(cardId)) return current;
      final updated = current.copyWith(
        ratedCardIds: {...current.ratedCardIds, cardId},
      );
      await writeStringAtomic(_primaryFile, jsonEncode(updated.toJson()));
      return updated;
    });
  }

  Future<void> clear() {
    return _executor.run(() async {
      if (await _primaryFile.exists()) {
        await _primaryFile.delete();
      }
      if (isHostScoped && await storage.legacyBatchFile.exists()) {
        await storage.legacyBatchFile.delete();
      }
    });
  }

  /// 把旧版全局批次移到当前主机的路径；解析失败留给后续 load 报错，
  /// 迁移本身不阻塞启动。返回是否发生了移动。
  Future<bool> migrateLegacy() {
    return _executor.run(() async {
      if (hostId == null) return false;
      final legacy = storage.legacyBatchFile;
      if (!await legacy.exists()) return false;
      final primary = _primaryFile;
      if (await primary.exists()) {
        // 主机自己的批次已经存在，旧全局文件是迁移残留。
        await legacy.delete();
        return false;
      }
      final text = await legacy.readAsString();
      await writeStringAtomic(primary, text);
      await legacy.delete();
      return true;
    });
  }

  Future<int> remainingCount() async {
    final batch = await load();
    return batch?.remainingCards.length ?? 0;
  }
}
