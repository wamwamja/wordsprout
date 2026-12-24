# 开发指南

[文档索引](README.md) · [架构与数据流](architecture.md) · [构建脚本](../scripts/README.md) · [标签发布](releases.md)

## 1. 选择开发环境

从仓库根目录运行命令。应用、电视客户端和同步服务可独立构建。桌面与手机共用 `app/`，两个 Flutter 工程都依赖同级的 `study_ui/`。

| 目标 | 开发工具 |
| --- | --- |
| C++ 核心 | C++20 编译器、CMake 3.24+、Ninja 或 Visual Studio |
| macOS | Xcode、命令行工具、Flutter。应用最低支持 macOS 13 |
| Windows x64 客户端 | Visual Studio 2022 的 C++ 桌面开发工具、Windows SDK、Flutter、PowerShell 和 Git Bash |
| Android 手机 / TV | Flutter、JDK 17、SDK platform 36、build-tools 36.0.0。手机还需 NDK 28.2.13676358 和 Ninja |
| Windows x64 同步服务器 | Go 1.25+，可从 macOS 或 Linux 交叉编译 |

发布工作流固定使用 Flutter 3.50.1。桌面和手机还需要 Python 3 生成 ECDICT 词典。电视从共享主机取卡，无需词典或 Go 服务。

## 2. 在 macOS 首次运行

```bash
./scripts/setup/bootstrap_flutter.sh
./scripts/setup/fetch_ecdict.sh
./scripts/build/core.sh
WORDSPROUT_DATA_DIR="$PWD/.app-data-dev" ./scripts/dev/run_app.sh
```

SDK 脚本下载并校验 macOS 的 Flutter stable，保存在仓库内被 Git 忽略的 `.tooling/flutter-sdk`。已有 SDK 可跳过下载，先执行 `export FLUTTER="$(command -v flutter)"`。开发版与安装版使用相同应用标识，运行前先退出已安装的词芽。临时数据目录可避免测试数据写入日常词库。

`run_app.sh` 会先把通用动态库嵌入 macOS 工程。`fetch_ecdict.sh` 生成只读的双向词典，细节见 [ECDICT 数据说明](../resources/ecdict/README.md)。只有明确接受缺少离线查词的本地测试包才使用 `WORDSPROUT_ALLOW_MISSING_ECDICT=1`。

## 3. 构建与测试

```bash
# macOS 上的核心与两个 Flutter 工程。先确保 Flutter 可执行文件存在。
./scripts/dev/test_all.sh

# 独立测试 Go 服务
(cd server && go test ./...)

# macOS 上额外启用双客户端、真实同步服务的集成测试
(cd server && go build -o ../build/wordsprout-syncd .)
export WORDSPROUT_REPLICATION_SERVER_BINARY="$PWD/build/wordsprout-syncd"
export WORDSPROUT_CORE_LIB="$PWD/build/core/libwordsprout.dylib"
(cd app && "${FLUTTER:-../.tooling/flutter-sdk/bin/flutter}" test test/replication_test.dart)
```

`test_all.sh` 在缺少 Flutter 时只运行 C++ 测试。跨端同步集成用例依赖上述两个环境变量，缺少时会跳过。测试使用临时词库和本机回环地址。

### Windows 桌面版和同步服务

在 Git Bash 下运行 `ECDICT_PYTHON=python bash scripts/setup/fetch_ecdict.sh`，然后在 x64 PowerShell 中执行 `./scripts/build/windows.ps1` 生成客户端 ZIP。独立的同步服务由 `scripts/build/dist.sh` 构建。服务安装、升级、备份和配对见 [服务手册](../server/README.md)。

### Android 手机与电视

在 macOS 或 Linux 上设置 `ANDROID_HOME` 和 `JAVA_HOME`，并为手机准备离线词典。两个 APK 使用不同包名。

```bash
ANDROID_ABIS=arm64-v8a ./scripts/build/android.sh
./scripts/build/tv.sh
```

- 手机脚本调用 `android_core.sh` 交叉编译核心并暂存词典。默认手机 APK 只含 arm64。模拟器可同时设置 `ANDROID_ABIS="arm64-v8a x86_64"`、`WORDSPROUT_ABIS=arm64-v8a,x86_64` 和 `TARGET_PLATFORMS=android-arm64,android-x64`。构建脚本分别检查 ELF 和 APK 的 16 KB 对齐。
- 首次构建手机包时下载并校验 sherpa-onnx 和 Piper LibriTTS-R，离线发音无需系统英文音色。实现与许可见 [ADR 0011](adr/0011-bundled-tts.md)。
- 电视使用主机提供的媒体，详情见 [电视手册](../tv/README.md)。真机测试参考 [手机验收](verification-android.md) 和 [电视验收](verification-tv.md)。
- 手机本地签名可通过 `app/android/key.properties` 设置 `storeFile`、`storePassword`、`keyAlias` 和 `keyPassword`。没有配置时，手机和电视的本地构建均用调试签名。GitHub 发布包另用专用签名。更换签名前先将完整备份存到应用外，并确认电视的待同步评分已经回传。

### 发布

本地打包命令及产物见 [脚本清单](../scripts/README.md)。正式发布请按 [GitHub 标签发布指南](releases.md) 操作。Mac、手机、电视和 Windows 同步服务由 `dist.sh` 分别构建，Windows 桌面包由 `windows.ps1` 在 Windows 上构建。

### 关于 Swift Package Manager

本工程没有 Swift Package 插件，构建脚本会关闭 Flutter 的 Swift Package Manager 集成，避免 Xcode 在解析空的本地包时写入用户级缓存。若将来加入 Swift Package 依赖，需要重新启用并检查 Xcode 工程。

### 平台能力与可选网络服务

音频、文件选择、剪贴板和凭据存储通过原生平台通道提供，见 [架构说明](architecture.md)。电视共享、家庭词库和配图各自独立。单机学习与测试无需生图密钥。

配图服务商、模型和超时由 [IllustrationService](../app/lib/services/illustration_service.dart) 定义。使用自定义服务时填写完整的 HTTPS 接口地址。地址会写入设置和备份，密钥请单独保存到平台凭据存储。预览时不会写入卡片。外部服务可能对已经发出的请求计费，取消或超时后请避免连续重试。

### 环境变量

| 变量 | 用途 |
| --- | --- |
| `WORDSPROUT_DATA_DIR` | 覆盖桌面客户端数据目录，便于测试 |
| `WORDSPROUT_CORE_LIB` | 指定核心动态库的路径（桌面端） |
| `WORDSPROUT_ECDICT` | 指定 ECDICT 只读数据库路径 |
| `FLUTTER` | 覆盖 Flutter 可执行文件路径 |
| `ANDROID_HOME` | Android SDK 路径（手机和 TV） |

### 开发工具

`tools/wscli` 提供最小调试命令：

```bash
./build/tools/wscli/wscli --data /tmp/wordsprout-dev create-profile 小满 child
# 将上一步返回的档案 ID 赋给 PROFILE_ID
./build/tools/wscli/wscli --data /tmp/wordsprout-dev groups "$PROFILE_ID"
# 将分组 ID 赋给 GROUP_ID
./build/tools/wscli/wscli --data /tmp/wordsprout-dev add-card "$PROFILE_ID" "$GROUP_ID" penguin 企鹅
./build/tools/wscli/wscli --data /tmp/wordsprout-dev home "$PROFILE_ID" "$GROUP_ID"
```

## 4. 数据位置

| 客户端 | 默认数据根目录 |
| --- | --- |
| macOS | `~/Library/Application Support/WordSprout/` |
| Windows | `%LOCALAPPDATA%\WordSprout` |
| Android 手机 | `/data/user/0/com.wordsprout.android/files/WordSprout/`（默认用户） |

手机的 Kotlin `CoreHost` 打开核心，Dart 通过 `CoreClient.attach()` 复用句柄。离线词典存放在同级 `ecdict/`，与用户词库分开。桌面调试可用 `WORDSPROUT_DATA_DIR` 指定临时根目录。

## 5. 代码规范

- C++20；`clang-format` 配置在仓库根目录。
- 头文件按 `common/domain/app/infra/c_api` 分层；实现镜像目录。
- 业务错误通过 `Result<T>` 返回，不跨 ABI 抛异常。
- 查询中的外部值使用参数绑定。读取档案数据时校验 `profile_id` 和分组归属。
- 时间统一 UTC 毫秒；本地日按 04:00 计算。
- 新增 schema 变更必须追加迁移并补迁移/恢复测试；不得修改已发布的迁移脚本。

## 6. 常见问题

| 现象 | 处理 |
| --- | --- |
| `instance_locked` | 已有一个应用实例占用数据目录，先退出原实例 |
| 找不到 `libwordsprout.dylib` | 运行 `scripts/build/embed_core.sh`，或设置 `WORDSPROUT_CORE_LIB` 指向 dylib |
| macOS 构建提示缺少 Flutter 文件 | 确认 SDK 路径，先运行 `scripts/dev/run_app.sh` 生成依赖和嵌入库 |
| 数据库版本高于应用 | 备份由更新版本创建；升级应用，不要降级写入 |
| 恢复后提示需要重启 | v1 由核心内部重新打开数据库；若失败请重新启动应用 |
| 查词提示「词典暂时打不开」 | 运行 `scripts/setup/fetch_ecdict.sh`，或检查应用包内 `Resources/ecdict/ecdict.sqlite` |
| 电视发现不到电脑 | 确认同一 Wi-Fi、电视共享已开启、桌面端口未被占用，并允许本地网络访问 |
| 电视显示「配对已失效」 | 在共享主机移除旧设备，再按电视上的 6 位码重新配对 |

## 7. 发布前检查

1. `./scripts/dev/test_all.sh` 全绿。
2. 断网启动应用，完成首次引导、录入、复习、花园浏览。
3. 导出完整备份，换一个空数据目录恢复并核对图片。
4. 确认应用包移除后 `~/Library/Application Support/WordSprout` 仍在。
5. 用 10,000 张测试卡检查首页队列与评分延迟（见产品设计 10.8）。
6. 断网查 `BANK`、选释义/音标、保存后重启并恢复备份。
7. 首页核对各组到期数；点另一个分组后开始复习，确认只出现该组卡片。
8. 花园发起一轮随机听写，确认题面不显示单词、提交后才显示拼写，结束后卡片进度不变。
9. 复制一张截图后在录入表单点「粘贴截图」，调整裁剪并保存；重启后确认图片仍能显示。
10. 电视侧载后完成一次配对、一批两键复习、断网缓存和评分回传。
11. 内容管理打开一张带图片和录音的卡，点「复制给家人」复制到另一个档案的分组；确认
    目标卡从新卡开始、备注不出现、两边的图片/录音互相独立。
12. 录入表单只填一个单词后点「存到收件箱」；重启后从首页收件箱补上释义并转换为卡片；
    导出一份完整备份并在空数据目录恢复，确认草稿、图片和录音都还在。
13. 复习中评一张新卡和一张长期卡，分别点「撤销上一张」，确认状态、到期时间、新卡额度
    恢复，复习历史显示已撤销；重新评分后只保留一次有效评分。
14. 检查跨学习日、撤销和离线回传后的学习记录与分段用时，确认翻看记录不改变队列。
15. 测试旧词库迁移、服务端升级和两台客户端的离线编辑回传。
