# ADR 0007：Android 由 Kotlin 持有核心句柄，Dart 附着

- 状态：已采用（v1.6）
- 日期：2026-11-29

## 背景

macOS 上 Flutter 在 `main()` 里通过 `dart:ffi` 打开 C++ 核心，窗口关闭时 `close()`。手机上这个生命周期不成立：用户切到后台、锁屏或划掉任务时，Flutter 引擎可能被销毁；而 v1.6 要求电视共享在此期间继续服务（手机作为独立主机）。

可选做法：

1. 让 Dart 继续持有核心，用常驻 Flutter 引擎（headless engine）保活；
2. Kotlin 通过 JNI 打开核心并持有唯一句柄，Dart 用句柄地址附着；
3. 核心改成独立进程，Flutter 与电视共享通过 IPC 访问。

## 决策

采用第 2 种：

- `WordSproutApplication.onCreate` 先 `System.loadLibrary("wordsprout")` 并初始化 `TtsBridge`。
- `CoreHost`（Kotlin object）是进程内唯一的核心所有者。`ensureOpen()` 幂等，首次运行把 `assets/ecdict/ecdict.sqlite` 复制到 `filesDir/ecdict/`，再调用 JNI `nativeOpenCore(dataRoot, VERSION, dictPath)`。
- Dart 启动时调用 `platform.acquireCore()` 拿到 `{address, dataRoot}`，用 `CoreClient.attach()` 构造客户端；它的 `close()` 只解绑，绝不调用 `ws_core_close`。
- `TvHostService` 只负责前台服务、通知和 Wi-Fi/Multicast/Wake 锁，不承载 Flutter 引擎；进程存活时 C++ 的 HTTP 线程与数据库连接就存活。
- `START_STICKY` 重启服务时调用 `ensureOpen()`；若数据库里 `sync_enabled=1`，`ws_core_open_v2` 会重新监听端口。

单句柄纪律不放松：`flock` 在同一进程二次打开也会失败（错误码 15），因此任何第二个引擎或 isolate 都不得再次 `ws_core_open`。

## 理由

- 核心生命周期与电视共享的需求对齐：只要进程在，服务就在；不需要 headless engine 和额外的上下文重建逻辑。
- 内存占用低于常驻第二个 Flutter 引擎；UI 重建时状态从数据库读取，和冷启动一致。
- 与 macOS 的差异被限制在 bootstrap 一处（`acquireCore` 返回 null 时走原 `CoreClient.open()`），页面代码不感知平台生命周期。
- 为 v1.7 Windows / v1.8 iOS 保留同一接口：原生侧可自行决定谁持有句柄。

## 代价

- 新增 JNI 边界（JavaVM 缓存、线程附着、异常映射），并需要测试热重启、二次 attach 和进程被杀后的服务重启。
- Dart 不能再假设“关掉客户端就释放数据库”；测试和调试必须走 Kotlin 的单例。
- 核心若在后台崩溃，UI 无法直接感知重启；错误会通过后续 FFI 调用返回。
