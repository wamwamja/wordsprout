import 'dart:io';

import 'package:flutter/services.dart';

import 'file_utils.dart';

/// TV 本地目录布局（v1.6 多主机）：
///
/// ```
/// wordsprout_tv/
///   hosts.json                        多主机 + active
///   config.json                       旧版单主机配置（仅用于迁移）
///   cache/hosts/<host_id>/batch.json  每台主机各自的缓存批次
///   cache/batch.json                  旧版单主机批次（仅用于迁移/回退）
///   cache/media/{sha256}              媒体按 sha256 全局共享
///   pending/events.json               按事件记录 host_id
/// ```
class AppStorage {
  AppStorage(this.root);

  factory AppStorage.fromDirectory(Directory directory) =>
      AppStorage(directory);

  final Directory root;

  String get rootPath => root.path;
  File get hostsFile => File(joinPath(rootPath, const ['hosts.json']));
  File get configFile => File(joinPath(rootPath, const ['config.json']));

  Directory get cacheDirectory =>
      Directory(joinPath(rootPath, const ['cache']));

  Directory get hostsCacheDirectory =>
      Directory(joinPath(rootPath, const ['cache', 'hosts']));

  Directory get mediaDirectory =>
      Directory(joinPath(rootPath, const ['cache', 'media']));

  /// v1.5 及更早的全局批次文件；新代码只把它当作迁移来源/回退路径。
  File get legacyBatchFile =>
      File(joinPath(rootPath, const ['cache', 'batch.json']));

  /// 兼容旧调用方：等同于 [legacyBatchFile]。
  File get batchFile => legacyBatchFile;

  Directory batchDirectoryForHost(String hostId) => Directory(
    joinPath(hostsCacheDirectory.path, [
      sanitizePathSegment(hostId),
    ]),
  );

  File batchFileForHost(String hostId) => File(
    joinPath(batchDirectoryForHost(hostId).path, const ['batch.json']),
  );

  Directory get pendingDirectory =>
      Directory(joinPath(rootPath, const ['pending']));

  File get pendingFile =>
      File(joinPath(rootPath, const ['pending', 'events.json']));

  Future<void> ensure() async {
    await root.create(recursive: true);
    await cacheDirectory.create(recursive: true);
    await hostsCacheDirectory.create(recursive: true);
    await mediaDirectory.create(recursive: true);
    await pendingDirectory.create(recursive: true);
  }

  static const MethodChannel _platform =
      MethodChannel('com.wordsprout.tv/platform');

  /// Android 上通过 Kotlin 读取应用文档目录（filesDir）。
  /// 桌面/测试环境退回临时目录，确保业务层仍然可用。
  static Future<AppStorage> resolve() async {
    String? documentsPath;
    try {
      documentsPath = await _platform.invokeMethod<String>('getDocumentsDir');
    } on MissingPluginException {
      documentsPath = null;
    } on PlatformException {
      documentsPath = null;
    }
    final base = documentsPath ??
        Platform.environment['WORDSPROUT_TV_HOME'] ??
        Directory.systemTemp.path;
    final storage = AppStorage(Directory(joinPath(base, const ['wordsprout_tv'])));
    await storage.ensure();
    return storage;
  }
}
