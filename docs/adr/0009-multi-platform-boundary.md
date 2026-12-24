# ADR 0009：多平台共享层与能力位边界

- 状态：已采用（v1.6）
- 日期：2026-11-29

## 背景

v1.6 同时支持 macOS 与 Android，v1.7 计划 Windows、v1.8 计划 iOS。桌面代码里有大量 macOS 假设：`NSOpenPanel`、钥匙串、`say`、`Platform.isMacOS`、920 px 固定布局。如果把这些假设继续写进页面，每加一个平台就要 fork UI。

## 决策

- 平台能力通过单一 `PlatformService` + 能力位暴露：启动时调用一次 `capabilities`，返回 `platform`、`pickImage`、`takePhoto`、`clipboardImage`、`audioLibrary`、`backupFiles`、`saveExport`、`recording`、`systemTts`、`secretStore`、`tvHost`（`background` / `foreground` / `none`）、`openDataFolder`。页面按能力位决定入口，不直接判断 `Platform.isAndroid`。
- 核心宿主策略由平台决定：macOS 返回 null 由 Dart 打开；Android 由 Kotlin 打开、Dart 附着（ADR 0007）；Windows/iOS 后续可在原生侧二选一。平台分支只出现在 bootstrap 一处。
- 宽度类分 `<600`（手机）、`600–900`（折叠/平板可用）、`≥920`（桌面现有布局）。手机端全屏页面 + 边到边，不做底部导航。
- 平台朗读由 provider 决定（ADR 0008）；数据布局、媒体相对路径、备份 ZIP 格式不变。
- 平台命名与包名分开：Android `com.wordsprout.android`、TV `com.wordsprout.tv`、macOS 保持现有 bundle id。

## 理由

- 能力位把“系统是否支持”从 UI 代码里抽走，缺失方法只影响单个入口，不会像旧 `_available` 标志那样一次性禁用全部平台调用。
- 宽度类让同一套页面服务手机和桌面，避免 v1.7/v1.8 再复制导航与表单。
- 核心宿主抽象让 Android 的后台主机模型不污染 macOS 的窗口生命周期。

## 代价

- 每个新平台要实现同一组方法名和能力位；缺方法时必须返回明确状态而不是静默 null。
- 测试矩阵扩大：桌面尺寸保留，另加 360/411/800 dp 和 textScale 1.3。
- 能力位是启动时快照；运行中系统状态变化（例如用户拒绝通知权限）仍需单独查询。
