# v1.6.0：独立 Android 客户端规划

> **历史规划**　文中的平台路线图和验收进度记录了当时的安排。当前支持的平台见[项目首页](../README.md)，构建步骤见[脚本指南](../scripts/README.md)。

> 状态：v1.6.0 实现完成，v1.6.1 内置离线 TTS 与 v1.6.2 主页共享开关/提示修复已完成；首轮真机冒烟通过，剩余真机项待补测
>
> 日期：2026-11-28（规划）· 2026-11-29（实施更新）
>
> 范围：与 macOS 同等地位的独立 Android 客户端、手机作为电视共享主机，以及为 v1.7 Windows / v1.8 iOS 预留的共享层边界

## 0. 结论摘要

**可以移植，且不需要重写核心。** 现有 C++ 核心、SQLite、调度器、媒体、备份和局域网协议大约 90% 可直接复用；真正要新增的是 Android 构建与平台层、手机界面适配、Android TTS，以及“手机在后台继续做电视主机”的生命周期设计。

- 推荐路线：**一套 Flutter 代码 + 新增 Android target**，不 fork 桌面 UI，也不另起一个手机 App。
- 产品定位：**Android 与 macOS 是两个独立、同等地位的客户端**，不是遥控配件；各自有本地数据库，各自都能当电视共享主机，不要求另一端在场。v1.7 做 Windows、v1.8 做 iOS，复用同一套核心和 UI 边界。
- 推荐架构：**Kotlin 持有核心句柄（JNI 打开），Dart 通过句柄地址附着**；电视共享由轻量前台服务保活，不让 Flutter 引擎承担后台服务。
- 推荐格式：Android TTS 生成 **WAV**，核心的语音媒体格式从“固定 AAC/M4A”改为“由平台 provider 提供扩展名 + MIME”；电视端用 `MediaPlayer` 按文件内容播放，协议 URL 不变。
- 数据关系：**两端各自独立**；完整备份 ZIP 只用于复制/搬迁/换机，v1.6.0 不做 Mac 与手机之间的实时同步或自动合并。导入备份是**整库替换**，不是合并。
- 电视：**记住多台已配对主机并可在电视上切换**；同一时间只有一台主机在服务，适合多个家人共用一台电视。
- 交互：手机采用**全屏页面 + 边到边**，不做底部导航；复习/听写进入沉浸模式，保留系统返回手势。
- 推荐发布：**离线侧载 APK**（正式签名，词典随包），不先上架应用商店。
- 路线图：v1.7 Windows（含电视主机）、v1.8 iOS（仅前台电视主机）；v1.6 不为它们实现功能，但共享层不能写死 Android/macOS 假设。

**规模估算：约 100–110 人日**（单人全职约 20–22 周；两名开发并行约 12–15 周，另加设备验收）。手机 UI 适配约 30 人日，电视多主机约 15–20 人日，是两块最大成本；C++ 移植本身不是瓶颈。

**最大的五个风险：** Android TTS 的格式/延迟、后台保活与厂商杀进程、360–420 dp 下的固定宽度布局、电视多主机切换与待同步评分归属、超大备份 ZIP 的内存占用（“独立双端”被误解为自动同步/合并紧随其后）。

---

## 1. 目标与非目标

### 1.1 目标

v1.6.0 交付一个可以单独安装、单独使用的 Android 手机客户端，完整覆盖 macOS v1.5.1 的能力：

- **与 macOS 同等地位**：独立数据库、独立档案、独立电视共享主机；不依赖 Mac，也不是 Mac 的遥控端；
- 首次启动、创建/选择档案、儿童/成人模式、分组；
- 录入、编辑、删除、复制卡片、生词收件箱、**拍照录卡**；
- 图片/表情/GIF、录音、裁剪、离线词典（英→中、中→英）、生图；
- 儿童两键、成人四档复习、撤销上一张、随机听写、记忆花园浏览；
- 每日快照、完整备份导出/预检/恢复、媒体清理、危险操作；
- 局域网电视共享：手机自己作为主机，电视配对后拉取批次、缓存、离线复习、回传评分；
- 电视记住多台主机（Mac 和/或家人的手机），可在电视上切换；每台主机的待同步评分、批次和 token 分开保存；
- 全屏页面 + 边到边，复习/听写沉浸式，保留返回手势；
- 离线侧载 APK，32 MB 离线词典随包，不依赖应用商店或首次下载；
- 可选地把 macOS 的完整备份导入手机做复制/换机；导入后两端各自独立演进；
- 手机没有 Mac 时也能完成以上全部流程。

### 1.2 非目标（v1.6.0 明确不做）

- iOS、Windows、Web 的实现（v1.6 只预留架构边界，见 3.6）；
- Mac 与手机之间的实时同步、自动合并、共享账号（只做备份文件复制/迁移）；
- 投屏/镜像；电视共享是局域网主机模式：Mac 和手机各自都能当主机，电视记住多台但同一时间只有一台在服务；
- 应用商店上架与 Play Asset Delivery；
- 平板专属布局、横屏专属布局（会保持可用，但不做专门设计）；
- 电视端四档成人评分、电视端录入；
- 系统分享目标接收图片（可作为 v1.6.1 候补）；
- 手机作为电视客户端（手机只做主机，不做被共享端）。

> 投屏/镜像已确认不在范围内；Android 是完整客户端，不是把手机画面投到电视。

### 1.3 关键假设

- 目标设备是 Android 8.0+（API 26+）的手机，arm64-v8a；模拟器用 x86_64。
- 手机与电视在同一个 Wi-Fi/局域网，路由器未开启客户端隔离。
- Android 与 macOS 各自持有本地数据，互不依赖；电视可以记住多台主机，但同一时间只有一台处于活动状态。
- 电视端协议 v1 保持主体不变；v1.6.0 增加“主机在线广播 + 多主机列表”扩展，配对 API 兼容旧主机。
- 安装与词典完全离线：APK 侧载，词典随包；生图需要用户自备网络和 API，是可选功能。TTS 只使用系统已安装的离线英文 voice；没有时不影响安装和复习，只是没有合成语音，可改用录音。
- v1.6.0 统一版本号：macOS 1.6.0、Android 1.6.0、Android TV 1.6.0。
- iOS/Windows 不在 v1.6.0 交付：Windows 计划 v1.7、iOS 计划 v1.8。共享层不得写死 Android/macOS 假设，后续复用核心和大部分 Flutter UI。

---

## 2. 现状与复用边界

| 层 | 现状 | Android 处理 | 复用度 |
| --- | --- | --- | --- |
| 领域/调度/校验 | C++20，纯逻辑，Catch2 覆盖 | 不变 | ~100% |
| SQLite/仓储/迁移 | 自带 amalgamation，WAL，路径注入 | 交叉编译进 `.so`，数据目录用 `filesDir` | ~100% |
| 媒体/哈希/缩略图 | 核心只收路径，存相对路径 | SAF 选择后先复制到缓存再传路径 | ~100% |
| 备份/ZIP/快照/恢复 | 核心实现，路径输入输出 | 导出到缓存再写 SAF；导入先复制到缓存 | ~95%，需加内存保护 |
| 局域网 HTTP 服务 | C++ POSIX socket/poll，已实现配对、租约、回传 | 可编译；需要接口排序、前台服务保活 | ~90% |
| 平台朗读 | macOS `/usr/bin/say`，Android 无 provider | 新增 JNI + Android `TextToSpeech`，WAV | 新写 |
| C ABI | JSON 命令，单 handle 互斥锁 | 基本不变；新增 JNI 打开/关闭和少量策略命令 | ~95% |
| Flutter 模型/FFI/状态 | `core_client.dart`、`app_state.dart` 等 | 除库加载、数据目录、句柄附着外基本不变 | ~90% |
| Flutter 界面 | 11,333 行，桌面优先，只有花园一个 950 px 断点 | 需要宽度类、手机布局、对话框改底部面板 | ~60% |
| 平台通道 | 一个 `wordsprout/platform`，仅 Swift 实现 | 同通道名新增 Kotlin 实现，加能力位 | 新写 |
| 多平台边界 | 当前只有 macOS / Android TV；Windows、iOS 计划中 | 平台能力接口 + 宽度类 + 共享 Dart；Windows/iOS 后续实现 | 本版预留 |
| Android TV 客户端 | 只读复习端，单主机配置 | 多主机存储/切换、主机在线发现、pending 分主机、文案/版本/WAV | ~55% |
| 构建/发布 | CMake + Flutter macOS/TV 脚本 | 新增 NDK 交叉编译、jniLibs、签名、dist | 新写 |

---

## 3. 目标架构

### 3.1 运行形态

```mermaid
flowchart LR
    UI[Flutter UI<br/>app/lib] -->|MethodChannel<br/>wordsprout/platform| K[Kotlin 平台层<br/>MainActivity / 服务 / TTS]
    UI -->|dart:ffi| C[libwordsprout.so<br/>C++20 核心]
    K -->|JNI 打开/关闭 + TTS| C
    C -->|SQLite / 媒体 / 备份| FS[(应用私有存储<br/>filesDir)]
    C -->|HTTP 47820 + UDP 47830| TV[词芽 TV APK]
    S[TvHostService<br/>前台服务 + Wi-Fi/Multicast 锁] -.保活.-> C
```

### 3.2 核心所有权：Kotlin 打开，Dart 附着

**决策：Android 上由 Kotlin `CoreHost` 持有唯一的 `WsCore*`，Dart 不再自己打开/关闭核心。**

原因：

- 现有桌面模型是“Dart 打开核心，关闭窗口就 close”。手机上用户把 App 切到后台、锁屏、甚至划掉任务时，Flutter 引擎可能被销毁；如果核心跟着 Dart 走，电视共享会立刻断。
- 用“前台服务 + 常驻 Flutter 引擎”也能解决，但要维护 headless 引擎、上下文和重建逻辑，内存占用也更高。
- 让 Kotlin 通过 JNI 打开核心后，C++ 的 HTTP 服务线程与 App 进程同寿；前台服务只需要保活进程，不需要渲染 UI。用户重新打开 App 时，Dart 用句柄地址附着，界面状态从数据库重建。
- 进程被杀后，`START_STICKY` 的服务可以重新打开核心，电视端不需要重新配对即可继续。

具体接口：

1. `System.loadLibrary("wordsprout")`，在 `Application.onCreate` 中初始化 TTS 桥。
2. `CoreHost.ensureOpen()`：线程安全、幂等；首次运行把 `assets/ecdict/ecdict.sqlite` 复制到 `filesDir/ecdict/`，再调用 `nativeOpenCore(dataRoot, "1.6.0", dictPath)`。
3. Dart 调用新增的 `platform.acquireCore()`，Kotlin 返回 `{address, dataRoot}`；Dart 用 `CoreClient.attach(...)` 构造客户端，`close()` 变成 no-op/解绑。
4. 只有 App 进程退出时核心才随之消失；不主动调用 `ws_core_close`（它会 join 服务线程，可能阻塞数秒，且不能在主线程做）。
5. 单 handle 纪律：`flock` 在同一进程内二次打开也会失败（错误码 15），所以任何“第二个引擎/第二个 isolate”都不得重复 `ws_core_open`；测试要覆盖热重启和二次 attach。

### 3.3 电视共享的运行形态

- 用户开启“电视共享”时，启动 `TvHostService`（`foregroundServiceType="dataSync"`），显示常驻通知。
- 服务持有 `WifiLock` + `MulticastLock`（用于接收电视的 UDP 广播），按需持有 `PARTIAL_WAKE_LOCK`；具体组合在 Phase 0 用真机锁屏测试确定。
- 服务本身不承载 Flutter；核心的 C++ HTTP 服务已在进程中运行。
- 用户划掉任务、锁屏、切换 App，电视复习继续；通知提供“打开词芽”入口。
- 服务重启时重新 `ensureOpen()`；如果数据库里 `sync_enabled=1`，核心会自动重新监听。
- 不做开机自启；手机重启后需要打开一次 App。
- Android 15 的 `dataSync` 前台服务有 6 小时/24 小时限制，超出后系统会停止；电视复习通常远短于此，需要在通知和文档中说明。
- 共享开启期间，核心每 2 秒向 `255.255.255.255:47830` 广播一条 `wordsprout-host` 存在包（主机 ID、名称、端口、时间戳）；电视据此更新主机地址和在线状态。
- 电视可以记住多台主机，但只有一台处于活动状态；切换时释放/结束当前租约，每台主机的待同步评分和缓存批次分开保存。
- 主机存在包不携带 token；局域网仍按“可信家庭网段”假设，与现有明文 HTTP + Bearer 的威胁模型一致。

### 3.4 数据与文件布局

```text
/data/user/0/com.wordsprout.android/files/WordSprout/
  current
  data/{generation}/
    wordsprout.db
    media/{profile_id}/images|audio/...
    speech/{sha256}.wav            # Android 生成；不进备份
  backups/snapshots|migrations/
  logs/
/data/user/0/com.wordsprout.android/files/ecdict/ecdict.sqlite   # 从 assets 复制
/data/user/0/com.wordsprout.android/cache/import|export/...      # SAF 中转，可清理
```

- 数据只能放在**应用内部存储**（`filesDir`）。不要放到 `getExternalFilesDir` 或 SAF 的 `/sdcard`：FUSE 上 `rename` 可能返回 `EXDEV`、目录 `fsync`/`flock` 可能失败、SQLite WAL 不可靠。
- `android:allowBackup="false"`，避免系统自动备份与 App 自己的备份互相覆盖；卸载会清数据，首次启动和设置页要提示导出。
- 备份 ZIP 里的媒体是相对路径，跨平台可恢复；`speech/` 不进备份，恢复后按需重新生成。

### 3.5 协议

局域网协议 v1 主体不变：电视广播 → 主机发现 → 6 位码配对 → 电视拉取租约/批次/媒体 → 回传评分。主机可以是 Mac，也可以是手机。

v1.6.0 的兼容性扩展：

1. **多主机**：电视本地保存多份配对（每份含主机 `desktop_device_id`、名称、地址、端口、token）；同一时间只有一份 active。配对 API 不变，新增/切换只是电视本地行为。
2. **主机存在广播**：主机共享开启时每 2 秒广播 `{"service":"wordsprout-host","proto":1,"desktop_device_id":"019c...","name":"爸爸的手机","port":47820,"ts":176...}` 到 UDP 47830；电视监听并更新地址/名称/在线状态。旧主机会忽略，旧电视会忽略。
3. **语音媒体**从固定 `audio/mp4` 改为 provider 决定的 `audio/mp4` 或 `audio/wav`；TV 端 `MediaPlayer.setDataSource(path)` 按文件内容解码，缓存仍按 sha256 命名。
4. 文案把“Mac/电脑”改为“手机或电脑”；版本升到 1.6.0。

电视本地新增 `hosts.json`（迁移自 `config.json`），待同步事件按 `host_id` 归属；具体见 4.5。

### 3.6 为 v1.7 Windows / v1.8 iOS 留出的架构边界

v1.6.0 不实现 Windows/iOS，但不能把 Android/macOS 假设写进共享层，否则后续要重写 UI 或核心：

- 平台能力通过 `PlatformService` + 能力位暴露，不在 widget 里直接判断 `Platform.isAndroid`；平台相关文案用能力/平台名生成。
- 核心宿主策略由平台决定：macOS 继续由 Dart 打开；Android 由 Kotlin 打开、Dart 附着；Windows/iOS 后续可以沿用 Dart 打开或由原生层持有。共享层只通过 `acquireCore`/attach 接口拿句柄，不假设某一种生命周期。
- 具体约定：`PlatformService.acquireCore()` 返回“可附着的核心信息或 null”；macOS 返回 null，`AppState` 走现有 `CoreClient.open()`；Android 返回 `{address, dataRoot}`，走 `CoreClient.attach()`；Windows/iOS 后续在原生侧二选一。平台分支只出现在 bootstrap 一处，不扩散到各页面。
- 核心仍是 C++20 + C ABI；iOS 后续可链静态库/`xcframework`，Windows 后续编译 `wordsprout.dll`，不依赖 Android `.so` 的加载方式。数据布局、相对媒体路径、备份 ZIP 格式保持不变。
- **Windows v1.7 包含电视主机**：除 Flutter Windows 客户，还要把核心移植到 Windows（文件锁、目录落盘、Winsock、IP Helper、SAPI 朗读、DPAPI/凭据存储），并处理防火墙入站规则、托盘/后台常驻和主机广播。v1.6 不为 Windows 做这些，只是**不要新增更多 POSIX 依赖**；新增的广播/语音/路径代码尽量走已有抽象。
- **iOS v1.8 做完整客户端 + 仅前台电视主机**：iOS 后台网络受限，App 在前台时可以当主机；一旦退到后台/锁屏，电视会显示离线，不做后台保活。
- 平台能力位要能表达 `tvHostMode = background / foreground / none`：v1.6 Android/macOS 是 background（Mac 仍需 App 运行），v1.7 Windows 是 background，v1.8 iOS 是 foreground。UI 据此提示“请保持词芽在前台”。
- 平台朗读由 provider 决定：macOS 用 `say`/`AVSpeechSynthesizer`，Android 用 JNI TTS；iOS 后续可用 `AVSpeechSynthesizer.write`，Windows 用 SAPI，不需要改协议。
- 平台命名/包名分开：Android `com.wordsprout.android`、TV `com.wordsprout.tv`、macOS 保持现有 bundle id；Windows/iOS 后续独立标识。

---

## 4. 改动清单

### 4.1 构建、打包与发布

| 项 | 改动 |
| --- | --- |
| 新增 `app/android/` | Flutter Android target；`applicationId = "com.wordsprout.android"`（与 TV 的 `com.wordsprout.tv` 区分） |
| Gradle | `compileSdk 36`、`targetSdk 36`、`minSdk 26`、NDK 28.2.13676358、CMake、JDK 21、Kotlin 2.4.20；`abiFilters += ["arm64-v8a", "x86_64"]` |
| AndroidX | `activity`（Activity Result）、`core`（FileProvider）、`exifinterface`（相机方向）、`lifecycle`；不引入 Flutter 第三方插件 |
| NDK 编译 | 每个 ABI 单独 configure（NDK 不支持多 ABI 一次 configure）；`-DANDROID_STL=c++_static`；`WORDSROUT_BUILD_TESTS=OFF`、`WORDSROUT_BUILD_CLI=OFF` |
| CMake | 把 `MACOSX_RPATH`/`INSTALL_RPATH`/`CMAKE_OSX_DEPLOYMENT_TARGET` 放进 `if(APPLE)`；给 `sqlite3` 设 `POSITION_INDEPENDENT_CODE ON` |
| 16 KB page | NDK r28 默认 64 位 16 KB 对齐；不要关 `ANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES`；用 `llvm-readelf -l` 断言 `LOAD ... 0x4000`、`zipalign -c -P 16 -v 4` 验证 APK。注意：Google Play 的要求是 **16 KB**，不是 64 KB；v1.6 侧载不受 Play 门槛约束，但 16 KB 设备与未来上架都需要 |
| jniLibs | 构建脚本把 `libwordsprout.so` 放进 `src/main/jniLibs/<abi>/`；Gradle 打包时保持 16 KB 对齐 |
| 签名 | 生成正式 keystore（`.tooling/android-keys/`，gitignore），`key.properties` 不入库；release 不再用 debug 签名 |
| 发布脚本 | 新增 `scripts/build/android_core.sh`、`scripts/build/android.sh`；`dist.sh` 增加 Android APK，输出 `WordSprout-1.6.0-android.apk` |
| 版本 | `app/pubspec.yaml` 1.6.0、`tv/pubspec.yaml` 1.6.0、核心版本字符串 1.6.0、`CMakeLists.txt` project VERSION 1.6.0 |

离线分发：只发 APK，不依赖 Play/首次下载；32 MB 词典作为 asset 随包，首启复制到 `filesDir`。后续更新用同签名的 APK 覆盖安装，版本号递增；不提供应用内检查更新。

ABI 建议：先只发 **arm64-v8a + x86_64**（后者给模拟器）。`armeabi-v7a` 是 4 KB 页、32 位 `time_t`，且 Play 也要求 64 位；只有确认家里有 32 位老手机时才加，成本约半天，但要接受更大的包和 2038 年后的快照排序问题。

### 4.2 C++ 核心

| 文件 | 改动 |
| --- | --- |
| `core/src/infra/speech_android.cpp`（新） | JNI 调 Kotlin `TtsBridge.available()/synthesize(text, path)`；处理 `AttachCurrentThread`、异常、超时；只接受本地英文 voice |
| `core/src/c_api/android_jni.cpp`（新） | `nativeOpenCore` / `nativeCloseCore` / `nativeVersion` / `nativeInitTts`；把 `WsError` 转成 Java 异常；缓存 `JavaVM` 和 `jclass` |
| `core/include/wordsprout/domain/sync.h` | `SpeechProvider` 增加 `extension`、`mime`（默认 `.m4a`/`audio/mp4`） |
| `core/src/app/sync.cpp` | `ensure_speech` 用 provider 的扩展名/MIME 生成 key 与文件名；不再硬编码 `aac:`/`.m4a`/`audio/mp4` |
| `core/src/infra/speech.cpp` | `#if __ANDROID__` 返回 Android provider；macOS 逻辑不变 |
| `core/src/infra/host_announcer.{h,cpp}`（新） | 共享开启时每 2 秒向 `255.255.255.255:47830` 广播 `wordsprout-host`（设备 ID、名称、端口、时间戳）；优先从 Wi-Fi 接口发出、排除 VPN/蜂窝；随同步服务启停，异常不阻塞核心 |
| `core/src/infra/sync_server.cpp` | `local_ipv4_addresses` 排除 `tun/utun/rmnet/ccmni`、优先 `wlan0/ap0/en0/eth0`；`MSG_NOSIGNAL` 在 bionic 已可用，保留 |
| `core/src/app/sync.cpp` / `core/src/c_api/ffi.cpp` | `ws_core_version` 升 1.6.0；增加 `app.setDeviceName`（1–32 字符、去首尾空白、拒绝控制字符；默认“词芽”）；恢复后的策略命令（重置 `device_id`、关闭 `sync_enabled`、清理旧端配对）；错误文案“电脑”改中性 |
| `core/CMakeLists.txt` | Apple 属性加条件；`sqlite3` PIC；JNI 源文件只在 Android 编译 |
| 测试 | 新增 speech 格式/缓存 key、接口排序、恢复后策略、JNI 失败回退；现有 Catch2 测试保持主机运行 |

核心可移植性已经验证：`std::filesystem`、`flock`、`getifaddrs`（API 24）、`poll`、POSIX socket、纯 C++ SHA-256/ZIP 都可用；只有 `posix_spawn`/`say` 是 macOS 专属，且不在 Android 编译。`std::thread` 的 pthread 在 bionic libc 内，无需额外链接。

### 4.3 Android 平台层（Kotlin）

沿用现有 `wordsprout/platform` 通道名，新增 Kotlin 实现；方法名与 macOS 保持一致，另加 Android 专用方法：

| 方法 | macOS 现状 | Android 实现 | 说明 |
| --- | --- | --- | --- |
| `pickImage` | `NSOpenPanel` | Photo Picker（API 33+）/ `ACTION_OPEN_DOCUMENT` 回退；返回缓存路径 | 支持 PNG/JPEG/WebP/GIF |
| `takePhoto`（新） | macOS 无 | `ActivityResultContracts.TakePicture` + FileProvider 临时 URI；由系统相机 App 拍摄；按 EXIF 归一化方向 | v1.6.0 用系统相机，不申请 CAMERA 权限；无相机 App/取消时返回明确状态；后续可换 CameraX 内嵌取景 |
| `readClipboardImage` | `NSPasteboard` | `ClipboardManager`，content:// 图片复制到缓存；否则 null | 可作为“粘贴截图”的替代；不是主路径 |
| `pickAudio` | `NSOpenPanel` | `ACTION_OPEN_DOCUMENT`，audio/* | 复制到缓存 |
| `pickBackupFile` | `NSOpenPanel` | `ACTION_OPEN_DOCUMENT`，zip；流式复制到缓存 | 文件管理器可能报 octet-stream，用扩展名兜底 |
| `pickSnapshotFile` | `NSOpenPanel` | `ACTION_OPEN_DOCUMENT`，db/sqlite | 复制到缓存 |
| `chooseExportPath` | `NSSavePanel` | `ACTION_CREATE_DOCUMENT`，返回临时缓存路径 + 记住 URI | 新增 `commitExport` 把缓存 ZIP 流式写入 SAF |
| `openPath` | `NSWorkspace` | FileProvider + `ACTION_VIEW`；目录不可打开 | 桌面“打开数据文件夹”在手机上隐藏 |
| `startRecording` | `AVAudioRecorder` | `MediaRecorder`，AAC/M4A，最长 10 秒；`RECORD_AUDIO` 运行时权限 | 拒绝时返回 `microphone_denied`，可用本机朗读兜底 |
| `stopRecording` | 停止并返回路径 | 同上 | 文件在 cacheDir |
| `playAudio` / `stopAudio` | `AVAudioPlayer` | `MediaPlayer`，AudioFocus | 生命周期暂停/停止 |
| `speak` | `AVSpeechSynthesizer` | `TextToSpeech`，仅本地英文 voice；没有则报错 | 与核心生成用同一个 TTS 引擎，串行化 |
| `keychainRead/Save/Delete` | macOS Keychain | Android Keystore（AES-GCM）+ SharedPreferences 密文 | 账号名不变；Key 不进数据库/备份 |
| `acquireCore`（新） | — | 返回 `{address, dataRoot}`；内部复制词典、JNI 打开 | Dart 附着 |
| `paths`（新） | — | `dataRoot`、`cacheDir`、词典路径 | 可选合并进 `acquireCore` |
| `notificationPermission`（新） | — | API 33+ 请求 `POST_NOTIFICATIONS` | 电视共享前请求 |
| `startTvHost` / `stopTvHost`（新） | — | 启停 `TvHostService` | 前台服务 |
| `tvHostMode`（新，能力位） | background | background | Windows `background`、iOS `foreground` 后续填入 |
| `deviceName`（新） | 电脑名 | `Build.MODEL`（如 Pixel 8） | 启动时写入核心，电视主机列表显示 |
| `wifiInfo`（新） | — | 当前 Wi-Fi 名/IP，用于共享页诊断 | 只读 |

同时修正 Dart 侧两个现有问题：

- `PlatformService._invoke` 在 `MissingPluginException` 后把 `_available` 永久置 false，导致 Android 上第一次缺方法后所有能力静默失效。改为能力位（启动时从原生读取），不再全局锁死。
- 所有平台调用返回 null 时的 UI 文案要区分“用户取消”“权限拒绝”“系统不支持”。

权限清单：`INTERNET`、`ACCESS_NETWORK_STATE`、`ACCESS_WIFI_STATE`、`CHANGE_WIFI_MULTICAST_STATE`、`WAKE_LOCK`、`RECORD_AUDIO`、`POST_NOTIFICATIONS`、`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_DATA_SYNC`；`usesCleartextTraffic="true"`（仅局域网 HTTP）。拍照走系统相机 Intent，不声明 `CAMERA` 权限。不需要存储权限（SAF/Photo Picker），不需要定位权限。Android 11+ 若需要解析系统相机 App，在 Manifest 的 `<queries>` 中声明 `ACTION_IMAGE_CAPTURE`。

### 4.4 手机界面

**设计原则：一套代码、宽度类、手机优先、全屏页面，不 fork。** macOS 继续保持 920+ 的桌面布局；新增 `<600`、`600–900` 两档。现有花园的 950 px 断点保留，另加手机工具栏。

**全屏语义：** 手机端不做底部导航，页面以全屏路由推进；默认边到边（内容延伸到状态栏/手势条后面，用 `SafeArea` 保护可点区域）。复习、听写、看图练习进入沉浸模式，隐藏状态栏；家长区、设置、备份保留状态栏。退出沉浸页或 App 回前台时恢复系统 UI；系统返回手势始终保留。

| 屏幕/组件 | 手机改动 | 工作量 |
| --- | --- | --- |
| 根壳 `app.dart` | 全屏页面路由、边到边、安全区、系统返回处理；复习/听写用 `SystemChrome` 隐藏状态栏并在退出时恢复；无底部导航 | S |
| 首页 `home_screen.dart` | 头部从单行宽布局改为“品牌+档案 / 分组”两行或弹出菜单；28→16 px 边距；组行两行化；操作按钮 `Wrap`；FAB“记一个”；页脚“这台设备” | M |
| 复习 `review_screen.dart` | 图片尺寸用 `LayoutBuilder` 限制（现在固定 360 dp）；四档评分改 2×2（儿童两键保持一行）；隐藏键盘提示、改触摸文案；加 `PopScope` 退出确认；保持屏幕常亮 | M |
| 录卡 `card_edit_screen.dart` | 底部粘性保存栏；图片区 96 dp 预览 + 2×2 动作；选择来源改为“相册/拍照/粘贴/生成配图”；对话框改底部面板；IME 避让；拍完进入现有裁剪 | L |
| 花园 `garden_screen.dart` | 新增手机工具栏：搜索占整行，分组/排序/筛选进弹出面板；网格两列（190→约 150 dp）；详情底部面板加左右翻页按钮；管理操作进菜单 | L |
| 家长区 `parent_screen.dart` | `NavigationRail` 改“分区列表 → 子页”；7 个分区全部保留；电视共享表单纵向排列，新增主机名输入/保存；危险操作纵向；12 个对话框改底部面板 | L |
| 裁剪 `image_crop_dialog.dart` | 640×460 固定画布改全屏/底部面板；24 dp 手柄改 ≥44 dp；支持双指缩放和预设比例；处理与底部面板手势冲突 | L |
| 听写 `dictation_screen.dart` | 基本可用；IME、TTS、返回确认 | S |
| 收件箱 `inbox_screen.dart` | 三个按钮改溢出菜单/整行；对话框改面板 | S |
| 引导 `onboarding_screen.dart` | 模式卡纵向；图片/表情按钮纵向；增加“从备份开始”；明确“手机与 Mac 各自独立，不自动同步” | M |
| 档案选择 `profile_select_screen.dart` | 180 dp 卡片改两列小卡或整行；新增档案改全屏面板 | S |
| 恢复 `recovery_screen.dart` | 去掉“打开文件夹”；改为 SAF 选择备份/快照恢复 | S |
| 通用 `common.dart` / `card_visual.dart` | 键盘分支只在 macOS 显示；`CardVisual` 固定尺寸由调用方 clamp；文案 | S |
| 文案 | “这台电脑”/“Mac 钥匙串”/“电脑负责录入”/“在电脑上开始”等按平台显示“手机/这台设备”；API Key 说明改“Android Keystore/设备加密存储”；首次启动、家长区和导入预检说明“两端独立、导入只是副本、不会合并” | S |

总计约 **30 人日**（26–34 区间，含拍照入口与返回键处理）。已确认**全屏应用、不做底部导航**：沿用桌面“首页是枢纽 + 全屏页面”的信息架构，手机只改布局和家长区导航，能显著降低双端分叉风险。

### 4.5 电视共享：手机主机 + 电视多主机

这是 v1.6.0 与“把桌面 UI 塞进手机”的本质区别，也是本轮确认后新增的最大工作块。

**主机模型**

- Android 与 macOS **同级**：各自可以当电视主机，共享的都是**本机自己的**档案/分组/进度；不合并数据。
- 电视本地保存**多份配对**（多个家人各自的 Mac/手机），同一时间只有一份 active；切换主机就是切换电视看到的那一份家庭数据。
- 一台电视可以给多位家人用：爷爷的 Mac、爸爸的手机、妈妈的手机各自配对一次，之后在电视上选“谁的词芽”。切换不要求重新输入 6 位码。
- 电视端待同步评分、缓存批次、token 按主机分开；绝不能把 A 主机的评分发给 B 主机。

**主机端（Android 与 macOS 都要改）**

- 共享开启时，核心每 2 秒广播一次 `wordsprout-host`（主机 `desktop_device_id`、显示名、端口、时间戳）到 UDP 47830；共享关闭即停止。广播优先从 Wi-Fi 接口发出，避免 VPN/蜂窝地址让电视收不到。
- 主机显示名：Android 默认取手机型号，macOS 默认取电脑名；App 启动时通过平台层取名并调用 `app.setDeviceName`，配对响应里的 `desktop_name` 改为真实名称，电视主机列表用它区分。
- **支持改名**：电视共享页提供“电视上显示的名字”输入框（1–32 字符，去首尾空白）；保存后广播下一包即生效，电视主机列表无需重新配对即可看到新名字；离线时以配对响应为准。Android 与 macOS 同一套 UI。
- Android：`TvHostService` 前台服务、常驻通知、`START_STICKY`、`stopWithTask=false`；持 `MulticastLock` + `WifiLock`，按需 `PARTIAL_WAKE_LOCK`。
- macOS：沿用现有核心服务；新增广播线程即可。Mac 必须保持运行（和现在一样）。
- 手机 IP 变化后由广播自动更新电视里的地址，不再要求重新配对；若广播被路由器隔离，仍可手动重新配对。
- 共享页显示当前 Wi-Fi/IP、电视连接状态；“重新配对”是兜底，不是换主机的常规路径。
- **macOS 也要升到 1.6.0 才能广播**：旧版 Mac 1.5.1 仍可被电视配对和切换（用保存的地址），但没有在线状态和 IP 自动更新；验收时至少有一台 Mac 1.6.0。

**电视端（工作量大头）**

1. **本地数据**
   - `hosts.json`：`{version, active_host_id, hosts:[{desktop_device_id, desktop_name, desktop_host, desktop_port, device_token, device_id, device_name, paired_at, last_used_at, last_seen_at}]}`。
   - 迁移：已有 `config.json` 转成单主机列表；已有 `pending/events.json` 的旧事件补上该主机的 `host_id`；`cache/batch.json` 迁移到活动主机的批次路径。旧配置缺少 `desktop_device_id` 时用 `host:port` 生成稳定 id，并提示重新配对一次以恢复广播匹配。
   - 这里的 `host_id` 指主机的 `desktop_device_id`；每台主机的 `device_id`/`device_name` 是主机在配对时分配给电视的，互不相同；电视自己的显示名可以共用。
2. **主机列表与切换**
   - 首页显示“当前主机：爸爸的手机”；点“切换主机”打开列表：名称、在线/离线、上次使用、待同步条数。列表沿用电视的大字号 + 遥控器焦点，不引入触摸假设。
   - 列表支持“添加主机”（进入现有 6 位码配对页）和“移除主机”（确认后删除该主机的 token、批次、待同步；提示未同步评分会丢失）。
   - 移除只清电视本地；主机端的“已配对电视”记录仍会保留，需要时在主机端「电视共享」里也移除。v1.6.0 不做电视主动注销接口，避免扩大协议面；列为 v1.6.1 候补。
   - 新配对的主机追加到列表并设为 active；旧主机保留。
   - 切换时如果当前还有未结束批次，先确认“结束本批并切换”或“取消”；已评分事件已落盘，不会丢。
3. **主机在线发现**
   - 新增 `HostDirectory`：绑定 UDP 47830，解析 `wordsprout-host`，按 `desktop_device_id` 更新地址/名称/`last_seen`；8 秒未收到即显示离线。
   - Android TV 侧持 `MulticastLock`（新增权限/平台方法），提高锁屏/省电时的广播接收率。
   - 广播只用于发现和地址更新，不含 token；局域网仍按可信家庭网段处理。
   - 活动主机地址变化时重建 `HttpDesktopApi`，但保留当前批次/pending，避免正在复习时被重置。
4. **待同步评分按主机归属**
   - `PendingReview` 增加 `host_id`；`PendingStore` 支持按主机过滤/计数/删除。
   - `ReviewController` 只回传当前主机的租约；切换主机时尽力先回传当前主机，失败就留在队列里，切回来再传。
   - 401（token 被撤销）只把**该主机**标记为“需要重新配对”，不能像现在这样清空全部配置；其他主机不受影响。
5. **缓存批次按主机分开**
   - 批次文件改为 `cache/hosts/<host_id>/batch.json`（host_id 做文件名安全转义）；媒体缓存仍全局按 sha256 共享。
   - 切到主机 B 时不会误用主机 A 的批次；切回 A 仍可继续未完成批次。
   - 切换时尽力 `POST /v1/lease/release` 结束当前租约；失败则等租约 15 分钟自然过期。
6. **首页/状态**
   - 首页顶部显示当前主机；离线时保留缓存批次继续复习；主机列表显示每台的待同步数。
   - “重新配对”拆成“为当前主机重新配对”和“添加另一台主机”，文案不再假设只有一台电脑。
   - 旧版 TV APK（1.5.1）仍只支持单主机；新 TV 1.6.0 兼容旧主机（旧主机不广播时地址不自动更新）。

**电视端文件改动**

- `tv/lib/src/core/models.dart`：`TvHost` / `HostBook`，`TvConfig` 保留为单主机视图或迁移适配。
- `tv/lib/src/core/config_store.dart`：改为 `HostStore`（多主机 + active + 迁移）。
- 新增 `tv/lib/src/core/host_directory.dart`（UDP 监听/在线状态）和 `tv/lib/src/ui/host_switch_page.dart`。
- `tv/lib/src/core/pending_store.dart`：`host_id` 字段、按主机过滤、迁移。
- `tv/lib/src/core/batch_store.dart`：按 host 的路径；`review_controller.dart` 按主机回传。
- `tv/lib/main.dart`：多主机启动、切换、401 处理、服务重建。
- `tv/lib/src/ui/home_page.dart`、`pairing_page.dart`：主机列表/切换/添加、文案。
- `tv/android/app/src/main/kotlin/.../MainActivity.kt`：MulticastLock、必要权限。
- `tv/test/**`：迁移、多主机切换、pending 归属、401、目录解析、首页。

**估算：电视端多主机约 15–20 人日**（含核心广播、TV 存储/切换/待同步分主机、测试）。旧版单主机 TV 的改动（文案/WAV）已包含在内。

如果档期必须压缩，可把工作分成 P0/P1：P0 = 多主机存储/切换 + pending/批次按主机隔离（必须，约 8–10 人日）；P1 = 主机广播/在线状态/IP 自动更新（约 5–7 人日，可推迟到 v1.6.1，但换 IP 后要手动重新配对）。

### 4.6 独立数据、备份与迁移

**两端独立是默认语义**

- Android 与 macOS 各自有独立的 `data/{generation}`、档案、分组、复习进度和电视配对；不做实时同步、共享账号或自动合并。
- 完整备份 ZIP 是**复制/换机/备份**手段：可以把 Mac 的备份导入手机，也可以把手机的备份导入 Mac；导入后得到一份副本，两端此后各自演进。
- **导入是整库替换，不是合并**：恢复会切换到备份里的那一代数据，目标设备上较新的卡片/进度会被覆盖。两端都改过之后，只能选定一份备份恢复；暂时不考虑合并工具，v1.6/v1.7/v1.8 都不做自动合并。首次启动、恢复预检和导出页都要明确这句话。
- 把同一份备份恢复到多台设备，会得到多份独立副本；后续修改不会互相同步。
- **每次恢复都视为新副本**：恢复后重置本机 `device_id`/设备名并清理电视配对，避免两台主机在电视里拥有同一个 `desktop_device_id`。代价是电视需要重新配对一次；这是“独立副本”的必要代价。
- 如果未来需要多端共享同一份家庭数据，那是独立的同步项目（见 3.6 的边界）；v1.6.0 不承诺。现有 UUIDv7、事件 ID、代际目录为未来同步留了余地，但本版不新增变更日志/冲突合并。

**导入 macOS 备份（可选，不是“替换 Mac”）**

1. 首次启动增加“从备份开始”入口，和“新建档案”并列；不强制、不自动扫描旧设备。
2. 选择备份 ZIP → 复制到 cache → `backup.preflight` 校验 → 显示卡片/媒体/缺失项 → `backup.restore` → 重新加载。
3. 恢复后：
   - 重置 `device_id`（否则手机继承 Mac 的身份，未来同步/配对会混淆）；
   - 重置主机显示名称为本机名称（否则电视上会显示成 Mac 的名字）；
   - 强制 `sync_enabled=false`，避免恢复出的旧设置让手机静默开监听；
   - **macOS 1.6.0 也遵循同样的恢复后身份重置**，否则两台设备可能带着同一个 `desktop_device_id` 出现在电视主机列表里；
   - 清空/撤销恢复出的旧电视配对，避免电视仍指向 Mac 的地址；
   - API Key 不在备份中，提示重新录入。
4. 恢复后检查媒体数量/大小与备份预检一致；失败保留旧数据（核心已有代际恢复）。

**从手机导出到 Mac**

- 导出 ZIP 到 SAF（下载/文件/网盘）→ 在 Mac 上恢复；做双向 round-trip 测试。两端都保留原数据。

**大小与内存**

- 核心 `ZipReader` 会把整个 ZIP 和每个 entry 读进内存（上限 2 GB）。手机上 200 MB+ 的图片备份可能 OOM。
- v1.6.0 必须做两件事：导出/恢复前检查可用内存与磁盘空间并给出明确错误；对超过约 200 MB 的备份提示“建议在电脑上恢复”。
- 作为 P1 硬化项，评估把 `ZipReader` 改为流式读取（约 3–4 人日）；如果家里媒体很多，建议纳入 v1.6.0。

**SAF 流程**

- 导出：核心先写 `cache/exports/词芽备份-日期.zip` → `ACTION_CREATE_DOCUMENT` → 流式复制到用户选择的位置 → 删除缓存。
- 导入：`ACTION_OPEN_DOCUMENT` → 流式复制到 `cache/imports/` → 预检 → 恢复。
- 快照恢复：快照已在应用私有目录，直接路径；导入外部 `.db` 走同样的复制流程。

### 4.7 安全与隐私

- API Key：Android Keystore AES-GCM，密文放 SharedPreferences；不写数据库/备份/日志；界面文案从“钥匙串”改为“设备加密存储”。
- 备份：ZIP 默认不加密（已确认 v1.6.0 不做密码加密），导出时提示“包含孩子姓名、图片和录音，请妥善保管”；不自动上传。
- 局域网：HTTP 明文 + Bearer token，仅家庭网段；不暴露公网；共享页明确说明。
- 主机存在广播不带 token，也不改变认证；它只更新地址/在线状态。局域网内恶意设备不在威胁模型内（与明文 HTTP 一致），不要把共享端口暴露到公网。
- `allowBackup=false`；卸载清数据，设置页提供导出提醒。
- 通知权限被拒时，电视共享可以运行，但要在 UI 说明“系统可能随时停止后台共享”。

### 4.8 测试、文档与发布

**测试**

- 现有 C++ Catch2 全部继续在 macOS 主机跑（调度、备份、同步逻辑）。
- 新增 Android 真机/模拟器用例：
  - 首次安装、词典复制、建档案/分组/卡片、重启恢复；
  - SAF 选图/录音/备份/恢复、权限拒绝、磁盘满；
  - 拍照：系统相机可用/不可用、取消、旋转、超大图、拍完裁剪；
  - Android TTS：无引擎、只有网络 voice、超时、缓存命中、TV 能播放；
  - 冷启动、热重启、二次 attach、进程被杀后服务重启；
  - 16 KB 页模拟器 + 真机 `dlopen`；
  - 电视共享：锁屏 30 分钟、断网/恢复、手机进程被杀、IP 变化、多台电视、三台主机切换与 pending 隔离、主机改名；
  - 两端独立：手机新建/修改不影响 Mac 数据；导入 Mac ZIP 后得到副本且后续不合并；
  - 导入 Mac ZIP、导出回 Mac、10k 卡片/200 MB 媒体性能。
- Flutter widget 测试增加 360×800、411×891、800×1280 和 textScale 1.3；现有 Mac 尺寸（920/1000/1180/1400）全部保留，防止回归。
- TV 测试：旧 `config.json` 迁移、3 台主机切换、pending 按主机隔离、某主机 401 不清空其他主机、主机存在广播更新 IP/名称/在线状态、切换时保留/结束批次、文案/媒体/WAV。
- 主机改名测试：去空白、空/超长/控制字符拒绝、广播后电视列表更新、离线时配对响应名字正确。
- 测试矩阵额外覆盖“两台手机 + 一台 Mac 共用同一台电视”的切换场景。

**性能预算**

- 冷启动（非首次）< 3 秒；首次含词典复制 < 8 秒。
- 首页/花园滚动 60 fps（中端机）；复习翻面 < 100 ms。
- 词典查询 < 100 ms；1 万卡片首页到期数 < 300 ms（沿用现有指标）。
- 电视批次首包 < 8 秒（冷缓存、含语音生成）；缓存命中 < 2 秒；单卡语音 < 2 秒。
- 峰值内存 < 300 MB（不含大备份）。

**文档**

- `docs/development.md`：Android 构建、NDK、签名、simulator、TTS 限制。
- `docs/c-api.md`：`app.setDeviceName`、恢复后策略命令、语音格式字段。
- `docs/verification-android.md`（新）：真机验收记录。
- `docs/sync-protocol.md`：主机可以是手机；多主机列表与主机存在广播；待同步评分按主机归属；语音 MIME 允许 WAV；版本说明。
- `tv/README.md`：配对/切换主机文案与操作说明。
- `README.md`：v1.6.0 行与规划链接。
- `CHANGELOG.md`：v1.6.0。
- 新增 ADR：
  - `docs/adr/0007-android-core-owner.md`：Kotlin 持有核心、Dart 附着；
  - `docs/adr/0008-android-tts-format.md`：JNI TTS + WAV/MIME 放宽；
  - `docs/adr/0009-multi-platform-boundary.md`：macOS/Android/Windows/iOS 共享层边界与能力位，避免把 Android 假设写进共享 UI；
  - `docs/adr/0010-tv-multi-host.md`：电视多主机存储、主机存在广播、待同步评分/批次按主机隔离。

**发布**

- 先侧载：`dist/WordSprout-1.6.0-android.apk` + `WordSprout-TV-1.6.0.apk` + macOS 1.6.0；正式签名。
- `dist.sh` 增加 Android 构建与签名/对齐校验；CI 至少跑交叉编译、`readelf`、`zipalign`、单元测试。
- 应用商店后置：需要 AAB、隐私政策、数据安全表、Play 的 16 KB/目标 API 要求。

---

## 5. 实施阶段与里程碑

| 阶段 | 内容 | 人日 | 退出标准 |
| --- | --- | --- | --- |
| **M0 决策与验证** | 确认范围/发行方式/最低版本；交叉编译 `.so`；在模拟器打开核心、读词典、建卡；16 KB 校验；TTS 生成 WAV；前台服务锁屏下 TCP/UDP 可用；系统相机拍照→裁剪；主机广播 + 电视主机列表原型 | 5–6 | 六个 spike 通过；TTS 延迟数据；广播在目标路由器可达 |
| **M1 Android 壳与核心附着** | `app/android`、Gradle、Kotlin `CoreHost`、JNI open、Dart `attach`、数据目录、词典 asset、`.so` 加载 | 6–7 | 手机上能启动、看到首页、建档案/分组/卡片并重启保留 |
| **M2 平台能力** | 图片/拍照/音频/备份选择、SAF 导入导出、录音/播放、Keystore、通知权限、能力位 | 8–9 | 录卡全流程（含拍照）、备份导出/恢复、生图 Key 存取可用 |
| **M3 手机 UI** | 宽度类、首页/复习/录卡/花园/家长/听写/收件箱/引导/恢复/裁剪；拍照入口；返回与 IME；文案 | 30 | 360/411/800 dp、textScale 1.3 无溢出；Mac 920+ 回归通过 |
| **M4 电视共享** | 手机 `TvHostService`/锁/通知；核心主机广播；TV 多主机存储/切换/在线发现；pending 与批次按主机隔离；401 分主机处理；文案/WAV/协议 | 22–24 | 三台主机（两台手机+Mac）共存；电视切换后看到对应数据；各主机 pending 不串；锁屏/断网/重启/IP 变化可用 |
| **M5 独立数据与备份硬化** | 导入 Mac ZIP、导出回 Mac、两端独立语义、device_id/sync 重置、内存/磁盘保护、流式 ZIP 评估 | 4–7 | 双向 round-trip；两端数据不互相影响；200 MB 备份不崩；恢复失败不丢旧数据 |
| **M6 验收与发布** | 真机矩阵、多主机场景、性能、权限、OEM 省电、文档、签名、dist | 12 | 第 7 节验收清单全部通过 |

**总计约 100–110 人日**（上表 87–95 人日，加上文档、联调、评审与 10–15% 缓冲；Windows/iOS 架构边界不含实现）。

**排期建议**

- 单人：M0 → M1 → M2 → M3 → M4 → M5 → M6，约 20–22 周。
- 双人并行：A 做 M3（Flutter UI），B 做 M0/M1/M2/M4；M5/M6 合流。关键路径是 M3 与 M4 的衔接，约 12–15 周。
- M0 必须先做 TTS 与后台保活两个 spike，它们会改变 M4 的设计和排期。

---

## 6. 文件级改动清单

**新增**

- `app/android/**`（Gradle、Manifest、MainActivity、Application、CoreHost、PlatformChannel、TtsBridge、TvHostService、SecretStore、FileProvider 配置、资源/图标）
- `app/android/app/src/main/res/xml/file_paths.xml`（拍照/分享临时文件）
- `app/lib/services/platform_capabilities.dart`（能力位，供 macOS/Android/Windows/iOS 共用）
- `app/lib/widgets/image_source_sheet.dart`（相册/拍照/粘贴/生成配图的选择面板）
- `core/src/infra/speech_android.cpp`
- `core/src/infra/host_announcer.{h,cpp}`
- `core/src/c_api/android_jni.cpp`
- `scripts/build/android_core.sh`、`scripts/build/android.sh`
- `tv/lib/src/core/host_directory.dart`、`tv/lib/src/ui/host_switch_page.dart`
- `docs/verification-android.md`、`docs/adr/0007-android-core-owner.md`、`docs/adr/0008-android-tts-format.md`、`docs/adr/0009-multi-platform-boundary.md`、`docs/adr/0010-tv-multi-host.md`
- `app/test/phone_layout_test.dart`、`app/test/camera_flow_test.dart`、`app/integration_test/**`（按需）

**修改**

- `app/lib/core/ffi_bindings.dart`：Android `.so` 加载分支
- `app/lib/core/core_client.dart`：`attach`、数据目录/词典路径、版本
- `app/lib/services/platform_service.dart`：能力位、SAF/export 两阶段、Android 方法
- `app/lib/state/app_state.dart`：Android 附着流程、恢复后策略
- `app/lib/screens/*.dart`、`app/lib/screens/parent/parent_screen.dart`、`app/lib/widgets/*.dart`：手机布局/对话框/裁剪/文案
- `app/macos/Runner/AppDelegate.swift`：保持现有实现；如能力位/新方法需要，补默认值
- `core/CMakeLists.txt`、`CMakeLists.txt`：Android 条件、PIC、版本
- `core/include/wordsprout/domain/sync.h`、`core/src/app/sync.cpp`、`core/src/infra/speech.cpp`：语音格式
- `core/src/c_api/ffi.cpp`：版本、`app.setDeviceName`、恢复策略、中性文案
- `core/src/app/sync.cpp`：主机广播启停、名称读取
- `core/src/infra/sync_server.cpp`：接口排序/IP 选择
- `tv/lib/src/core/models.dart`、`config_store.dart`、`api_client.dart`、`pending_store.dart`、`batch_store.dart`、`review_controller.dart`、`practice_controller.dart`、`pairing_engine.dart`、`pairing_service.dart`：多主机模型/迁移/pending 归属/批次分主机/添加主机
- `tv/lib/main.dart`：活动主机、切换、401 分主机、服务重建
- `tv/lib/src/ui/home_page.dart`、`pairing_page.dart`、`tv/test/**`：主机列表/切换/添加、文案
- `tv/android/app/src/main/kotlin/com/wordsprout/wordsprout_tv/MainActivity.kt`：MulticastLock/权限
- `tv/pubspec.yaml`、`app/pubspec.yaml`、`CMakeLists.txt`：版本
- `scripts/build/dist.sh`、`scripts/README.md`、`.gitignore`、`README.md`、`CHANGELOG.md`
- `docs/development.md`、`docs/sync-protocol.md`、`tv/README.md`

---

## 7. v1.6.0 验收标准

**独立使用（与 macOS 同等地位）**

- [ ] 全新 Android 8/10/14/15 手机，无 Mac、无网络，可完成首次启动、建档案/分组、录入、复习、听写、花园、收件箱。
- [ ] 手机上的档案、复习进度、电视配对完全独立于 Mac；手机操作不会改变 Mac 数据，反之亦然。
- [ ] 录音最长 10 秒；拒绝麦克风后仍可保存，并可用本机朗读兜底。
- [ ] 从相册选图、拍照、粘贴、生成配图、裁剪、缩略图、GIF 全部可用；拍完能进入裁剪。
- [ ] 英→中、中→英词典可用；删掉词典时仍可手填。
- [ ] 设备没有本地英文 TTS voice 时，安装/录入/复习仍可用，只是没有合成语音；有录音的卡不受影响。
- [ ] 生图 Key 保存在 Keystore；卸载重装后不残留；备份里不出现 Key。
- [ ] 每日快照、导出 ZIP、预检、恢复、媒体清理、危险操作全部可用。
- [ ] **离线安装**：不连应用商店、不首次下载词典；APK + 内置 32 MB 词典即可完成以上流程。
- [ ] **全屏应用**：默认边到边；复习/听写隐藏状态栏并恢复；无底部导航；系统返回手势可用。

**独立数据与备份**

- [ ] 恢复一份 macOS v1.5.1 的完整备份（含图片、录音、GIF、多档案），得到一份手机副本，卡片数/媒体数与备份一致。
- [ ] 导入后手机与 Mac 各自修改，互不影响；界面明确说明“不会自动合并”。
- [ ] 导入是整库替换：目标设备原有较新数据会被覆盖，预检/确认文案明确提示；不做隐式合并。
- [ ] 手机导出的 ZIP 能在 macOS 恢复；两端都保留原数据。
- [ ] 恢复后 `device_id` 已重置、电视共享默认关闭、旧配对不会静默监听；两台设备不会带同一个主机 ID 出现在电视列表。
- [ ] 恢复后电视重新配对一次即可继续使用；这是独立副本的预期代价。

**电视共享**

- [ ] 手机和 TV 同一 Wi-Fi，首台主机 6 位码配对成功；再添加两台主机（Mac + 另一台手机）不需要删除已配对主机。
- [ ] 电视主机列表显示 3 台主机的名称、在线/离线、上次使用、待同步条数；可随时切换。
- [ ] 主机改名：在手机/Mac 的电视共享页改名后，电视列表无需重新配对准时更新；空/超长/控制字符被拒绝。
- [ ] 移除主机：电视确认后删除该主机 token/批次/待同步，其他主机不受影响；主机端残留记录可按提示手动移除。
- [ ] 切换后电视看到的是该主机自己的档案/分组，不是上一台主机的数据；同一时间只有一台主机在服务。
- [ ] 三台主机的待同步评分互不串：A 的评分不会发给 B；切回 A 后能继续回传。
- [ ] 某台主机的 token 被撤销时，只标记该主机需要重新配对，其他主机仍可使用。
- [ ] 主机关闭/离开 Wi-Fi 后，电视显示离线；重新打开共享后，主机广播自动恢复地址与在线状态，无需重新配对。
- [ ] 手机 IP 变化后，电视通过主机广播自动更新地址；广播被路由器隔离时，可手动重新配对。
- [ ] TV 复习 8 张卡（含图、录音、GIF、本机朗读），评分回传，手机结束租约。
- [ ] 手机锁屏/切后台/划掉任务 30 分钟，TV 继续复习；通知仍在。
- [ ] 手机断网，TV 继续已缓存批次；恢复网络后按顺序回传；重复事件不重复计分。
- [ ] 手机进程被杀后服务重启，TV 无需重新配对即可继续。
- [ ] 切换主机时若当前批次未结束，电视先确认；已评分事件保留，缓存批次按主机分开。
- [ ] Android 15 的 `dataSync` 6 小时限制在文档/通知中说明。

**质量**

- [ ] 360/411 dp、textScale 1.3 无横向溢出；所有可点区域 ≥48 dp。
- [ ] 系统返回键在复习/录卡/裁剪中不会静默丢数据。
- [ ] 冷启动、滚动、复习、1 万卡片、200 MB 备份达到第 4.8 节预算。
- [ ] 现有 macOS 测试、Flutter 测试、TV 测试全部通过；Mac 920+ 布局无回归。
- [ ] APK 通过 16 KB 对齐、签名校验；在 16 KB 页设备上可安装启动。

---

## 8. 风险与对策

| 风险 | 概率/影响 | 对策 |
| --- | --- | --- |
| Android TTS 只有网络 voice / 生成慢 / 返回 WAV | 高/高 | M0 spike；只接受本地英文 voice；WAV + MIME 放宽；5 秒超时；失败则不生成语音而不是阻塞；提前预热；实测批次超时则改懒生成 |
| 厂商杀前台服务、Doze、Wi-Fi 休眠 | 高/高 | `dataSync` FGS + Multicast/Wifi 锁 + 局部 WakeLock；电池优化引导；目标机型验收；失败时提示“保持词芽前台” |
| 360 dp 固定宽度溢出（13 个对话框、640 裁剪） | 高/高 | 宽度类 + 底部面板 + 触摸裁剪；360/411 布局测试；先做高风险页面 |
| 备份 ZIP 全量读内存导致 OOM | 中/高 | 200 MB 上限与预检；磁盘/内存检查；P1 流式 ZIP；恢复失败保留旧代 |
| 多端独立被误解为实时同步/自动合并 | 高/高 | 首次启动、导入预检、设置页明确“两端独立、导入是整库替换、不合并”；不提供隐式同步入口 |
| 备份 ZIP 未加密导致隐私泄露 | 中/中 | 已确认 v1.6 不加密；导出时明确提示包含姓名/图片/录音，不自动上传 |
| 多主机切换把 A 的评分发给 B / 串批次 | 中/高 | pending 每条带 host_id、批次按主机分文件、401 只标记单主机；三主机切换测试 |
| 电视旧 `config.json`/pending 迁移失败 | 中/高 | 迁移前备份、版本号、空/损坏降级到重新配对；升级测试 |
| 主机广播被 AP 隔离/省电拦截 | 中/高 | 广播只做地址/在线更新，失败仍可用手动重新配对；目标路由器与电视验收 |
| 拍照在部分机型/相机 App 上不可用或方向错误 | 中/中 | 系统相机 Intent + FileProvider；无相机 App/取消/旋转/超大图测试；失败回退相册 |
| 历史数据/身份迁移（device_id、sync_enabled） | 中/高 | 恢复后重置身份与关闭共享；round-trip 测试；旧数据保留 |
| 局域网发现失败/AP 隔离/IP 变化 | 中/高 | 主机广播自动更新 IP；失败时诊断文案 + 手动重新配对；不承诺跨 VLAN |
| 16 KB / c++_shared / ABI 打包错误 | 中/中 | `c++_static`；arm64+x86_64；readelf/zipalign 断言；16 KB 模拟器 |
| 核心 handle 生命周期/二次打开 | 中/高 | Kotlin 单例 CoreHost；Dart attach；错误码 15 友好提示；热重启/进程重启测试 |
| UI 双端漂移 | 高/中 | 一套代码 + 宽度类；Mac 尺寸测试保留；手机尺寸测试新增；不 fork |
| 全屏/沉浸模式与系统手势、刘海/挖孔冲突 | 中/中 | 用 SafeArea/insets；只在复习/听写隐藏状态栏；恢复系统 UI；多机型截图测试 |
| 离线分发的手动更新/签名管理 | 中/中 | 固定 applicationId + 正式 keystore；版本号递增；升级安装测试；文档说明 |
| 范围膨胀（系统分享目标、底部导航、Mac 同步、Windows/iOS 实现） | 高/中 | 明确非目标；候补进 v1.6.1 或按 v1.7/v1.8 立项 |

---

## 9. 产品决策：已确认与待确认

**已确认（2026-11-28）**

1. **不是投屏**：Android 是完整客户端，与 macOS 同等地位。
2. **发行**：侧载 APK，暂不上架 Google Play。
3. **最低版本**：API 26（Android 8.0）。
4. **设备关系**：Mac 与手机是两个独立端，不是替换；Mac 自用，家人可能用手机；v1.8 做 iOS。
5. **拍照录卡**：v1.6.0 要做，采用系统相机。
6. **电视多主机**：电视记住多台已配对主机，可切换；多个家人共用同一台电视。
7. **主机改名**：电视共享页可改主机显示名，电视主机列表随之更新。
8. **离线分发**：APK 侧载，32 MB 词典随包，不依赖应用商店或首次下载。
9. **全屏应用**：默认“复习/听写隐藏状态栏，家长区/设置保留状态栏”；全屏页面 + 边到边，不做底部导航。
10. **数据**：各端数据独立；需要“同步”时走导出备份 → 导入整库恢复，不自动合并。
11. **移除主机**：确认后删除该主机的 token、缓存批次和未同步评分（不可恢复）。
12. **备份加密**：v1.6.0 不加密；导出时提示妥善保管。
13. **平台路线**：v1.7 Windows、v1.8 iOS；v1.6 只预留边界。
14. **APK 更新**：手动下载同签名 APK 覆盖安装；不做应用内检查更新。
15. **v1.7 Windows**：是完整客户端，**并包含电视主机**（防火墙/托盘常驻/后台主机）。
16. **v1.8 iOS**：是完整客户端，**电视主机仅前台可用**；退后台/锁屏即离线，不做后台保活。

**仍需确认**

无。后续 Windows/iOS 立项时再评估各自平台的细节范围。

---

## 10. 建议的下一步

1. 第 9 节已无待确认项；直接进入 M0 技术验证。
2. 用 5–6 天做 M0 技术验证（不改产品代码）：
   - NDK 交叉编译 `libwordsprout.so`，在模拟器通过 FFI 打开数据库；
   - 16 KB 对齐与 `dlopen`；
   - Android TTS `synthesizeToFile` 生成 WAV，TV 能播放；
   - 前台服务锁屏 30 分钟，TV 能持续拉取/回传；
   - 系统相机拍照 → 裁剪 → 导入；
   - 主机 UDP 广播 + 电视主机列表原型（三台主机切换、pending 不串）。
3. M0 通过后，按 M1→M2→M3→M4→M5→M6 建任务；M3 与 M1/M2 可并行。
4. 在动手前给 `docs/product-design-v1.md` 增补 v1.6 章节，明确手机端信息架构、独立双端语义和电视共享状态机；本文件作为技术实施规划，不替代产品设计。
5. 先写 ADR-0007/0008/0009/0010，锁定核心所有权、TTS 格式、多平台边界和电视多主机，再开始 M1。
6. v1.6 完成后按 **v1.7 Windows → v1.8 iOS** 立项：Windows 做完整客户端 + 电视主机，先评估核心 POSIX 依赖移植和防火墙/托盘；iOS 做完整客户端 + **仅前台**电视主机，不做后台保活。

---

## 11. 实施进度（2026-11-29）

已完成并有构建/测试证据：

- **M0 构建**：`scripts/build/android_core.sh` 用 NDK 28.2 交叉编译 `arm64-v8a`/`x86_64`，`c++_static`；`llvm-readelf` 断言所有 LOAD 段 16 KB 对齐；JNI 符号、`liblog` 依赖、词典 asset（`noCompress`）均已检查。`scripts/build/android.sh` 产出 Release APK，`zipalign -P 16` 通过。
- **M1 核心附着**：Kotlin `CoreHost`（JNI `nativeOpenCore`）+ `CoreClient.attach`；`WordSproutApplication` 先加载 `.so` 并初始化 TTS；`flock` 单句柄纪律保持不变。
- **M2 平台层**：`wordsprout/platform` 的 Kotlin 实现覆盖相册/系统相机（EXIF 归一化）/剪贴板、录音（10 秒、权限）、播放、SAF 导入导出（`commitExport` 两阶段）、Keystore AES-GCM、通知权限、Wi-Fi 信息、TTS；`PlatformService` 改为能力位。
- **M3 手机 UI**：新增宽度类（`app/lib/widgets/layout.dart`，<600/600–900/≥900），首页、复习、录卡、花园、家长区、引导、档案、恢复、收件箱、听写和裁剪全部完成手机适配；复习/听写沉浸式、系统返回确认、录卡底部保存栏、相册/拍照/粘贴/生图来源面板；新增 360×800、411×891、800×1280、textScale 1.3 布局测试，macOS 920+ 回归通过。
- **核心 v1.6**：版本 1.6.0；`app.setDeviceName`/`device_name`；语音 provider 的扩展名/MIME（Android WAV）；恢复后身份重置与电视配对清理；`wordsprout-host` UDP 广播与网卡排序；备份磁盘空间检查与 200 MB 提示。Catch2 90 用例全部通过。
- **M4 电视多主机**：`hosts.json`/旧 `config.json` 迁移、pending 与批次按主机隔离、401 只标记单台主机、UDP `HostDirectory` 在线发现与地址更新、主机切换/添加/移除页、MulticastLock；TV 39 个用例通过，APK 可构建。
- **M5 独立数据与备份**：SAF 两阶段导出、整库替换与身份重置文案、导出/恢复磁盘空间检查、>200 MB 提示；导入/导出的真机往返测试待做。
- **文档**：ADR 0007–0010、`docs/verification-android.md`、开发指南/C ABI/同步协议更新；`dist.sh` 增加 Android APK。

仍未完成（验收前必须补齐）：

- M6 真机矩阵（Android 8/10/15、16 KB 页）、锁屏 30 分钟/断网/进程被杀、IP 变化、三主机切换；
- SAF 真机导入导出与 200 MB 备份内存实测；
- 系统相机/录音/TTS 发音/Keystore 的真机实测（当前机型没有默认 TTS 引擎）；
- 正式签名（当前 APK 为 debug 签名）、覆盖安装升级、`apksigner verify`；
- `docs/verification-android.md` 第 3 节剩余勾选项。

本机目前没有 Android 设备/模拟器（SDK 的 emulator 包也因网络不可达未能安装），所以第 7 节的真机项**尚未执行**，不能视为通过。
