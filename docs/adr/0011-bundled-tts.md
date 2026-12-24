# ADR 0011：内置 Piper/LibriTTS-R 离线语音，替代系统 TTS

- 状态：已采用（v1.6.1）
- 日期：2026-11-29

## 背景

v1.6.0 的 Android 发音走系统 `TextToSpeech`，只接受已安装的离线英文 voice。实际设备上这不可靠：

- 测试机 Xiaomi 2106118C（Android 14）的默认引擎是 `com.xiaomi.mibrain.speech`，`TtsService` 存在，但第三方 App 调用时初始化回调不返回、`voices=0`；
- 中文 ROM 常缺少 Google Speech Services，用户不一定能装或愿意装；
- 词卡需要任意英文单词的即时发音，网络 TTS 又违背离线承诺。

可选方案：

1. 继续依赖系统引擎，引导用户安装 Google/eSpeak NG；
2. 内置 Pico TTS（SVOX，Apache-2.0），几 MB，但 2009 年音质、偏机械；
3. 内置神经网络 TTS：sherpa-onnx（Apache-2.0）+ Piper VITS 模型；
4. 首次下载模型，保持 APK 体积。

## 决策

采用第 3 种：**sherpa-onnx 1.13.2（static-link AAR）+ Piper `en_US-libritts_r-medium` int8 音色**，固定使用 sid 4 女声。

- 运行时：`sherpa-onnx-static-link-onnxruntime-1.13.2.aar`，只保留 arm64-v8a；x86_64 留给模拟器构建。
- 音色：LibriTTS-R 数据集是 **CC BY 4.0**，可随包分发，需在「关于」页署名；不使用 `lessac`（Blizzard research-only、禁止分发）、`ryan`（CC BY-NC-SA）等受限音色。
- 语速：`speed=0.85`，并在合成前给没有标点的单词补句号，避免孤立单词尾音被吞。
- 资产：ONNX 21 MB + tokens + 精简后的 espeak-ng 英文数据（约 1 MB），共约 22 MB；espeak 数据首次启动复制到 `filesDir/tts/`，模型通过 `AssetManager` 读取。
- `TtsBridge` 的 JNI 方法签名保持不变（`isAvailable` / `synthesize`），内部改为 `OfflineTts.generate()` + `GeneratedAudio.save()`，输出 WAV。核心、同步协议和电视播放不用改。
- 启动时后台预加载；LibriTTS-R 首次安装后冷加载约 56 秒（一次性），之后约 2–3 秒；单词合成在百毫秒级（Xiaomi 2106118C）。
- 发布 APK 只含 arm64；`WORDSPROUT_ABIS=arm64-v8a,x86_64` 可构建模拟器包。

## 理由

- 任意英文单词可读，无需网络、无需用户安装引擎；音质明显优于 Pico/eSpeak。
- 运行时和音色的许可都允许随包分发；LibriTTS-R 是从 Lessac medium 微调而来，听感接近用户偏好的 Lessac，但许可允许分发。
- 继续使用 WAV + 平台 provider 的既有抽象，核心/电视协议零改动。
- UI 和核心的语音缓存都带音色/模型版本；换音色后不会复用旧 WAV（v1.6.1 修复）。
- 只发 arm64 后 APK 为 100.7 MB，比 v1.6.0 的 94.4 MB 多约 6 MB（因为不再打包 x86_64 与 32 位库）。

## 代价

- 首次安装后的第一次引擎加载很慢（约 56 秒），期间发音不可用；之后 2–3 秒。已在启动时后台预加载，后续可评估把模型复制到 `filesDir` 或改用 ONNX Runtime Mobile 缩短。
- APK 增加约 19 MB 资产和 22 MB 原生库；不再支持 x86_64 真机/模拟器，模拟器需单独构建。
- 语音是固定单音色（LibriTTS-R sid 4 女声），暂不提供语速/音色选择。
- 需要随包维护 `LICENSE-sherpa-onnx.txt`、LibriTTS-R 模型卡和 CC BY 4.0 署名；「关于」页已列出。
- 仍需真机验证长文本、连续合成和电视端 WAV 播放；当前只验证了单词与短句。
