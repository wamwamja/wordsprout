# Android TV 验证记录

> **历史验证**　各节记录不同时间的构建和真机结果。当前安装、配对和遥控器操作见[电视使用说明](../tv/README.md)。

日期：2026-11-21  
目标：Android TV / Google TV 侧载 APK，局域网配对与两键共享复习。

## 1. 构建环境

- macOS 27.2.1（Apple Silicon）
- Flutter 3.50.1 / Dart 3.14
- JDK 21（Android Studio 自带 JBR）
- Android SDK platform 36、build-tools 36.0.0、platform-tools、NDK 28.2（仅构建依赖）
- Gradle 9.5、AGP 9.3.1（Flutter 模板版本）

SDK 安装在仓库内 `.tooling/android-sdk`（不提交），构建脚本：

```bash
./scripts/build/tv.sh
```

## 2. 自动化测试

```bash
cd tv
../.tooling/flutter-sdk/bin/flutter test
../.tooling/flutter-sdk/bin/flutter analyze
```

结果：

- `flutter test`：8 个测试全部通过；
- `flutter analyze`：0 error；剩余提示均为 const/性能建议；
- 覆盖：配对码生成/过期/错误次数、pending 顺序与去重、批次缓存、首页、复习页中键翻面与
  左右两键评分、配对页 6 位码显示。

## 3. APK

构建产物：

```text
tv/build/app/outputs/flutter-apk/app-release.apk
```

结果：

```text
app-release.apk  43 MB（45.1 MB 十进制）
SHA-256 48d75cf9bf731a354fcb7d9dcecb9969605a6fad3e488ae35e0cee44bfc08f16
package com.wordsprout.tv  versionName 1.1.0  versionCode 2
launchable / leanback-launchable: com.wordsprout.wordsprout_tv.MainActivity
```

安装：

```bash
adb connect <电视IP>:5555
adb install -r tv/build/app/outputs/flutter-apk/app-release.apk
```

## 4. 清单校验

本机 `aapt dump badging` / `dump xmltree` 已确认：

- `com.wordsprout.tv` 包名；
- `android.intent.category.LEANBACK_LAUNCHER` 启动入口；
- `android:banner`（320×180）；
- `android.permission.INTERNET`；
- `android:usesCleartextTraffic="true"`（局域网 HTTP）；
- `android.hardware.touchscreen` 非必需。

实际输出包含：

```text
package: name='com.wordsprout.tv' versionCode='2' versionName='1.1.0'
uses-permission: android.permission.INTERNET
application-label:'词芽 TV'
leanback-launchable-activity: com.wordsprout.wordsprout_tv.MainActivity
uses-feature-not-required: android.hardware.touchscreen
uses-feature-not-required: android.software.leanback
android.banner=@0x7f060014
android.usesCleartextTraffic=0xffffffff
android.intent.category.LEANBACK_LAUNCHER
```

## 5. 待人工验收

以下项目需要在真实电视/盒子上用遥控器完成：

- 1080p、2–3 米距离可读性；5% overscan 安全区；
- D-pad 焦点移动、中键翻面/确认、返回键休息确认；
- 电视音频输出与自动播放；
- 与桌面配对、错误码、过期码、重新配对；
- 断网后继续缓存批，恢复网络后按顺序回传；
- 桌面已复习同一张卡时，电视评分显示「只记入历史」；
- 低端盒子的启动、翻面与动画流畅度。

APK 构建与自动化测试通过，不代表上述人工体验项已完成。

## 6. 华为智慧屏真机验证

- 日期：2026-12-19
- 设备：HUAWEI DESC-250，Android 10 兼容环境（API 29），ARM64，1920×1080。
- APK：词芽 TV 1.6.3+9，`dist/WordSprout-TV-1.6.3.apk`。

| 项目 | 结果 |
| --- | --- |
| 局域网 ADB 连接 | 通过，智慧屏确认授权后连接成功 |
| APK 安装 | 通过 |
| 冷启动及前台运行 | 通过，启动耗时约 3.5 秒 |
| 配对页 | 通过，1080p 横屏显示正常 |
| 遥控器确认键 | 通过，ADB 模拟 D-pad 中键后配对码刷新 |
| 配对服务 TCP 47831 | 通过，Mac 可连接该端口 |

本次连接中，仓库内 Android SDK 的 ADB 31.0.3 可用，Homebrew ADB 37.0.0 返回网络不可达。
完整配对、共享复习、评分回传和发音仍待实机验收。
