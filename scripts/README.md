# 脚本

所有脚本都从仓库根目录解析路径，可以在任意目录下调用。

```text
scripts/
├── setup/   一次性准备工具链和离线数据
├── build/   产出核心库、安装包和发布产物
└── dev/     本地运行、测试与资源生成
```

## setup/

| 脚本 | 用途 |
| --- | --- |
| `bootstrap_flutter.sh` | 下载并校验 Flutter stable SDK 到 `.tooling/flutter-sdk` |
| `fetch_ecdict.sh` | 下载 ECDICT、裁剪常用词并生成 `resources/ecdict/ecdict.sqlite` |
| `fetch_tts.sh` | 下载 sherpa-onnx AAR 和 Piper LJSpeech 音色，精简后放进 Android assets |

两者都可以重复执行：已下载的 Flutter SDK、ECDICT 压缩包和源数据库会复用，不会重复下载。

## build/

| 脚本 | 用途 |
| --- | --- |
| `core.sh` | 配置并构建 C++ 核心，然后运行 Catch2 测试 |
| `embed_core.sh` | 构建 Universal `libwordsprout.dylib` 并加入 Xcode 的 Embed Core 阶段 |
| `macos.sh` | 构建 Release `.app`，附带 ECDICT 并重新签名 |
| `tv.sh` | 构建 Android TV Release APK |
| `android_core.sh` | NDK 交叉编译 `libwordsprout.so`（arm64/x86_64）、16 KB 对齐校验和词典 asset |
| `android.sh` | 构建 Android 手机 Release APK（先运行 `android_core.sh`） |
| `dist.sh` | 构建 macOS、Android 手机、Android TV 和 Windows x64 词库同步服务器，校验后放进 `dist/` |
| `windows.ps1` | 在 Windows 上构建词芽 x64 桌面客户端，附带核心 DLL、离线词典与运行库，在 `dist/` 生成 ZIP |

`embed_core.sh` 通常不用手动执行，`macos.sh` 和 `run_app.sh` 会调用它。

## dev/

| 脚本 | 用途 |
| --- | --- |
| `run_app.sh` | 构建核心并启动 macOS 开发版应用 |
| `test_all.sh` | 运行 C++ 和 Flutter 的全部本地测试 |
| `generate_icon.py` | 统一生成 macOS、Windows、Android 手机和 TV 应用图标及电视横幅（需要 Pillow） |

## 常用流程

首次准备：

```bash
./scripts/setup/bootstrap_flutter.sh
./scripts/setup/fetch_ecdict.sh
./scripts/build/core.sh
```

日常开发：

```bash
./scripts/dev/run_app.sh
./scripts/dev/test_all.sh
```

出发布包：

```bash
./scripts/build/dist.sh
# dist/词芽.app
# dist/WordSprout-<版本>-macos.zip
# dist/WordSprout-<版本>-android.apk
# dist/WordSprout-TV-<版本>.apk
# dist/WordSprout-Sync-<版本>-windows-x64.zip
```

`dist.sh` 支持 `--skip-macos`、`--skip-android`、`--skip-tv`、`--skip-windows`、`--source`、`--no-verify`，
详见 `./scripts/build/dist.sh --help`。

## 环境变量

| 变量 | 作用 |
| --- | --- |
| `FLUTTER` | Flutter 可执行文件路径，默认 `.tooling/flutter-sdk/bin/flutter` |
| `GO` | Windows 同步服务器构建使用的 Go 1.25+，默认查找 `PATH` 中的 `go` |
| `JAVA_HOME` | TV 构建使用的 JDK 17+ |
| `BUILD_DIR` | CMake 构建目录，默认 `build/` |
| `BUILD_TYPE` | CMake 构建类型，默认 `Debug` |
| `JOBS` | 并行编译任务数 |
| `WORDSPROUT_ALLOW_MISSING_ECDICT=1` | 允许在缺少 ECDICT 时构建 macOS/Android 包（仅用于临时构建） |
| `ANDROID_HOME` / `ANDROID_SDK_ROOT` | Android SDK 位置，默认 `.tooling/android-sdk` |
| `ANDROID_NDK_HOME` | NDK 位置；默认使用 SDK 下的 28.2.13676358 |
| `ANDROID_ABIS` | Android 核心与 APK 的 ABI 列表，默认 `arm64-v8a x86_64` |

macOS Release 包默认必须带 ECDICT；电视构建需要 Android SDK platform 36 和
build-tools 36。`dist/` 已被 `.gitignore` 忽略。
