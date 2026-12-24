import 'package:flutter/services.dart';

/// 音频播放与屏幕常亮桥接。Kotlin 侧用 MediaPlayer 实现。
abstract class TvAudio {
  Future<void> play(String path);

  Future<void> stop();

  Future<void> setKeepScreenOn(bool enabled);
}

class MethodChannelAudio implements TvAudio {
  const MethodChannelAudio();

  static const MethodChannel _channel = MethodChannel('com.wordsprout.tv/audio');

  @override
  Future<void> play(String path) async {
    try {
      await _channel.invokeMethod<void>('play', <String, dynamic>{'path': path});
    } on MissingPluginException {
      // 测试或非 Android 环境：静默降级，不影响复习。
    } on PlatformException {
      // 音频文件损坏/解码失败时不要崩溃。
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      // 忽略。
    } on PlatformException {
      // 忽略。
    }
  }

  @override
  Future<void> setKeepScreenOn(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setKeepScreenOn', <String, dynamic>{
        'enabled': enabled,
      });
    } on MissingPluginException {
      // 忽略。
    } on PlatformException {
      // 忽略。
    }
  }
}

class NoopAudio implements TvAudio {
  const NoopAudio();

  @override
  Future<void> play(String path) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}
}
