import 'dart:convert';
import 'dart:io';

import 'app_storage.dart';
import 'batch_store.dart';
import 'errors.dart';
import 'file_utils.dart';
import 'models.dart';
import 'pending_store.dart';

/// hosts.json 的多主机读写，以及旧 config.json 的一次性迁移。
///
/// 降级规则：文件缺失、为空、损坏都返回“没有主机”，让 UI 回到配对页；
/// 绝不因为本地配置损坏而崩溃。旧 config.json 能解析时迁移为单主机 book，
/// 并顺手删除旧文件，避免移除所有主机后又被旧配置“复活”。
class HostStore {
  HostStore(this.storage);

  final AppStorage storage;
  final SerialExecutor _executor = SerialExecutor();

  /// 最近一次 [load] 的非致命提示（旧配置迁移、文件损坏、旧主机缺 id）。
  String? lastWarning;

  Future<HostBook> load() => _executor.run(_loadUnlocked);

  Future<HostBook> _loadUnlocked() async {
    String? warning;
    var hostsFilePresent = false;

    String hostText;
    try {
      hostText = await readTextIfExists(storage.hostsFile);
    } on StorageException {
      hostText = '';
      warning = '读取本机主机列表失败，请重新配对。';
    }
    hostsFilePresent = hostText.trim().isNotEmpty;

    if (hostsFilePresent) {
      try {
        final decoded = jsonDecode(hostText);
        if (decoded is! Map) {
          throw const FormatException('hosts 不是 JSON 对象');
        }
        final book = HostBook.fromJson(decoded.cast<String, dynamic>());
        if (book.hosts.isNotEmpty) {
          lastWarning = warning;
          return book;
        }
        warning = '本机主机列表为空，需要重新配对。';
      } on Object {
        warning = '本机保存的主机列表已损坏，需要重新配对。';
      }
    }

    final legacy = await _loadLegacyConfigUnlocked();
    if (legacy != null) {
      final host = legacy.desktopDeviceId.trim().isEmpty
          ? legacy.copyWith(desktopDeviceId: legacy.hostId)
          : legacy;
      final normalized = host.copyWith(
        lastUsedAtMs: host.lastUsedAtMs ?? host.pairedAtMs,
        lastSeenAtMs: host.lastSeenAtMs,
        needsRepair: false,
      );
      final book = HostBook(
        hosts: <TvConfig>[normalized],
        activeHostId: normalized.hostId,
      );
      await _saveUnlocked(book);
      await _deleteLegacyConfigUnlocked();
      lastWarning = hostsFilePresent
          ? '主机列表曾损坏，已从旧版配对信息恢复。'
          : legacy.desktopDeviceId.trim().isEmpty
          ? '已从旧版配对信息迁移。主机缺少广播身份，建议重新配对一次。'
          : '已从旧版配对信息迁移。';
      return book;
    }

    lastWarning = warning;
    return HostBook.empty();
  }

  Future<TvConfig?> _loadLegacyConfigUnlocked() async {
    String text;
    try {
      text = await readTextIfExists(storage.configFile);
    } on StorageException {
      return null;
    }
    if (text.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) {
        throw const FormatException('config 不是 JSON 对象');
      }
      return TvConfig.fromJson(decoded.cast<String, dynamic>());
    } on Object {
      return null;
    }
  }

  Future<void> save(HostBook book) => _executor.run(() => _saveUnlocked(book));

  Future<void> _saveUnlocked(HostBook book) async {
    await storage.ensure();
    await writeStringAtomic(
      storage.hostsFile,
      const JsonEncoder.withIndent('  ').convert(book.toJson()),
    );
  }

  /// 配对成功后调用：新主机追加并设为 active，同 id 的修复替换旧条目。
  Future<HostBook> savePaired(TvConfig host, {int? usedAtMs}) {
    return _executor.run(() async {
      final book = await _loadUnlocked();
      book.upsert(host, usedAtMs: usedAtMs, activate: true);
      await _saveUnlocked(book);
      lastWarning = null;
      return book;
    });
  }

  Future<HostBook> setActive(String hostId, {int? usedAtMs}) {
    return _executor.run(() async {
      final book = await _loadUnlocked();
      book.setActive(hostId, usedAtMs: usedAtMs);
      await _saveUnlocked(book);
      return book;
    });
  }

  Future<HostBook> markNeedsRepair(String hostId, {bool needsRepair = true}) {
    return _executor.run(() async {
      final book = await _loadUnlocked();
      if (book.markNeedsRepair(hostId, needsRepair: needsRepair)) {
        await _saveUnlocked(book);
      }
      return book;
    });
  }

  /// 移除主机并从电视上删除它的 token（随条目删除）、缓存批次和 pending 评分。
  /// 主机端的“已配对电视”记录不在这里处理。
  Future<HostBook> removeHost(String hostId) {
    return _executor.run(() async {
      final book = await _loadUnlocked();
      if (book.remove(hostId)) {
        await _saveUnlocked(book);
        await _deleteHostDataUnlocked(hostId);
      }
      return book;
    });
  }

  Future<void> _deleteHostDataUnlocked(String hostId) async {
    try {
      await PendingStore(storage).removeForHost(hostId);
    } on Object {
      // pending 文件损坏/不可写时无法按主机拆分；删除主机仍应继续。
    }
    try {
      await BatchStore(storage, hostId: hostId).clear();
    } on Object {
      // 缓存删不掉不影响主机列表已经更新。
    }
  }

  Future<bool> exists() => storage.hostsFile.exists();

  Future<void> clear() {
    return _executor.run(() async {
      await _deleteLegacyConfigUnlocked();
      if (await storage.hostsFile.exists()) {
        await storage.hostsFile.delete();
      }
    });
  }

  Future<void> _deleteLegacyConfigUnlocked() async {
    try {
      if (await storage.configFile.exists()) {
        await storage.configFile.delete();
      }
    } on FileSystemException {
      // 迁移已经写入 hosts.json，旧文件删不掉也无妨。
    }
  }
}
