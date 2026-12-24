# Android 手机客户端验证记录

> **历史验证**　以下结果覆盖 v1.6.0 至 v1.6.3，测试主机地址已替换为示例地址。当前 APK 的签名和升级方法见[项目首页](../README.md)。

## v1.6.3 局域网同步真机验证

2026-12-13 使用 Mac 客户端、Xiaomi 2106118C（Android 14）和 Windows x64 词库同步服务器验证。测试使用同一家庭词库中的临时词条。

| 场景 | 观察结果 |
| --- | --- |
| 双向增量 | Mac 和 Android 各新增一条词，另一端收到词名和释义。 |
| 离线冲突 | 两端离线修改同一条词的释义。依次恢复 Mac 和 Android 连接后，Android 显示本机和服务器两个版本。选择保留本机版本后，两端都显示 Android 的释义。 |
| 恢复 Wi-Fi 后自动同步 | Android 离线保存释义并切到后台，恢复 Wi-Fi 约 18 秒后重开词芽。重开约 30 秒后将 Mac 词芽切到前台查看，已显示新释义。两端全程未点「立即同步」。 |
| 清理 | 临时词条的删除已同步，两个设备的活动列表和归档均无残留。 |

## v1.6.0–v1.6.2 验证记录

> 状态：v1.6.2 共享开关已在 Xiaomi 2106118C（Android 14）真机复核；警告关闭为自动化验证
>
> 首轮真机：Xiaomi 2106118C（Android 14）已完成
>
> 日期：2026-11-29
>
> 环境：macOS 26，Flutter 3.50.1 / Dart 3.14，JDK 21（Android Studio JBR），
> Android SDK platform 36 + build-tools 36.0.0，NDK 28.2.13676358

## 1. 已完成的自动化验证

### 核心与 NDK 交叉编译

```bash
./scripts/build/android_core.sh
```

| 检查 | 结果 |
| --- | --- |
| `arm64-v8a` 构建 | 通过，`libwordsprout.so` 3.4 MiB（已 strip） |
| `x86_64` 构建（模拟器） | 通过，3.6 MiB（已 strip） |
| `ANDROID_STL=c++_static` | 通过，无 `libc++_shared.so` 依赖 |
| 16 KB 页对齐 | 通过；所有 `LOAD` 段 `Align = 0x4000` |
| JNI 导出 | `Java_com_wordsprout_android_CoreHost_nativeOpenCore/nativeCloseCore/nativeVersion`、`Java_com_wordsprout_android_TtsBridge_nativeInitTts` |
| 动态依赖 | `liblog.so`、`libm.so`、`libdl.so`、`libc.so` |
| 离线词典 asset | `resources/ecdict/ecdict.sqlite`（32 MiB）复制到 APK asset，`noCompress` |

```bash
./scripts/build/android.sh
```

| 检查 | 结果 |
| --- | --- |
| Flutter Release APK | 通过，`app/build/app/outputs/flutter-apk/app-release.apk`（100.7 MB，arm64 + 词典 + 内置 LibriTTS-R） |
| `zipalign -c -P 16 -v 4` | 通过 |
| 签名 | 当前为 debug 签名（本机未配置 `app/android/key.properties`）；正式发布前必须换成正式 keystore |
| `dist/WordSprout-1.6.2-android.apk` | 已产出（约 100.7 MB），`zipalign -c -P 16` 与 `apksigner verify` 通过，含 arm64 核心、32 MiB 词典和 22 MB 离线语音资产 |
| `dist/WordSprout-TV-1.6.2.apk` | 已产出（约 44 MB） |
| `dist/WordSprout-1.6.2-macos.zip` | 已产出（约 36 MB，含 82 MB `.app`） |

### 主机侧单元/集成测试

| 命令 | 结果 |
| --- | --- |
| `./build/tests/wordsprout_tests` | 91 个用例、2552 个断言全部通过 |
| `cd app && flutter test` | 106 个用例全部通过 |
| `cd app && flutter analyze` | 0 error / 0 warning（57 条 info，均为既有 `material.dart` 弃用等） |
| `cd tv && flutter test` | 39 个用例全部通过 |
| `cd tv && flutter build apk --release` | 通过，`app-release.apk` 46.1 MB |
| macOS Release 构建 | 通过，`wordsprout.app` 86.0 MB（含 ECDICT 32 MiB） |

手机布局新增测试覆盖：360×800、411×891、800×1280、textScale 1.3 的首页/复习/录卡/花园/
家长区/引导/档案/恢复/收件箱/听写/裁剪，断言无 RenderFlex 溢出、关键按钮可点、复习四档
2×2、录卡底部保存栏、花园两列网格与主机切换。

新增覆盖：语音 provider 的扩展名/MIME（WAV）、`app.setDeviceName` 校验、恢复后身份重置
（新 `device_id`、默认设备名、关闭共享、清空电视配对）、CoreHost 单句柄（由 C ABI 测试
间接覆盖）。JNI 与 Kotlin 平台层已在 Xiaomi 2106118C / Android 14 上完成首轮真机冒烟
（第 2 节）；相机、录音、SAF、TTS 发音等仍未覆盖。

## 2. 真机冒烟（2026-11-29）

设备：Xiaomi 2106118C（odin），Android 14 / SDK 34，arm64-v8a，1080×2400（360 dp 宽），
99 GB 可用空间。通过无线调试 `adb pair` + `adb connect` 安装 `WordSprout-1.6.2-android.apk`。

| 项目 | 结果 |
| --- | --- |
| 无线调试配对/安装 | 通过（`adb pair` 6 位码、`adb install -r`） |
| 首次启动 | 通过；onboarding 正常渲染，360 dp 无横向溢出 |
| 核心与数据库 | 通过；创建档案 Test、分组「英语单词」、卡片 penguin 并重启 App 后仍在 |
| 离线词典 | 通过；录入 penguin → 查词返回「n. 企鹅…」和音标，底部面板回填 |
| 主页共享开关（v1.6.2） | 真机通过：图标亮时点按变灰，`TvHostService` 消失、`192.0.2.5:47820` 连接失败；重启 App 后仍保持灰色暂停；再点恢复后 HTTP 返回 401、前台服务重新出现 |
| 恢复提示关闭（v1.6.2） | 自动化通过：关闭后 `last_warning` 清空，刷新/重启不再出现；备份页提示也可关闭（真机未构造恢复场景） |
| 内置离线 TTS（v1.6.1） | 通过；sherpa-onnx + Piper LibriTTS-R（sid 4，0.85x）引擎加载约 2 秒（首次安装冷加载约 56 秒），`apple.` 合成 191 ms / 14848 样本，输出 22050 Hz WAV；不再依赖系统语音引擎 |
| 复习 | 通过；沉浸式隐藏状态栏，两键「再想想/记住了」、批末小结、退出后状态栏恢复 |
| 录卡返回保护 | 通过；输入未保存内容后按系统返回，弹出「放弃这张卡？」（此前会静默丢弃，已修复） |
| 电视共享开关 | 通过；打开后显示「正在监听 192.0.2.5:47820」，通知权限弹窗、前台服务 `isForeground=true`、通知 id 4101 |
| UDP 主机广播 | 通过；Mac 在 47830 收到每 2 秒一条 `wordsprout-host`，含 device id、名称、端口 |
| 主机改名 | 通过；改为 TestPhone 并保存后，下一包广播立即带新名字，无需重启 |
| 局域网 HTTP | 通过；Mac 访问 `http://192.0.2.5:47820/v1/ping` 返回 401（未配对 token），说明服务已监听 |
| R8 与 JNI | 首版 Release 崩溃：R8 移除了只被 JNI 引用的 `TtsBridge.isAvailable/synthesize`。已加 `proguard-rules.pro` 保留规则并复测 |

首轮未覆盖：系统相机、录音、GIF、裁剪、SAF 备份导出/导入、锁屏 30 分钟与断网、
电视实机配对/多主机、正式签名。该机默认的 `com.xiaomi.mibrain.speech` 对第三方 App
不返回 voice；v1.6.1 已改用内置 sherpa-onnx + Piper LibriTTS-R，单词合成实测 191 ms。

## 3. 待真机/模拟器验收

以下项目仍未全部完成（截至 2026-11-29 的 Xiaomi 2106118C / Android 14 冒烟）。已勾选项
有真机证据，其余仍需补测；16 KB 页与 Android 8/10/15 机型没有设备可测。

### 安装与启动

- [x] Android 14 真机全新安装（本次有 Mac/同一 Wi-Fi；离线安装、Android 8/10/15 未测）
- [ ] 首次启动复制词典（目标 < 8 秒），冷启动（非首次）< 3 秒
- [ ] 16 KB 页模拟器/真机可安装并 `dlopen` 核心
- [x] 建档案/分组/卡片，杀进程后数据保留（force-stop 与覆盖安装后均在）

### 平台能力

- [ ] 相册选图、系统相机拍照（方向、取消、无相机 App）、粘贴截图、裁剪、GIF
- [ ] 录音（最长 10 秒、拒绝麦克风后仍可保存）、播放
- [ ] SAF 导出 ZIP、导入备份、导入快照、磁盘满/超大文件
- [ ] 生图 Key 写入 Keystore；卸载重装不残留；备份中无 Key
- [ ] 通知权限拒绝时电视共享仍可运行并提示（本次选择「始终允许」）
- [x] 内置英文 TTS：引擎加载、单词合成（147 ms）、无网络；TV 播放 WAV 待真机配对后补测

### 电视共享

- [ ] 手机 + TV 同 Wi-Fi，6 位码配对，一批 8 张图卡/录音/GIF/合成语音
- [ ] 锁屏、切后台、划掉任务 30 分钟，TV 继续复习
- [ ] 断网继续缓存批次，恢复后按顺序回传，重复事件不重复计分
- [ ] 手机进程被杀后服务 `START_STICKY` 重启，TV 无需重新配对
- [ ] 手机 IP 变化后广播更新地址；AP 隔离时手动重新配对
- [ ] 三台主机（两台手机 + Mac）切换，pending 与批次不串
- [x] 主机改名后下一包广播立即更新；空/超长/控制字符由核心校验（C++ 测试覆盖），电视列表实测待补

### 手机 UI

- [x] 360 dp 真机无横向溢出（onboarding/首页/复习/录卡/家长区目视）；411/800 dp 与 textScale 1.3 仅自动化覆盖
- [x] 复习进入沉浸模式并在退出后恢复状态栏；录卡返回确认（听写与复习返回确认待补真机手势）
- [x] 边到边与 IME 避让在录卡/查词中正常；挖孔顶部为黑色安全区（Android 14 MIUI）
- [ ] macOS 920+ 布局无回归

### 数据与发布

- [ ] 导入 macOS v1.5.1 完整备份（多档案、图片、录音、GIF）后卡片/媒体数一致
- [ ] 恢复后 `device_id` 重置、共享关闭、电视重新配对一次即可用
- [ ] 手机导出的 ZIP 在 macOS 恢复；两端后续各自独立
- [ ] 200 MB 媒体备份不 OOM；失败保留旧数据
- [ ] 正式 keystore 签名 + 覆盖安装升级 + `apksigner verify`

## 4. 复现命令

```bash
# 核心主机测试
./scripts/build/core.sh

# Android 核心 + APK
./scripts/build/android_core.sh
./scripts/build/android.sh

# Flutter 测试
cd app && ../.tooling/flutter-sdk/bin/flutter test
cd tv && ../.tooling/flutter-sdk/bin/flutter test
```
