import 'dart:io';

import 'package:flutter/services.dart';

import 'library_broadcast_discovery.dart';

/// Native capabilities exposed by each supported platform.
/// Keeping these in one channel avoids extra Flutter plugins and lets the app
/// run offline with only system frameworks.
class PlatformService {
  PlatformService._();

  static const MethodChannel _channel = MethodChannel('wordsprout/platform');

  /// Capability bits reported once at startup. A missing method must never
  /// disable every later call (v1.6 fixes the old one-way `_available` flag).
  /// Defaults are available synchronously so tests and macOS never need a
  /// platform round-trip before the first frame. Android refines them from the
  /// Kotlin channel once at startup.
  static Map<String, dynamic> _capabilities = <String, dynamic>{
    if (Platform.isMacOS) ...{
      'platform': 'macos',
      'pickImage': true,
      'clipboardImage': true,
      'saveExport': true,
      'recording': true,
      'secretStore': true,
      'tvHost': 'background',
      'openDataFolder': true,
    } else if (Platform.isWindows) ...{
      'platform': 'windows',
      'pickImage': true,
      'clipboardImage': true,
      'saveExport': true,
      'recording': true,
      'secretStore': true,
      'tvHost': 'background',
      'openDataFolder': true,
    } else if (Platform.isAndroid) ...{
      'platform': 'android',
    } else ...{
      'platform': 'unknown',
    },
  };

  static Future<void> initialize() async {
    if (!Platform.isAndroid) {
      // macOS uses the built-in defaults above; the host tests never touch a
      // platform channel while bootstrapping.
      return;
    }
    try {
      final value = await _channel.invokeMethod<Map<Object?, Object?>>(
          'capabilities');
      if (value != null) {
        _capabilities = value.map((key, value) => MapEntry('$key', value));
      }
    } on MissingPluginException {
      // Keep the android defaults; individual calls still work.
    } on PlatformException {
      // Keep the defaults.
    }
  }

  static Map<String, dynamic> get capabilities => _capabilities;

  static bool get isAndroid => Platform.isAndroid;
  static bool get isWindows => Platform.isWindows;

  static String get platformName {
    final value = _capabilities['platform'];
    return value is String ? value : (Platform.isMacOS ? 'macos' : 'unknown');
  }

  static String get credentialStoreName => switch (platformName) {
    'windows' => 'Windows 凭据管理器',
    'macos' => 'macOS 钥匙串',
    'android' => 'Android 加密存储（使用 Android Keystore）',
    _ => '本机安全存储',
  };

  static String get illustrationKeyPrivacy =>
      'API Key 只保存在本机的 $credentialStoreName 中，不会进入数据库、完整备份或日志。';

  static String get offlineSpeechName => switch (platformName) {
    'windows' => 'Windows 系统语音（SAPI）',
    'macos' => 'macOS 系统语音',
    'android' => 'sherpa-onnx + Piper LibriTTS-R（Apache-2.0 / CC BY 4.0）',
    _ => '本机离线语音',
  };

  static bool supports(String capability) => _capabilities[capability] == true;

  static Future<T?> _invoke<T>(String method,
      [Map<String, dynamic>? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Unlike [_invoke], this reports platform failures to the caller. Secrets
  /// need that distinction: "no key yet" and "the Keychain refused" must not
  /// look the same in the settings UI.
  static Future<T?> _invokeStrict<T>(String method,
      [Map<String, dynamic>? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      throw const PlatformServiceException('当前系统不支持这个操作');
    } on PlatformException catch (error) {
      throw PlatformServiceException(error.message ?? '密钥存储操作失败');
    }
  }

  static Future<String?> pickImage() => _invoke<String>('pickImage');

  /// Returns a temporary PNG path when the clipboard currently holds an image.
  static Future<String?> readClipboardImage() =>
      _invoke<String>('readClipboardImage');

  static Future<String?> pickAudio() => _invoke<String>('pickAudio');

  static Future<String?> pickBackupFile() =>
      _invoke<String>('pickBackupFile');

  static Future<String?> pickSnapshotFile() =>
      _invoke<String>('pickSnapshotFile');

  static Future<List<Map<String, dynamic>>> discoverSyncHosts() async {
    if (Platform.isWindows) {
      final adapters = await _invokeStrict<List<Object?>>('lanAdapters');
      return discoverLibraryBroadcast(
        (adapters ?? const []).whereType<Map<Object?, Object?>>(),
      );
    }
    final services = await _invokeStrict<List<Object?>>('discoverSyncHosts');
    return (services ?? const []).map((entry) =>
        Map<String, dynamic>.from(entry as Map)).toList();
  }

  static Future<String?> pickSyncInvitation() => _invoke<String>('pickSyncInvitation');

  static Future<String?> chooseExportPath(String suggestedName) =>
      _invoke<String>('chooseExportPath', {'suggestedName': suggestedName});

  static Future<void> openPath(String path) async {
    await _invoke<void>('openPath', {'path': path});
  }

  static Future<bool> startRecording() async {
    final result = await _invoke<bool>('startRecording');
    return result ?? false;
  }

  static Future<String?> stopRecording() =>
      _invoke<String>('stopRecording');

  static Future<void> playAudio(String path) async {
    await _invoke<void>('playAudio', {'path': path});
  }

  static Future<void> speak(String text) async {
    await _invoke<void>('speak', {'text': text});
  }

  static Future<void> stopAudio() async {
    await _invoke<void>('stopAudio');
  }

  /// Items in the operating system credential store. [account] names the secret
  /// (for example the illustration provider) and is not itself sensitive.
  static Future<String?> readSecret(String account) =>
      _invokeStrict<String>('keychainRead', {'account': account});

  static Future<bool> saveSecret(String account, String value) async {
    final result = await _invokeStrict<bool>(
        'keychainSave', {'account': account, 'value': value});
    return result ?? false;
  }

  static Future<bool> deleteSecret(String account) async {
    final result =
        await _invokeStrict<bool>('keychainDelete', {'account': account});
    return result ?? false;
  }

  static bool get isMacOS => Platform.isMacOS;

  // ---- v1.6 Android host methods -----------------------------------------

  /// Opens (or reuses) the process-wide core owned by Kotlin and returns the
  /// attach information. macOS returns null and lets Dart open the core.
  static Future<Map<String, dynamic>?> acquireCore() async {
    final value = await _invokeStrict<Map<Object?, Object?>>('acquireCore');
    if (value == null) {
      return null;
    }
    return value.map((key, value) => MapEntry('$key', value));
  }

  static Future<String?> deviceName() => _invoke<String>('deviceName');

  static Future<String?> takePhoto() => _invoke<String>('takePhoto');

  /// Android needs a second step to stream a finished ZIP into the SAF URI the
  /// user picked; macOS writes directly to the chosen path.
  static Future<bool> commitExport(String path) async {
    final result = await _invoke<bool>('commitExport', {'path': path});
    return result ?? false;
  }

  static Future<bool> requestNotificationPermission() async {
    final result = await _invoke<bool>('notificationPermission');
    return result ?? false;
  }

  static Future<void> startTvHost() async {
    await _invoke<void>('startTvHost');
  }

  static Future<void> stopTvHost() async {
    await _invoke<void>('stopTvHost');
  }

  /// background | foreground | none
  static Future<String> tvHostMode() async {
    final mode = await _invoke<String>('tvHostMode');
    return mode ?? 'background';
  }

  static Future<Map<String, dynamic>?> wifiInfo() async {
    final value = await _invoke<Map<Object?, Object?>>('wifiInfo');
    if (value == null) {
      return null;
    }
    return value.map((key, value) => MapEntry('$key', value));
  }

  /// Keeps the screen awake during review; Android-only, safe elsewhere.
  static Future<void> setKeepScreenOn(bool on) async {
    await _invoke<void>('setKeepScreenOn', {'on': on});
  }
}

class PlatformServiceException implements Exception {
  const PlatformServiceException(this.message);

  final String message;

  @override
  String toString() => message;
}
