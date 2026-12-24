# 词芽 / WordSprout

> 记下自己遇到的英语单词，每次复习一小批。词芽是给自己和家人用的本地记忆卡工具。

[下载最新版本](https://github.com/wamwamja/wordsprout/releases/latest) · [版本记录](CHANGELOG.md) · [自动发布](docs/releases.md)

词芽支持英语单词。每张卡需要一个单词，再配中文释义、图片（可用表情）或两者。发音、音标、例句、来源和备注可选。录入时可用随应用包分发的 ECDICT 离线查词：输入英文查中文释义，输入中文反查英文词，也可以直接粘贴截图并裁剪；只想到单词时可以先进生词收件箱，之后再补全。

- **儿童模式**由家长陪同。优先看图说词，只有中文释义时由家长读中文提示。默认两键评分。
- **成人模式**先看英文回忆含义，翻面后用释义或图片核对，自评四档。
- 家人各有独立档案。档案可按课本、绘本或阅读来源建多个分组。系统选出当前分组的到期卡和额度内待学卡，按短批次复习。
- 首页显示每个分组的可复习到期数，点一下就能切到该组。到期数按与复习队列相同的规则计算，并定时刷新。
- 每日保存数据库快照。可手动完整备份所有档案及媒体，并预检后恢复。桌面录入、复习和备份都能离线完成。
- v1.1 起，家中 Android TV / 电视盒子通过局域网配对，用遥控器两键复习桌面选定的档案和分组；评分回传桌面统一调度。
- v1.2 起，记忆花园可以为当前分组随机听写：只听发音、拼写英文，结束后看答对数和写错的词；听写不改变复习进度。
- v1.3 起，可以把一张卡复制给同一台电脑上的另一个档案；录单词时可以先存进「生词收件箱」稍后补释义、图片和分组；复习时误点评分可以在下一次评分前撤销。
- v1.4 起，可以在录入或编辑卡片时调用自己的生图服务（OpenAI Images、MiniMax H3 或自定义 OpenAI 兼容端点），按单词、中文释义和一段可选的画面描述生成一张配图；先预览、裁剪，再决定是否使用。
- macOS、Windows 和 Android 手机可在同一家庭局域网加入家庭词库，预览并合并已有数据。各设备可离线使用，回到前台后自动同步增量，词芽内可处理同一字段的冲突。

## 学习记录

- 电脑和 Android 手机从首页「你的记忆花园 → 学习记录」进入。按分组浏览 7、30 或 90 天的记录，点柱图或学习日历查看当天每张卡的评分、回忆和核对用时。儿童首页显示简版，详细数据在「家长区 → 概览 → 学习记录」。
- 电视连接支持学习记录的主机后，从首页或评分已同步的批次小结进入。左右选日期，确认键切换最近 7 天和未来 7 天，返回键退出。只展示已共享分组的汇总。
- 新版升级本地数据库到 v4。升级前请做完整备份。旧评分保留，缺少分段计时的记录只计次数。使用家庭词库同步时，先暂停同步，同时升级[同步服务器](server/README.md)与所有参与同步的客户端。见[统计口径及设计](docs/study-records-design.md)。

## 版本范围

| 版本 | 范围 |
| --- | --- |
| v1.0 | 在家中实际使用的 macOS 设备上运行。包含双模式、分组、间隔重复、花园、内容管理和离线备份恢复 |
| v1.1 | 自家 Android TV 或电视盒子通过局域网配对，用遥控器两键复习；桌面加入 ECDICT 离线查词。电脑负责录入、管理和调度 |
| v1.2 | 首页显示各组到期数、随机听写、粘贴截图做图卡 |
| v1.3 | 复制卡片给家人、生词收件箱、撤销上一张评分（已实现） |
| v1.4 | 生成配图（已实现，支持 OpenAI、MiniMax 和自定义 OpenAI 兼容端点）。标签/课本单元、打印记忆卡作为候补 |
| v1.4.1 | [记忆花园浏览升级](docs/product-design-v1.md#125-v141-记忆花园浏览升级)，支持跨组找词、紧凑列表、字母索引和连续翻卡。[电视端随机看图练习](docs/product-design-v1.md#126-v141-电视端随机看图练习)和常规复习都可播放录音或本机离线发音 |
| v1.5.0（未发布） | macOS 导入 GIF 配图，macOS 与 Android TV 复习时自动播放 |
| v1.5.1（未发布） | 离线词典按常用核心裁剪到约 10.8 万条，新增中文→英文反查，录入时选中候选会同时回填单词、释义和音标 |
| v1.6.3 | Mac 与 Android 多设备词库同步，Windows x64 同步服务器，自动发现、HTTPS 配对、首次合并预览和离线冲突处理 |
| v1.6.2（已实现） | 主页电视共享图标（暂停/恢复，不改设置）与恢复提示可关闭；新增 `sync.setPaused` / `app.clearWarning` |
| v1.6.1（已实现） | Android 内置离线英文 TTS：sherpa-onnx + Piper LibriTTS-R（CC BY 4.0 音色），不再依赖系统语音引擎；APK 只发 arm64 |
| v1.6.0（已实现） | 与 macOS 同等地位的独立 Android 手机客户端：完整录入、复习、花园、备份、拍照录卡和生图；手机也能独立作为电视共享主机。电视可记住多台主机（多个家人共用）并切换；手机全屏页面、离线侧载、词典随包。两端数据独立，备份只用于整库复制/换机；为 v1.7 Windows / v1.8 iOS 预留共享层。[规划](docs/plan-v1.6.0-android.md) · [Android 验证](docs/verification-android.md) |
| v1.7（开发中） | Windows x64 独立客户端，复用学习界面和本地核心，支持离线词典、SAPI 英语朗读、家庭词库同步和电视共享托盘 |
| v1.8（规划） | iOS 独立客户端，复用核心与 Flutter UI；包含**仅前台**电视主机，退后台/锁屏即离线，不做后台保活 |
| 后续 | 根据自用需要评估 CSV、汉字、词组、手写和云同步 |

## 技术栈

- **核心：** C++20，领域模型、Sprout-SRS 调度、SQLite、媒体、备份
- **界面：** Flutter 3.50（macOS 和 Windows 桌面、Android 手机和电视；iOS 规划中）
- **桥接：** C ABI + `dart:ffi`，JSON 命令，字符串 UTF-8
- **数据库：** SQLite 3（bundled amalgamation），核心独占
- **词库同步服务器**使用 Go 和 SQLite，在 Windows x64 上作为系统服务运行。
- **测试：** Catch2 v3（核心）、`flutter_test`（Dart）

## 仓库结构

```text
core/            C++20 核心：domain / app / infra / c_api
app/             Flutter macOS、Windows 和 Android 手机客户端
tv/              Flutter Android TV 客户端（v1.1，v1.6 多主机）
server/          Windows x64 词库同步服务器、安装脚本与配对窗口
resources/ecdict/ 本地生成的 ECDICT 离线词典（sqlite 不提交）
tests/           Catch2 单元与集成测试
tools/wscli/     本地调试 CLI
third_party/     SQLite、Catch2、nlohmann/json（vendored）
docs/            产品设计、架构、C ABI、开发指南、ADR
scripts/         引导、构建、测试、打包脚本（见 scripts/README.md）
```

## 快速开始

```bash
# 1. 获取 Flutter SDK 到 .tooling（不提交）
./scripts/setup/bootstrap_flutter.sh

# 2. 生成离线词典（首次下载约 217 MB）
./scripts/setup/fetch_ecdict.sh

# 3. 构建核心并跑测试
./scripts/build/core.sh

# 4. 生成/更新 macOS 应用包并启动
./scripts/dev/run_app.sh

# 5. 构建 Android 手机 APK（需要 Android SDK 36 + NDK 28）
./scripts/build/android.sh

# 6. 一键构建全套发布产物到 dist/
./scripts/build/dist.sh

# 可选：只构建 Android TV APK
./scripts/build/tv.sh
```

也可以单独运行：

```bash
cmake -S . -B build -G Ninja
cmake --build build -j
./build/tests/wordsprout_tests

cd app
../.tooling/flutter-sdk/bin/flutter run -d macos
```

数据保存在 `~/Library/Application Support/WordSprout/`。开发时可用 `WORDSPROUT_DATA_DIR` 覆盖，用 `WORDSPROUT_CORE_LIB` 指定核心动态库。

## Windows x64 桌面版

解压 `WordSprout-<版本>-windows-x64.zip`，双击包内的 `词芽.exe`。支持 Windows 10（1903 或更新版本）和 Windows 11。单词、学习进度和备份保存在 `%LOCALAPPDATA%\WordSprout`，同步与生图凭据保存在 Windows 凭据管理器。

在 Windows 上构建需要 Flutter 3.50.1、Visual Studio 的「使用 C++ 的桌面开发」工作负载和 CMake 3.24 或更新版本。先安装 Python 3，再用 Git Bash 运行 `ECDICT_PYTHON=python bash scripts/setup/fetch_ecdict.sh`，再在 PowerShell 中运行以下命令。也可运行 [Windows 构建工作流](.github/workflows/windows-client.yml) 获取 ZIP。

```powershell
.\scripts\build\windows.ps1
```

ZIP 输出到 `dist/`。开启电视共享后，关闭窗口会保留系统托盘图标，托盘菜单提供「退出词芽」。若 Windows 防火墙提示是否允许词芽通信，为家庭专用网络允许访问即可。英文朗读使用系统已安装的 SAPI 英语语音。家庭词库配对沿用 Mac 和 Android 的配对码流程。

## 发布包与家庭词库

发布包在 `dist/`。全套构建需要 Go 1.25 或更新版本。

| 平台 | 发布包 |
| --- | --- |
| macOS | `WordSprout-1.6.4-macos.zip` |
| Android 手机（arm64） | `WordSprout-1.6.4-android.apk` |
| Android TV | `WordSprout-TV-1.6.4.apk` |
| Windows x64 桌面客户端 | `WordSprout-1.6.4-windows-x64.zip` |
| Windows x64 词库同步服务器 | `WordSprout-Sync-1.6.4-windows-x64.zip` |

macOS 发布包解压后为 `词芽.app`，使用 ad-hoc 签名。GitHub Release 中的 Android 手机与 TV APK 从 1.6.4 起使用固定的词芽发布签名。首次从旧调试版迁移，请先将手机完整备份导出至应用外并核对文件，确保电视评分已回传，再卸载旧版并安装。手机恢复备份，电视重新配对。

1. 在同一家庭局域网的 Windows 电脑上安装词库同步服务器，打开桌面的配对窗口。安装、升级和排查步骤见 [服务器手册](server/README.md)。
2. 在词芽客户端的「家长区 → 多设备同步」选择搜索到的服务器。首次打开词芽时也可以点「加入家庭词库」。需要时可手动输入服务器地址。
3. 输入配对码，点「配对并预览」，确认合并摘要后加入。后续打开词芽会自动同步，也可以在同步页查看上次成功时间和处理冲突。

## 已实现的 v1.0–v1.5.1 能力

- 档案：最多 6 个，头像/颜色、模式预设、切换、重命名、删除确认
- 分组：英语单词类型，创建/重命名/归档/恢复/删除，当前分组记忆
- 记忆卡：单词 + 释义/表情/本地图片，音标、例句、来源、备注；查重、编辑、暂停、归档、恢复、重置、永久删除、复习历史
- 音频：录音（最长 10 秒）、播放和本机离线朗读
- 复习：儿童两键/可选四档，成人四档；到期队列、每日新卡额度、批内重学重现、暂停、退出保存、键盘快捷键
- 记忆花园：跨组搜索，图片网格和紧凑列表，阶段筛选、排序、字母索引、分页、试听和连续翻卡
- 家长区：概览、需要照顾提示、分组管理、学习设置、内容管理入口
- 数据：每日数据库快照（保留 7 份）、完整 ZIP 导出（manifest + SHA-256）、预检、整体恢复（暂存 + 代切换 + 回退日志）、快照恢复、单实例锁
- 离线查词：应用包附带裁剪后的 ECDICT 1.0.28（约 10.8 万常用词及变形）；录入表单精确查英文、选释义/音标、回填后可编辑；输入中文可反查英文词，选中后同时回填单词和释义；词典缺失时仍可手填
- 电视共享：桌面家长区开启共享、发现电视、输入一次性 6 位码配对；与主机共用复习进度和每日新卡额度，到期卡优先，每批最多 8 张；遥控器翻面与两键评分；媒体缓存与断网复习；评分按事件 ID 幂等回传；租约、撤销设备和迟到评分仅记历史
- 电视看图练习：复习结束或首页暂无待复习时可在共享分组随机抽取最多 5 张图卡，翻面听发音并跟读。练习与常规复习优先使用录音，缺录音时使用共享主机的离线英文语音
- 首页分组到期：列出当前档案每个未归档分组的可复习到期数、条目数和当前分组标记；点击切换分组；每 30 秒和应用回到前台时刷新
- 随机听写：从花园为当前分组抽取，默认 5 张，可在可用张数内调整；只抽未归档、未暂停且有录音或本机朗读的卡；一轮不重复；提交后才显示标准拼写，结束页列出答对数和写错的词
- 粘贴截图：录入表单读取系统剪贴板里的图片，先预览并拖动裁剪，再确认替换；取消、校验失败或剪贴板无图时保留原字段和原图
- 复制卡片给家人：内容管理打开一张卡，选另一个档案及同类型分组即可复制；目标卡从新卡开始，独立保存图片和录音，个人备注、评分历史和学习进度留在原档案；目标分组已有同词时保留原卡
- 生词收件箱：录入表单只填单词也能先存草稿；草稿按档案保存、可编辑/删除/查词补全，选定分组并补上释义或图片后才转成正式卡片；草稿不进入花园和复习队列，也不占新卡额度；图片/录音和草稿一起进入完整备份
- 撤销上一张评分：桌面复习中在下一次评分前可撤销本批最近一次评分（包括本批小结页），恢复评分前的状态、到期时间和新卡额度，撤销日志留在复习历史里；重复撤销只生效一次
- 生成配图：家长区「生成配图」可选择 OpenAI、MiniMax、硅基流动或自定义 OpenAI 兼容接口，分别设置各服务商的 API Key 和生图模型。生成时发送单词、中文释义和你填写的画面描述，生成后可预览、裁剪，保存卡片时才替换图片。
- 隐私：电视只获取共享档案和分组中的复习与练习卡。各服务商的 API Key 分开保存在本机，分别使用 macOS 钥匙串、Windows 凭据管理器或 Android 加密存储。
- 离线：已保存的图片、录音、系统语音和 ECDICT 可离线使用。家庭词库同步和电视共享使用局域网，主动生成配图时连接所选服务商。

## 文档

- [产品设计 v1.4](docs/product-design-v1.md)
- [电视配对与局域网协议](docs/sync-protocol.md)
- [局域网多终端数据库同步与合并](docs/lan-database-sync.md)
- [词库同步服务器安装与配对](server/README.md)
- [Android TV 客户端](tv/README.md)
- [变更记录](CHANGELOG.md)
- [架构说明](docs/architecture.md)
- [C ABI 接口](docs/c-api.md)
- [开发指南](docs/development.md)
- [本机验证记录](docs/verification.md)
- [ADR 0001：C++ 核心 + Flutter 界面](docs/adr/0001-cpp-core-flutter-ui.md)
- [ADR 0002：C ABI 使用 JSON 命令](docs/adr/0002-json-over-c-abi.md)
- [ADR 0003：恢复使用数据目录代](docs/adr/0003-generational-data-directory.md)
- [ADR 0004：电视拉取复习批次并回传评分](docs/adr/0004-tv-pull-lease-sync.md)
- [ADR 0005：生成配图与钥匙串密钥](docs/adr/0005-generated-illustration-provider.md)
- [ADR 0006：配图服务商扩展到 MiniMax 与自定义端点](docs/adr/0006-multi-provider-illustration.md)
- [ADR 0007：Android 由 Kotlin 持有核心，Dart 附着](docs/adr/0007-android-core-owner.md)
- [ADR 0008：Android TTS 生成 WAV，协议按 MIME 放宽](docs/adr/0008-android-tts-format.md)
- [ADR 0009：多平台共享层与能力位](docs/adr/0009-multi-platform-boundary.md)
- [ADR 0010：电视多主机与评分隔离](docs/adr/0010-tv-multi-host.md)
- [Android 验证记录](docs/verification-android.md)

## 状态

v1.0 的核心闭环、数据管理和 macOS 界面，v1.1 的 ECDICT 离线查词、Android TV 局域网配对与共享复习，v1.2 的分组到期数、随机听写与粘贴截图，v1.3 的复制卡片、生词收件箱和撤销评分，v1.4 的生成配图（OpenAI、MiniMax 与自定义 OpenAI 兼容端点）、v1.5.1 的词典裁剪和双向查词均已实现。v1.6.0 的 Android 手机客户端、手机电视主机与电视多主机、v1.6.1 的内置离线 TTS、v1.6.2 的主页共享开关与提示修复已实现，自动化测试和 macOS/Android/TV 构建通过，并在 Xiaomi 2106118C（Android 14）上完成首轮真机冒烟：安装、onboarding、建卡、离线词典、复习、录卡返回保护、电视共享前台服务、UDP 广播与主机改名均通过。相机、录音、SAF 导入导出、锁屏保活和真实电视配对仍待补测（见 [Android 验证](docs/verification-android.md)）。Debug/Release `.app`、Android 手机 APK 与 Android TV APK 可构建；Release `.app` 和手机 APK 附带 ECDICT 数据。生图需要用户自己的服务商 API Key 和联网；其余功能仍可离线使用。
