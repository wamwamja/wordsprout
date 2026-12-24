# 开发指南

## 1. 环境要求

- macOS 13+，Xcode Command Line Tools / Xcode
- CMake 3.24+、Ninja
- Flutter 3.50+（仓库脚本会下载到 `.tooling/flutter-sdk`）
- Ruby + CocoaPods（Flutter macOS 构建需要）

脚本按用途分在 `scripts/setup/`、`scripts/build/` 和 `scripts/dev/`，完整清单见
[scripts/README.md](../scripts/README.md)。

## 2. 首次准备

```bash
# 下载 Flutter SDK 到 .tooling（已在仓库外，不提交）
./scripts/setup/bootstrap_flutter.sh

# 生成离线词典（首次需要下载约 217 MB 的 ECDICT 发布包）
./scripts/setup/fetch_ecdict.sh

# 构建核心并运行 C++ 测试
./scripts/build/core.sh
```

`scripts/setup/bootstrap_flutter.sh` 读取 Flutter 官方 stable release 清单，校验 SHA-256，
然后解压到 `.tooling/flutter-sdk`。也可以自行安装 Flutter，并在 PATH 中提供 `flutter`。

## 3. 构建与测试

```bash
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Debug
cmake --build build -j
ctest --test-dir build --output-on-failure
```

只构建核心动态库：

```bash
cmake --build build --target wordsprout
```

### Flutter 应用

```bash
cd app
../.tooling/flutter-sdk/bin/flutter pub get
../.tooling/flutter-sdk/bin/flutter test
../.tooling/flutter-sdk/bin/flutter run -d macos
```

`scripts/dev/run_app.sh` 会先构建 Universal `libwordsprout.dylib`、复制到 `app/macos/Frameworks/` 并加入 Xcode 的 Embed Core 阶段，然后启动 Flutter。

构建 Release 应用包：

```bash
./scripts/build/macos.sh
# app/build/macos/Build/Products/Release/wordsprout.app
```

打包脚本会把 `resources/ecdict/ecdict.sqlite` 复制到
`Contents/Resources/ecdict/`。Release 包必须带词典：找不到时脚本在构建前失败，
提示先运行 `scripts/setup/fetch_ecdict.sh`；只有临时构建才设
`WORDSPROUT_ALLOW_MISSING_ECDICT=1` 跳过。开发时如果从仓库运行，Flutter 也会自动在
`../resources/ecdict/` 找到词典；也可用 `WORDSPROUT_ECDICT` 指定路径。

v1.5.1 起 `scripts/setup/fetch_ecdict.sh` 只保留常用核心词和它们的变形
（约 10.8 万条、约 32 MiB），并生成 `stardict_cn` 中文反查表。完整 ECDICT 的 340 万条不再随包分发，生僻词或
专名查不到时仍可手填；如果生成的词典缺少 `stardict_cn`，英文查词正常，中文反查
返回空结果。

### Android TV 客户端

```bash
./scripts/build/tv.sh
# tv/build/app/outputs/flutter-apk/app-release.apk
```

首次构建需要 Android SDK（platform 36、build-tools 36）和 JDK 17+。电视端只使用
Flutter SDK 与 `dart:` 库，音频播放由 `tv/android/.../MainActivity.kt` 的
`MethodChannel("wordsprout/tv")` 实现。侧载、遥控器操作和配对步骤见 `tv/README.md`。

### Android 手机客户端（v1.6）

```bash
./scripts/build/android_core.sh   # NDK 交叉编译核心 + 准备词典 asset
./scripts/build/android.sh        # 构建可在手机上侧载的 Release APK
# app/build/app/outputs/flutter-apk/app-release.apk
```

要求：Android SDK platform 36、build-tools 36、NDK 28.2.13676358、JDK 17+。脚本默认
从 `.tooling/android-sdk` 查找 SDK，可用 `ANDROID_HOME`、`ANDROID_NDK_HOME` 覆盖。
`android_core.sh` 会为 `arm64-v8a` 与 `x86_64` 各配置一次 NDK（NDK 不支持一次配置多个
ABI），使用 `c++_static`，把 32 MB ECDICT 作为**不压缩** asset 放进 APK，并用
`llvm-readelf` 断言每个 LOAD 段至少按 16 KB（`0x4000`）对齐。`android.sh` 最后用
`zipalign -c -P 16` 再验证 APK。

Android 数据的目录布局和 macOS 独立：

```text
/data/user/0/com.wordsprout.android/files/WordSprout/
  current
  data/{generation}/{wordsprout.db, media/..., speech/...}
  backups/...
/data/user/0/com.wordsprout.android/files/ecdict/ecdict.sqlite
```

Android 上由 Kotlin `CoreHost` 打开唯一的核心（`System.loadLibrary("wordsprout")` +
JNI），Dart 通过 `CoreClient.attach()` 附着；Flutter 引擎被销毁或 App 进入后台时，电视
共享仍由 `TvHostService` 保活。详见 ADR 0007。

签名：把正式 keystore 放在 `.tooling/android-keys/`，在 `app/android/key.properties`
写 `storeFile`、`storePassword`、`keyAlias`、`keyPassword`（不入库）。缺失时 Release
构建退回 debug 签名，仅用于本地验证。

已知限制：

- 只发 `arm64-v8a` 与 `x86_64`；没有 32 位 `armeabi-v7a`。
- Android TTS 只接受已安装的**离线英文** voice，输出 WAV（ADR 0008）。没有 voice 的
  设备仍可录入和复习，只是没有合成发音，录音不受影响。
- 从 v1.5.1 升级不需要迁移数据；Android 与 macOS 的备份 ZIP 可以互相整库恢复。恢复
  后设备身份、电视共享和配对会重置（ADR 0010 / 计划 4.6）。
- 侧载更新：用同签名的更高 `versionCode` APK 覆盖安装；不提供应用内更新检查。

Android 的离线发音不再依赖系统 TTS：`scripts/setup/fetch_tts.sh` 会把
sherpa-onnx 1.13.2 AAR（Apache-2.0，约 36 MB，放在 `.tooling/sherpa/`）和
Piper `en_US-libritts_r-medium` int8 音色（LibriTTS-R，CC BY 4.0，约 22 MB）准备好，
并精简为英文 espeak-ng 数据后放进 `app/android/app/src/main/assets/tts/`
（已 gitignore）。`android.sh` 发现缺失时会自动执行该脚本。

- 语音资产约 22 MB，APK 只发 `arm64-v8a`；需要模拟器包时设
  `WORDSPROUT_ABIS=arm64-v8a,x86_64` 并给 `flutter build apk` 传
  `--target-platform android-arm64,android-x64`。
- 第一次安装后的引擎冷加载较慢（约 1 分钟），之后约 2–3 秒；启动时已在后台预加载。
- 模型与 espeak 数据的许可随 assets 一起打包，详见 `docs/adr/0011-bundled-tts.md`。

首次在真机安装后，建议按 [verification-android.md](verification-android.md) 走一遍
权限、TTS、后台保活、SAF 和多主机场景。

### 收集发布产物到 dist

`scripts/build/dist.sh` 依次执行 macOS 与 Android TV 的 Release 构建，并按两个
`pubspec.yaml` 的版本号把产物放进 `dist/`：

```bash
./scripts/build/dist.sh
# dist/词芽.app
# dist/WordSprout-<版本>-macos.zip
# dist/WordSprout-TV-<版本>.apk
```

默认会校验 app 签名和 zip 完整性；`--skip-macos` / `--skip-tv` 可只构建一端，
`--source` 额外从 git HEAD 打 `WordSprout-<版本>-source.zip`。macOS 构建仍要求
先准备 ECDICT（或设 `WORDSPROUT_ALLOW_MISSING_ECDICT=1`）。

### 关于 Swift Package Manager

本工程没有 Swift Package 插件，构建脚本会关闭 Flutter 的 Swift Package Manager 集成，避免 Xcode 在解析空的本地包时写入用户级缓存。若将来加入 Swift Package 依赖，需要重新启用并检查 Xcode 工程。

### macOS 平台能力

`app/macos/Runner/AppDelegate.swift` 通过 `MethodChannel("wordsprout/platform")` 提供：

- 图片/M4A/备份文件选择与备份保存路径；
- 读取系统剪贴板里的截图并写入临时 PNG（录入表单的「粘贴截图」）；
- 打开数据文件夹；
- 麦克风录音（最长 10 秒，M4A）；
- 录音播放与 `AVSpeechSynthesizer` 本机朗读；
- v1.4 读写 macOS 钥匙串里的生图 API Key（generic password，值不写入文件）。

为了让用户选择任意路径并加载应用包内的核心动态库，v1 的本地构建关闭了 App Sandbox；如果未来上架 Mac App Store，需要重新设计文件访问与动态库加载。

### 生成配图

v1.4 的生图请求由 Flutter 直接发往所选服务商，核心保存 provider、模型名和自定义 URL，
不保存密钥。首次使用：

1. 打开家长区 › 生成配图，先选服务商：
   - OpenAI：默认模型 `gpt-image-1`；
   - MiniMax 国际版 / 国内版：使用 M Plan 或按量 Key，默认模型
     `MiniMax-H3-Image`。M Plan 订阅 Key 与按量 Key 不通用，国际版和国内版也不通用，
     请选与 Key 来源一致的一项；
   - 自定义（OpenAI 兼容）：填写完整的 `https://.../v1/images/generations` 和模型名。
     地址会随数据库和备份保存，不要把密钥写进 URL；密钥仍放在 API Key 字段。点「保存
     生图设置」。
2. 再粘贴该服务商的 API Key 并保存到钥匙串。每个服务商分开保存，切换服务商后要先
   保存设置，才能保存它的 Key。
3. 在新建或编辑卡片的图片区点「生成配图」，可选填画面描述；等待期间可以继续填写。
4. 生成完成后先预览，点「使用此图」放进表单，再点「保存」/「保存修改」。

请求只发送英语单词、当前中文释义和这次填写的画面描述。钥匙串条目为 service
`com.wordsprout.illustration`，account 按服务商分为 `openai-images-api-key`、
`minimax-images-api-key`、`minimax-cn-images-api-key`、`custom-images-api-key`；它们
不进入数据库、完整备份或日志。MiniMax H3 可能等待几十秒到几分钟，客户端超时为 600 秒，
等待期间可以取消；MiniMax 的图片接口不幂等，超时、取消或重试时服务端仍可能完成生成并
计费，请避免连续重试。自动化测试不需要 Key：Widget 测试注入假的生成器，服务层测试使用
本地回环 HTTP 服务或假客户端验证请求、响应、错误和取消。真实服务商调用会消耗额度，请勿把
Key 写进仓库、命令行或截图。本机 ad-hoc 签名在重新构建后可能让系统再次询问钥匙串访问
权限，选择「始终允许」即可；稳定签名的发布包不会反复询问。

### 环境变量

| 变量 | 用途 |
| --- | --- |
| `WORDSPROUT_DATA_DIR` | 覆盖数据目录，便于测试 |
| `WORDSPROUT_CORE_LIB` | 指定核心 dylib 的绝对路径 |
| `WORDSPROUT_ECDICT` | 指定 ECDICT 只读数据库路径 |
| `FLUTTER` | 覆盖 Flutter 可执行文件路径 |
| `ANDROID_HOME` | Android SDK 路径（TV 构建） |

### 开发工具

`tools/wscli` 提供最小调试命令：

```bash
./build/tools/wscli/wscli --data /tmp/wordsprout-dev create-profile 小满 child
./build/tools/wscli/wscli --data /tmp/wordsprout-dev groups <profile-id>
./build/tools/wscli/wscli --data /tmp/wordsprout-dev add-card <profile-id> <group-id> penguin 企鹅
./build/tools/wscli/wscli --data /tmp/wordsprout-dev home <profile-id> <group-id>
```

## 4. 数据位置

开发时应用使用与正式包相同的路径：

```text
~/Library/Application Support/WordSprout/
```

测试使用构建目录下的临时目录（`.core-test-*` 等），结束后删除。

调试 CLI 示例：

```bash
./build/tools/wscli/wscli --data /tmp/wordsprout-dev create-profile 小满 child
./build/tools/wscli/wscli --data /tmp/wordsprout-dev profiles
```

## 5. 代码规范

- C++20；`clang-format` 配置在仓库根目录。
- 头文件按 `common/domain/app/infra/c_api` 分层；实现镜像目录。
- 业务错误通过 `Result<T>` 返回，不跨 ABI 抛异常。
- SQL 全部使用 prepared statement；所有仓储查询必须带 `profile_id`。
- 时间统一 UTC 毫秒；本地日按 04:00 计算。
- 新增 schema 变更必须追加迁移并补迁移/恢复测试；不得修改已发布的迁移脚本。

## 6. 常见问题

| 现象 | 处理 |
| --- | --- |
| `instance_locked` | 已有一个应用实例占用数据目录，先退出原实例 |
| 找不到 `libwordsprout.dylib` | 运行 `scripts/build/embed_core.sh`，或设置 `WORDSPROUT_CORE_LIB` 指向 dylib |
| Flutter 构建报 CocoaPods 错误 | `cd app/macos && pod install --repo-update` |
| 数据库版本高于应用 | 备份由更新版本创建；升级应用，不要降级写入 |
| 恢复后提示需要重启 | v1 由核心内部重新打开数据库；若失败请重新启动应用 |
| 查词提示「词典暂时打不开」 | 运行 `scripts/setup/fetch_ecdict.sh`，或检查应用包内 `Resources/ecdict/ecdict.sqlite` |
| 电视发现不到电脑 | 确认同一 Wi-Fi、电视共享已开启、桌面端口未被占用，并允许本地网络访问 |
| 电视显示「配对已失效」 | 在桌面移除旧设备，再按电视上的 6 位码重新配对 |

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
