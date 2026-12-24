# 架构说明

## 1. 总体结构

```text
macOS / Windows / Android 手机
    Flutter app ── dart:ffi ── C++ Core ── SQLite、媒体、备份
         │                      │
         │                      └── HTTP 电视共享 ◀── Android TV
         └── HTTPS 增量同步 ── Windows 家庭词库服务（Go + SQLite）
```

- **单机学习**。C++ 核心管理本地词库、调度、队列、每日额度、查重和备份。Flutter 通过 [C ABI](c-api.md) 调用核心。词典是独立的只读 SQLite 资源。
- **电视共享**。电视配对一台主机后，通过主机提供的 HTTP 接口取卡、取媒体、提交评分和查阅简版统计。主机可独立于家庭词库服务运行。
- **家庭词库**。多台电脑和手机各有本地词库，可选用独立的 Go 服务合并增量。Dart 处理连接、变更计划和冲突选择，C++ 负责采集及事务应用。协议见[家庭词库说明](lan-database-sync.md)。
- **分段计时**。两个 Flutter 工程复用 [ReviewClock](../study_ui/lib/review_clock.dart)，每条有效评分最多贡献一次计时。详见[学习记录](study-records-design.md)。

## 2. 目录

| 路径 | 职责 |
| --- | --- |
| `core/include/wordsprout/common` | Result、ID、时间、字符串 |
| `core/include/wordsprout/domain` | 实体、枚举、调度器、校验、设置 JSON |
| `core/include/wordsprout/app` | `Core` 应用门面、会话状态、备份流程 |
| `core/include/wordsprout/infra` | SQLite、schema、仓储、媒体、ZIP、锁、ECDICT、局域网服务 |
| `core/include/wordsprout/c_api` | 稳定 C ABI |
| `core/src` | 与头文件镜像的实现 |
| `app` | Flutter 桌面与手机端、原生平台通道、家庭词库同步 |
| `study_ui` | 多端通用的分段计时、统计模型和简版图表 |
| `server` | Go 家庭词库服务、Windows 安装和配对脚本 |
| `tv` | Flutter Android TV 客户端 |
| `resources/ecdict` | 本地生成的 ECDICT 数据与说明（git 忽略 sqlite） |
| `tests` | Catch2 测试 |
| `tools/wscli` | 本地调试 CLI |
| `docs` | 产品、架构、开发与 ADR |

## 3. 关键设计

### 3.1 数据目录与恢复

以下以 Mac 为例，其他平台路径见[开发指南](development.md)。

```text
~/Library/Application Support/WordSprout/
  current                     当前 generation 的 UUID
  data/{generation}/
    wordsprout.db
    media/{profile_id}/images|audio/...
  backups/
    snapshots/                每日快照 + 手动快照
    migrations/               迁移前快照
  logs/
```

恢复不会原地覆盖数据库，而是先在 `data/.stage-*` 完成校验，再原子写入 `current`。`restore.json` 记录切换前后 generation；启动时按日志决定保留新目录还是回退旧目录。旧 generation 在恢复成功后仍保留，避免回退窗口内丢数据。

### 3.2 调度

Sprout-SRS 1 是 SM-2 变体：

- `new → learning 步骤 0/1 → review`；
- 复习遗忘进入 `relearning`；
- 长期间隔按 `hard/good/easy` 计算并四舍五入到整天；
- 间隔达到 7 天后应用 ±10% 浮动（测试注入固定值）；
- 难度因子限制在 `[1.3, 3.0]`，最长间隔按档案设置；
- 每次评分在**同一事务**内更新状态、写日志、累计当日新卡用量。

### 3.3 会话

`Core` 在内存中保存短会话（`SessionState`）：

- `buildSession` 生成起始批次并替换同档案/同组的旧批次；
- `reveal` 标记答案面已展示；未揭示不允许评分；
- `submit` 校验会话项、到期/额度、暂停/归档、可用题面；
- 同 `event_id` 重试返回原结果，不重复写日志；
- 评 `again` 的卡在到期且仍有至少两张起始卡未展示时，可追加到本批末尾一次；
- 会话在内存中保留最近一次成功评分的前置状态（`LastReviewState`），用于一次性撤销：
  恢复学习状态、归还新卡额度、标记原日志为已撤销，并把该卡放回答题面；
- 重启后会话丢弃，已评分数据已落库。

### 3.4 题面降级

- 成人方向 `word_to_meaning` 始终可用（单词必填）。
- 儿童方向优先 `image_to_word`；图片缺失但有释义时降级为 `meaning_to_word`。
- 只有图片且文件缺失的卡保留学习状态，但从队列中排除；补图或补释义后沿用原到期时间。

### 3.5 分组到期数与随机听写

- `groups.list` 的 `due_count` 不再只做 SQL 计数：核心按与 `buildSession` 相同的时间点
  和筛选顺序分页读取到期卡，逐张执行题面降级判断。暂停、未首次学习和缺图且无释义的卡
  不会出现在首页数字里。
- 听写在核心中完成候选过滤和随机抽取，但不创建复习会话。候选条件只有：未归档、未暂停、
  有可用录音或已启用本机朗读。返回的卡只用于播放和拼写练习，不写 `review_logs`、
  `learning_states` 或 `daily_new_usage`。
- 抽取数量由 UI 先查询可听写总数，再按用户选择调用；随机顺序不进入数据库，刷新即失效。

### 3.6 备份

- 永久删除先提交数据库变更，再删除无引用媒体；若清理中断，家长区可再次执行「清理未使用
  的媒体」重试（10.5）。
- 快照使用 SQLite Online Backup API，避免复制写入中的数据库。每日快照保留 7 份，
  迁移前快照保留 3 份；两类快照都出现在快照列表里，数据库打不开时可从任一份恢复。
- 完整备份为 STORE ZIP：`manifest.json` + `wordsprout.db` + 被引用媒体。
- v1.1 的词典不进入备份：卡片保存的是选填后的文本，恢复后不依赖词典文件。
- 清单记录格式版本、schema 版本、导出时间、路径、大小和 SHA-256。
- 导出先写临时文件，校验后原子改名为目标 ZIP；失败保留旧备份。
- 恢复预检校验 manifest、路径、大小、哈希、数据库完整性与外键，并在暂存副本上跑一次
  兼容迁移，确认旧备份能升级后才切换；快照预检会列出缺图/缺音影响到的卡片词。
- 数据库打不开（损坏、迁移失败、schema 比应用新）时核心不返回空句柄，而是进入降级状态：
  保留锁与路径，`app.info` 报告 `degraded/recovery_reason`，只放行快照与 ZIP 的预检/恢复
  命令；桌面据此展示「数据暂时打不开」恢复页，恢复成功后同一句柄恢复可用（产品设计
  6.8 / 7.5 / 11 的恢复用例）。
- v1.3 起，生词收件箱草稿的图片/录音也进入完整备份与快照预检；它们不在 `media` 表里，
  由恢复检查按 schema 版本额外读取 `inbox_drafts`。

### 3.7 离线词典（v1.1，v1.5.1 双向查词）

- 发布包附带裁剪后的 ECDICT 1.0.28 SQLite，由 `scripts/setup/fetch_ecdict.sh` 生成，
  git 忽略约 32 MiB 数据文件。
- v1.5.1 起只保留常用核心（`collins`/`bnc`/`frq`/`oxford`/考试标签）及其变形，
  共 108,357 条；丢弃带空格的多词短语和长尾术语。反查表 `stardict_cn` 保存
  138,227 条中文词条到英文词头的映射。
- 核心用 `Database::open_read_only` 打开，只用 trim + 大小写归一后的精确词头
  查询英文；输入含 CJK 时改用中文反查：先精确匹配 `term`，再按前缀补足候选，
  按词条长度和常用度排序。
- `stardict_cn` 缺失时英文查词仍可用，中文反查返回空列表；文件缺失或损坏时
  返回 `available=false` 的中文原因，录入表单仍可手填；不在打开应用时失败。
- 查词只更新表单草稿，只有「保存」才会写卡片。

### 3.8 电视共享

- 默认在 UDP 47830 发现主机或待配对的电视。配对时电视显示一次性六位码，主机向电视的配对端口提交请求。配对后的电视使用 HTTP 访问共享主机，默认端口 47820。
- 主机统一选卡、调度和记账。电视只读取已共享的档案与分组，按主机保存待回传评分。事件 ID 保证幂等。过期租约或状态冲突可能产生仅保留历史的记录。
- `study_stats_v1` 表示可以读取共享范围最近和未来各七天的汇总。统计不创建租约，不返回单卡评分明细。详见[电视协议](sync-protocol.md)。

### 3.9 复制卡片给家人（v1.3）

- 核心在目标分组创建全新的卡和 `new` 学习状态；备注、评分历史和学习进度留在源档案。
- 图片/录音通过媒体导入重新落盘并计算哈希，与源卡完全独立；失败时删除已导入的文件，
  目标分组保持原样。
- 查重沿用分组内 `term_normalized` 唯一规则；冲突时不写任何数据，返回目标已有卡 id。
- 复制是单事务写入卡片、学习状态和媒体索引。

### 3.10 生词收件箱（v1.3）

- `inbox_drafts` 按档案保存单词草稿，只要求英语单词；释义、图片、音标、例句、来源、
  备注可选，建议目标分组可为空。
- 草稿媒体文件直接放在 `media/{profile}/` 下，媒体索引暂存在草稿行（路径、SHA-256、
  MIME、大小），因此完整备份、快照预检和恢复都不依赖 `media` 表。
- 草稿不进入 `cards` 表，因此天然不出现在花园、复习队列和额度统计里。
- `inbox.convert` 在单事务内创建卡片、学习状态、`media` 索引并删除草稿；只有全部成功
  才移除草稿，查重失败时草稿和媒体都保留。

### 3.11 撤销上一张评分（v1.3）

- 撤销只在内存会话中可用，范围是本批最近一次已保存评分；下一次评分成功、离开批次或
  切换档案/分组即失效。
- 事务内恢复 `learning_states` 的评分前快照、必要时把 `daily_new_usage` 减一（下限 0）、
  把原日志标记为 `applied=0` 且写入 `reverted_at`，并追加 `review_undos`。
- 会话内的 `graded_cards`/`graded_set`、开花计数、重现候选和已追加的重现项同步回退，
  再把原复习项放回队列头部并标记为已揭示答案面。
- 撤销前会核对当前卡片状态与日志的评分后状态；若卡片已被重置、暂停或电视评分修改，
  则拒绝撤销，避免覆盖其他写入。

### 3.12 生成配图

[IllustrationService](../app/lib/services/illustration_service.dart) 从 Flutter 直接请求用户选择的服务商。请求携带单词、中文释义、用户提供的画面描述和生成参数。服务商、模型名、自定义地址存于 `app_settings`。密钥按服务商独立保存在 macOS 钥匙串、Windows 凭据管理器或基于 Android Keystore 的加密存储中。

`MediaService` 在本地校验和缩放返回的图片。用户预览、裁剪并选择图片后，只有保存卡片时才写入媒体目录。取消和失败会保留原表单内容。

### 3.13 学习记录与数据库版本

[迁移 v4](../core/src/infra/migrations.cpp) 在 `review_logs` 增加可空的 `recall_ms`、`answer_ms`。旧记录的 `elapsed_ms` 保持原义。新时长经电视待回传队列和家庭词库传递，不参与调度。

[统计查询](../core/src/app/study_stats.cpp) 按日志保存的学习日汇总，排除已撤销和仅记历史的事件。详细页用 `study.stats` 取得逐日结果，用 `study.dayRecords` 按卡分页。到期量取自当前排程，翻阅历史不会移动预测起点。

## 4. 并发与生命周期

- 桌面端通过 `flock` 或 Windows 独占文件句柄持有数据目录锁；第二个实例得到 `instance_locked`。
- C ABI 用一个 mutex 串行化所有调用。Flutter 从单一 isolate 调用即可。
- 小查询同步完成；导出完整备份、快照、预检与恢复通过 `Isolate.run` 在 worker isolate 上
  调用同一 C ABI（核心互斥锁串行化），UI 保持可响应并显示进度文案。
- 局域网请求用 `try_lock` 获取核心锁；拿不到时返回 503，由电视退避重试，避免阻塞 Flutter。
- 单实例、WAL、`synchronous=FULL`、事务写入由核心保证。

## 5. 取舍记录

- **JSON-over-C ABI**：用 `ws_core_call(method, json)` 代替大量结构体函数，边界稳定、易扩展；错误仍用结构化错误码 + 字符串。详见 `docs/adr/0002-json-over-c-abi.md`。
- **生成式数据目录**：恢复时整体切换目录而不是就地覆盖，详见 `docs/adr/0003-generational-data-directory.md`。
- **v1 仅 `en_word`**：数据模型保留 `zh_character`/`zh_phrase`，但 API 与 UI 在 v1 拒绝其他类型；分组类型不可变。
- **电视按批次取卡**。电视保留当前批次及待回传评分，由主机统一调度。详见[电视共享协议](sync-protocol.md)。
- **ECDICT 作为只读资源**：不把外部词典并进用户库，避免备份膨胀和恢复依赖；卡片只保存用户选填后的文本。
- **生成配图由 Flutter 直连服务商**：核心只保存 provider、模型名和自定义 URL，API Key 使用平台凭据存储，详见 `docs/adr/0005-generated-illustration-provider.md` 和 `docs/adr/0006-multi-provider-illustration.md`。

## 6. Flutter 客户端

```text
app/lib/
  main.dart / app.dart        应用入口、阶段切换、主题
  core/                       C ABI 绑定、JSON 客户端、CoreException
  models/                     Profile/Group/WordCard/Session/Dictation/Backup...
  state/                      AppState（ChangeNotifier）+ AppScope
  screens/                    引导、档案选择、首页、复习、听写、花园、家长区
  widgets/                    头像、阶段徽章、长按入口、表情选择、截图裁剪
  services/                   媒体、平台通道、配图与家庭词库同步
  theme/                      暖色设计系统
```

- `AppState` 持有当前档案、分组、首页与花园摘要、同步状态和 CoreClient；不复制核心调度状态。
- 屏幕通过 `AppScope.of(context)` 读取状态；写操作直接调用 `CoreClient`，随后 `refreshAll()`。
- 耗时的备份和恢复可从工作 isolate 调用 C ABI；FFI 层负责 UTF-8 字符串和错误结构的内存释放。
- Dart 将静态图缩放到最长边 1600 px，并原样保留符合尺寸限制的 GIF。卡片编辑时生成
  320 px 静态缩略图。核心校验文件头、复制文件并计算 SHA-256，缩略图以
  `{image_path}.thumb.{ext}` 保存并随媒体进入备份。花园和列表优先读取缩略图，复习读取
  原图以播放 GIF。
- 首页分组到期数由核心只读查询；页面每 30 秒和回到前台时刷新，不依赖后台常驻计时器。
- 听写是纯 UI 练习流程：题目、作答和结果都只使用 `study.dictation` 返回的卡片快照，
  不调用 `study.submit`，因此不会改变调度。
- v1.3 新增首页「生词收件箱」入口和 `InboxScreen`；录入/编辑表单复用 `CardEditScreen`
  的草稿模式，保存草稿只调用 `inbox.*`，转卡由核心完成查重和媒体迁移。
- 内容管理详情页的「复制给家人」先选择另一个档案与同类型分组，再调用 `cards.copy`。
- 复习页在每次评分成功后提供「撤销上一张」，调用 `study.undo` 后直接回到该卡答案面。
- 详细学习记录由 `StudyRecordsScreen` 展示。儿童首页和电视使用 `WeeklyRecords`，家长区可查看当前儿童档案的完整记录。

## 7. macOS 平台层

`AppDelegate.swift` 通过 `MethodChannel("wordsprout/platform")` 提供文件选择、保存路径、打开文件夹、录音、播放和离线朗读。这样不需要额外 Flutter 插件，也避免网络字体或在线 TTS。

- `AVAudioRecorder` 录音为 M4A，达到 10 秒自动停止。
- `AVAudioPlayer` 播放家长录音；`AVSpeechSynthesizer` 使用 `en-US` 本机 voice 兜底。
- `readClipboardImage` 从 `NSPasteboard` 读取 PNG/TIFF/文件图片并写入临时 PNG，Dart
  侧统一做体积、尺寸、解码和裁剪；应用不申请额外剪贴板插件。
- `Security` 框架负责本机凭据。网络能力包括本地电视共享、可选的家庭词库和用户主动发起的生成配图。
- 核心动态库以通用二进制放入 `Contents/Frameworks`。当前 macOS 构建未开启 App Sandbox，使用临时签名，未公证。

## 8. 测试层次

| 层 | 工具 | 重点 |
| --- | --- | --- |
| 领域 | Catch2 | 状态机、边界、日界、校验 |
| 持久化 | Catch2 | schema、迁移、隔离、约束、级联 |
| 应用 | Catch2 | 会话、额度、幂等、备份恢复 |
| 桥接 | Catch2 + Dart FFI test | 字符串所有权、错误码、首次流程 |
| UI | flutter_test | 引导→复习→花园→家长区长按；v1.4 生成/预览/使用/失败/取消 |
| 跨设备 | Go 测试、Flutter 集成测试 | 数据迁移、真实配对、断网重传、分段用时与冲突 |
| 打包 | [GitHub Actions](releases.md) | 五个平台、Windows 启动测试、APK 签名与校验文件 |
