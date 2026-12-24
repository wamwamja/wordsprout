# ADR 0008：Android TTS 通过 JNI 生成 WAV，协议按 MIME 放宽

- 状态：已采用（v1.6）
- 日期：2026-11-29

> 更新：WAV 传输约定仍适用。Android 从 v1.6.1 起采用[内置离线语音](0011-bundled-tts.md)，下文的系统语音引擎是历史实现。

## 背景

macOS 用 `/usr/bin/say` 生成 AAC/M4A，核心把语音缓存写成 `.m4a` 并把 `audio/mp4` 写进电视协议。Android 没有 `say`，只有 `TextToSpeech.synthesizeToFile`，产物是 WAV。v1.6 要求 Android 也能作为电视主机，电视端要能播放这些语音。

可选做法：

1. 在 Android 侧把 WAV 转成 AAC（引入编码器或 ffmpeg）；
2. 让核心的语音缓存格式由平台 provider 决定，协议发送真实 MIME，电视按内容解码；
3. 不生成语音，只使用录音。

## 决策

采用第 2 种：

- `SpeechProvider` 增加 `extension` 与 `mime` 字段；macOS 填 `.m4a` / `audio/mp4`，Android 填 `.wav` / `audio/wav`。
- `Core::ensure_speech` 用 provider 的扩展名命名文件、用 provider 的 MIME 写入 `speech_mime`；缓存键包含 MIME，切换平台不会把旧容器当成新格式返回。
- Android 的 provider 在 `speech_android.cpp`，通过 `android_tts.h` 调用 JNI；JNI 侧缓存 JavaVM 与 `TtsBridge` 的方法 ID，在同步服务线程上按需 `AttachCurrentThread`。
- Kotlin `TtsBridge` 只接受已安装、非网络的英文 voice；`synthesizeToFile` 用 `UtteranceProgressListener` 等待完成，最多 8 秒；失败、超时或无 voice 都返回 false，核心按“没有语音”继续生成批次，不阻塞复习。
- 电视端协议 URL 不变（`/v1/media/<card>/speech`），只新增/放宽 MIME；TV 的 `MediaPlayer.setDataSource` 按文件内容解码，缓存仍按 sha256 命名。

## 理由

- 避免在 APK 里引入第二套音频编码器和额外的许可证/体积；系统 TTS 的输出格式由平台保证。
- 协议本来就传 MIME，放宽它是向后兼容的扩展：旧电视只认识 `audio/mp4`，但旧电视不会连接 Android 主机；Android 主机只服务新版电视。
- 失败时降级为“无合成语音”而不是让整批复习失败，符合离线优先和“录音永远可用”。

## 代价

- Android 语音缓存比 AAC 大（WAV），需要继续按 sha256 缓存并随媒体清理。
- `synthesizeToFile` 的完成回调依赖 OEM 实现；8 秒超时是保守值，慢设备上首包可能变慢。
- 没有本地英文 voice 的设备（部分精简 ROM）不能提供合成语音，只能依赖录音；UI 需要说明。
