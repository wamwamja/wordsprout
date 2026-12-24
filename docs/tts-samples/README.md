# 离线 TTS 试听样例

当前 Android 手机采用 [Piper LibriTTS-R medium int8，sid 4](../adr/0011-bundled-tts.md)。本目录保留历史选型资料，试听文件不进入安装包。

完整样例念同一组词（penguin / apple / moon / elephant / "What is this?"），用于比较
离线语音方案。样例由 macOS 上的同等模型/引擎生成，手机上实际播放为 WAV。

## 直接对比“penguin”的发音

`piper-vs-pico-compare.m4a` 按以下顺序，每段之间静音 0.6 秒：

1. Pico（SVOX，16 kHz）
2. Piper LJSpeech medium int8（v1.6.1 早期音色，现已替换，22.05 kHz）
3. Piper LJSpeech high int8
4. Piper LJSpeech high int8，`length_scale=1.35` + 句号（更慢、更完整）
5. Piper Lessac medium（非 int8，音质参考；数据集为 Blizzard 非商用许可）
6. Piper Lessac medium，`length_scale=1.3` + 句号
7. Piper LibriTTS-R medium int8（CC BY 4.0，sid 0）

## 完整词表样例

- `pico-demo.m4a`：SVOX Pico TTS（AOSP / Apache-2.0，`ihuguet/picotts` 源码构建）。
  体积小、发音清楚，但明显更机械。
- `piper-ljspeech-medium-int8-demo.m4a`：v1.6.1 初版的 Piper LJSpeech medium int8（已由 LibriTTS-R 取代）。
- `piper-ljspeech-high-int8-demo.m4a`：更高质量模型，体积约 +10 MB。
- `piper-kristin-medium-int8-demo.m4a`：LibriVox 公共领域音色。
- `piper-lessac-medium-demo.m4a`：自然度通常最好，但数据集是非商用许可，不适合随包分发。

## 许可

- Pico/SVOX：Apache-2.0。
- sherpa-onnx：Apache-2.0。
- Piper LJSpeech / Kristin：public domain。
- Piper LibriTTS-R：CC BY 4.0（需署名）。
- Piper Lessac：Blizzard 2013 许可（非商用），仅作试听参考。

## Kokoro-82M（int8，en v0.19）

- `kokoro-voices-penguin.m4a`：sid 0–10 依次念 “penguin.”，每段间隔 0.7 秒。
- `kokoro-0-demo.m4a` / `-1` / `-3` / `-4`：四个女声的完整词表样例。
- 模型：`kokoro-int8-en-v0_19`，24 kHz，Apache-2.0；int8 ONNX 约 128 MB，
  voices.bin 5.5 MB，英文发音词典 6 MB，espeak 数据可精简到约 1 MB。
- 试听为 Mac 上 int8 模型、2 线程生成；Mac 上 RTF 约 0.75–1.5，手机上预计更慢。

## LibriTTS-R 重新生成（int8，慢速 + 句号）

同一组词（penguin / apple / moon / elephant / "What is this?"），`length_scale=1.2`，
单词后加句号，音量归一：

- `libritts-r-penguin-montage.m4a`：sid 0、4、9 依次念 "penguin."，间隔 0.8 秒。
- `libritts-r-sid0-demo.m4a`：sid 0（女声，基频约 179 Hz）
- `libritts-r-sid4-demo.m4a`：sid 4（女声，基频约 185 Hz）
- `libritts-r-sid9-demo.m4a`：sid 9（女声，基频约 215 Hz）

音色数据集为 LibriTTS-R（CC BY 4.0，可分发，需署名）；int8 模型约 21 MB。
