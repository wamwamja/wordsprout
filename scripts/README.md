# 词芽构建脚本

以下命令从仓库根目录执行。开发环境见[开发指南](../docs/development.md)。需要五个平台的正式安装包时，请按[发布指南](../docs/releases.md)使用 GitHub Actions。

## 本地开发与测试

在 macOS 上首次准备并测试客户端时运行以下命令。

```bash
./scripts/setup/bootstrap_flutter.sh
./scripts/setup/fetch_ecdict.sh
./scripts/dev/test_all.sh
./scripts/dev/run_app.sh
```

| 脚本 | 用途 |
| --- | --- |
| [setup/bootstrap_flutter.sh](setup/bootstrap_flutter.sh) | 从 macOS stable 清单下载并校验 Flutter，安装在 `.tooling/flutter-sdk`。已有 SDK 时直接复用。 |
| [setup/fetch_ecdict.sh](setup/fetch_ecdict.sh) | 下载并裁剪离线词典，生成 `resources/ecdict/ecdict.sqlite`。在 Windows 的 Git Bash 可用 `ECDICT_PYTHON=python bash scripts/setup/fetch_ecdict.sh`。 |
| [setup/fetch_tts.sh](setup/fetch_tts.sh) | 准备 Android 手机端的 sherpa-onnx AAR、Piper LibriTTS-R 音色和英语发音数据。手机构建脚本在缺少 AAR 或模型时自动调用。 |
| [build/core.sh](build/core.sh) | 用 CMake 和 Ninja 编译 C++ 核心并运行 Catch2 测试。 |
| [dev/test_all.sh](dev/test_all.sh) | 先执行 `core.sh`，找到 Flutter 后再运行 `app` 和 `tv` 的测试。若找不到 SDK，脚本会提示跳过 Flutter 测试。 |
| [dev/run_app.sh](dev/run_app.sh) | 嵌入核心库并启动 macOS 开发版。 |
| [dev/generate_icon.py](dev/generate_icon.py) | 使用 Pillow 生成各端图标和电视横幅。可用 `--banner-font` 指定中文字体。 |

同步服务器测试需单独执行 `(cd server && go test ./...)`。要同时运行 App 的真实同步集成测试，请在执行 Flutter 测试前设置 `WORDSPROUT_REPLICATION_SERVER_BINARY` 和 `WORDSPROUT_CORE_LIB`，分别指向本机可执行的同步服务与核心动态库。

## 本地打包

[build/dist.sh](build/dist.sh) 默认在 Mac 上构建下表前四项，按版本号命名并校验后放进 `dist/`。Windows 桌面版另在 Windows x64 上构建。`--skip-windows` 只跳过同步服务器。其他选项见 `./scripts/build/dist.sh --help`。

| 目标 | 单独构建 | 说明 |
| --- | --- | --- |
| macOS | [build/macos.sh](build/macos.sh) | 调用 [embed_core.sh](build/embed_core.sh) 嵌入通用动态库，加入词典并临时签名。 |
| Android 手机 | [build/android.sh](build/android.sh) | 自动调用 [android_core.sh](build/android_core.sh) 交叉编译核心、检查 16 KB 对齐并准备词典。APK 默认仅含 arm64。 |
| Android TV | [build/tv.sh](build/tv.sh) | 生成 `tv/build/app/outputs/flutter-apk/app-release.apk`，复习内容来自配对主机。 |
| Windows x64 同步服务 | `./scripts/build/dist.sh --skip-macos --skip-android --skip-tv` | 通过 Go 交叉编译，ZIP 含安装与配对脚本。 |
| Windows x64 桌面版 | [build/windows.ps1](build/windows.ps1) | 在 PowerShell 中运行 `./scripts/build/windows.ps1`，生成含核心 DLL、运行库和词典的便携 ZIP。 |

本地 Android 手机包默认使用调试签名，可通过 `app/android/key.properties` 配置。电视包本地也使用调试签名。GitHub 发布时会对两个 APK 重新签名。签名不同的安装包不能直接覆盖升级，迁移前先[备份数据并同步电视评分](../README.md)。

## 常用参数

| 设置 | 适用范围 |
| --- | --- |
| `FLUTTER` | Shell 脚本使用的 Flutter 可执行文件，默认 `.tooling/flutter-sdk/bin/flutter`。Windows 桌面脚本使用 `-Flutter` 参数。 |
| `GO` | `dist.sh` 构建同步服务使用的 Go 1.25+ 可执行文件，默认 `go`。 |
| `BUILD_DIR`、`BUILD_TYPE`、`JOBS` | 核心的 CMake 构建目录、构建类型和并行任务数。macOS 打包使用 Release。 |
| `JAVA_HOME`、`ANDROID_HOME` | 手机和电视构建使用 JDK 17+、Android SDK platform 36、build-tools 36.0.0。SDK 默认路径为 `.tooling/android-sdk`。 |
| `ANDROID_NDK_HOME` | 手机核心编译所用的 NDK。默认优先选取 SDK 下的 `28.2.13676358`。 |
| `ANDROID_ABIS` | 手机核心编译目标，以空格分隔，默认 `arm64-v8a x86_64`。只制作手机发布包时可设 `arm64-v8a`。 |
| `WORDSPROUT_ABIS`、`TARGET_PLATFORMS` | 分别控制手机 APK 的 Gradle ABI 过滤和 Flutter 编译目标。兼顾 x86_64 模拟器时，保留核心默认目标，分别设置 `arm64-v8a,x86_64` 和 `android-arm64,android-x64`。 |
| `WORDSPROUT_ALLOW_MISSING_ECDICT=1` | 临时允许 macOS 或手机在缺少词典时构建。Windows 桌面脚本对应参数为 `-AllowMissingDictionary`。 |

## 版本与发布

[release/version.py](release/version.py) 按标签更新当前工作区中的客户端、核心与测试版本。[release/github.sh](release/github.sh) 用于从保留私有历史的仓库推送公开源码快照，可同时推送版本标签。请根据仓库来源选择[对应的发布步骤](../docs/releases.md)。
