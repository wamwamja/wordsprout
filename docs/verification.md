# 本机验证记录

> **历史验证**　以下结果截至 v1.5.1。当前测试命令见[开发指南](development.md)，各版本的发布检查见[发布工作流](../.github/workflows/release.yml)。

日期：2026-11-22；v1.5.1 补充于 2026-11-27

环境：macOS 27.2.1（Apple Silicon）、Xcode 27.2、CMake 4.3.1、Ninja 1.13、Flutter 3.50.1、Dart 3.14。

## v1.5.1 验证

- C++ 88 项、macOS Flutter 85 项、Android TV Flutter 19 项测试通过；新增反查用例覆盖精确/前缀匹配、候选去重、
  limit、缺少 `stardict_cn` 的降级，以及 C ABI 的 `direction` 序列化。
- `scripts/setup/fetch_ecdict.sh` 从 340 万条源数据生成 108,357 条词头和 138,227 条中文反查
  索引，库文件 33,251,328 字节（约 32 MiB），本机生成耗时约 3 秒。
- 用 Python `ctypes` 调用 Debug 核心和真实词典：`  BANK  `、`penguin`、`went`、`mice`、
  `children` 均命中；`苹果` 返回 `apple`/`pomme`/`cider` 等 5 条，`银行` 的 `bank`
  排在 `lombard` 之前，`企鹅` 返回 `penguin`；中文输入 `direction` 为 `zh-en`。
- 录入表单的反查测试输入「苹果」，弹窗显示「反查：苹果」，选中「n. 苹果, 家伙」后
  「英语单词」变为 `apple`、释义同时回填；英文 `BANK` 查词保持原行为。
- Release `.app` 为 `1.5.1+8`，附带 ECDICT 数据 33,251,328 字节（约 32 MiB），完整
  应用包 82 MiB（`du`），`codesign --verify --deep --strict` 通过。

## v1.5.0 验证

- C++ 87 项、macOS Flutter 83 项、Android TV Flutter 19 项测试通过。
- 「看看全部」配色与页头测试覆盖两个档案的页头颜色、网格和列表浏览区底色、阶段与
  A–Z 选中态、清除筛选后回到「全部」的状态、12 组档案的页头/按钮对比度，以及随机
  听写按钮的聚焦和加载状态。
- 「看看全部」顶部布局测试覆盖默认 1180 下的一行标题加一行工具栏、从原生标题栏下缘
  到首张卡片 118 逻辑像素（要求 ≤130）、筛选计数「1 / 12 张」与清除、920 下阶段筛选
  和结果数换行，以及长分组名截断、2 倍文字和管理页的换行工具栏。
- 在 macOS 下分别以 1180 和 920 窗口宽度截图检查「看看全部」：1180 下默认排序只有
  标题行和工具栏两行，搜索、分组、排序、阶段筛选、结果数和视图切换同排；920 下阶段
  筛选与结果数移到第二行，搜索、分组、排序和视图切换仍在第一行。
- 在 macOS 深色和浅色外观下检查「看看全部」页头与原生窗口标题栏交界，页头均为不透明
  档案混色且无深色横条；「随机听写」按钮均为深绿实底、白色图标和文字。
- 双帧 GIF 验证覆盖桌面导入、静态缩略图、局域网下载字节一致，以及桌面和电视在题面与
  答案面播放动画。电视测试使用无扩展名的本地缓存文件。实体电视播放仍待验收。
- 本地 Release 构建通过，macOS 应用为 `1.5.0+7`（附带 ECDICT），Android TV APK 为
  `1.5.0+4`。

## v1.4.1 验证

- C++ 87 项、macOS Flutter 71 项、Android TV Flutter 18 项测试通过，覆盖跨组搜索、详情分页
  重试、网格和列表的返回定位与焦点、电视常规复习和看图练习的遥控器操作与缓存发音。
- 在 Apple Silicon Mac 上用 10,000 张测试卡运行 Release 界面。网格连续测了 5 次，
  从进入花园到首屏卡片文字与缩略图就绪耗时 53.1–105.7 毫秒；列表测了 5 次，耗时
  45.8–62.3 毫秒。Release 核心同时核对了首张、页边界和末页排序。
- 用 Release 核心和回环 HTTP 验证电视配对、共享分组内 5 张无重复抽题、录音优先、Mac 合成
  AAC 下载，以及禁用本机朗读后常规复习仍可取到对应卡片、看图练习跳过无录音卡。练习前后
  学习状态和花园统计一致。
- 已构建 macOS Release 应用和 Android TV Release APK。电视和电视盒子的遥控器、扬声器播放
  及断网重播仍待实体设备验收。

## 1. C++ 核心

```text
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Debug
cmake --build build -j
ctest --test-dir build --output-on-failure
```

结果：

```text
All tests passed (2495 assertions in 88 test cases)
```

覆盖：

- Sprout-SRS 1：逐个「状态 × 评分」的转移表、1/10 分钟步骤、毕业、重学、间隔/ease 上下限、
  7 天以上浮动；
- 会话：批大小按设置（4–20）、到期卡优先于新卡、批内重现（评 again 后到期且仍有 ≥2 张起始卡
  时只重现一次）；
- 每日额度：按档案累计、显式“现在学一张”、24 小时后恢复、以及本地 04:00 日界切换；
- schema v1 初始化、v1→v3 迁移、幂等迁移、档案隔离、重复词约束、归档/恢复、外键级联
  （v2 起点的独立升级用例尚未单独编写）；
- 完整备份导出 → 预检 → 恢复到空数据目录；快照创建 → 预检 → 恢复；
- C ABI 首次流程、结构化错误、重复评分事件幂等；
- ECDICT fixture、大小写/空白归一、缺表/非法文件降级、C ABI 查词序列化、中文反查精确/前缀/去重/limit、缺少反查表降级；
- 同步租约、两键评分、事件幂等、过期租约历史、桌面接管、卡片暂停拒绝、媒体鉴权；
- 真实局域网 HTTP：UDP 发现、6 位码配对、Bearer 鉴权、会话隐私、租约冲突、评分回传、
  设备撤销；
- 恢复：数据库打不开时进入降级模式并可恢复快照、预检在副本上跑迁移、迁移快照保留 3 份、
  中断恢复校验新代完整性并回退、清空本机数据；
- 媒体：320 px 缩略图随卡片保存/复制/替换，未引用文件可重复清理；
- 会话边界：批内重现、批大小与到期优先、跨 04:00 额度、失效卡在 `reveal` 时跳过；
- v1.2 分组到期数：与复习队列同筛选规则，排除新卡、暂停卡和缺图无释义的卡；>500 张的
  分页统计路径按实现存在，但没有单独的 500+ 用例；
- v1.2 听写候选：录音或本机朗读二选一、暂停/归档排除、随机抽取不重复、题量不足时
  返回实际数量；听写前后学习状态、到期时间、计数、`reps` 和新卡额度保持一致；
- C ABI `study.dictation`：`count=0` 只查数量、超量按可用数返回、负数参数报错；
- v1.3 复制卡片：跨档案复制保留单词/释义/图片/音标/录音/例句/来源但不复制备注和进度，
  媒体在目标档案独立落盘，编辑/归档/删除源卡后目标卡仍可用；目标卡从 `new` 开始并计入
  目标档案额度；重复词、同组复制、归档目标、源媒体缺失分别返回正确错误码；
- v1.3 生词收件箱：只填单词即可保存；草稿不出现在花园/复习队列，不占新卡额度；草稿
  媒体可保留/替换/删除并在删除草稿或档案时清理；转换成功才移除草稿，查重失败或缺少
  释义/图片时草稿保留；草稿及媒体进入完整备份与快照预检，恢复后可继续转换；
- v1.3 撤销评分：新卡和长期复习卡的评分可恢复状态/步骤/到期时间/间隔/ease/lapses/
  reps/上次复习时间，新卡额度归还到评分所在日期；撤销后回到答案面可重新评分；重复
  撤销、离开批次、卡片状态被改后拒绝；原日志保留并标记 `applied=0`/`reverted_at`，
  追加 `review_undos` 审计记录；
- schema v3：新增 `inbox_drafts`、`review_undos` 与 `review_logs.reverted_at`；v1→v3
  迁移保留旧数据，迁移幂等；
- C ABI v1.3：`cards.copy`、`inbox.list/save/delete/convert`、`study.undo` 往返与错误码，
  `cards.history` 返回 `applied`/`reverted_at`，版本号为 1.3.0；
- v1.4 生图服务商设置：默认 `openai`/`gpt-image-1`；`minimax`/`minimax-cn` 的默认模型
  为 `MiniMax-H3-Image`；provider、模型和自定义 URL 持久化，重开后仍生效；只发 `model`
  的旧请求沿用当前 provider（自定义服务商保留已保存端点）；未知 provider、空/空白/
  超长/含空白或控制字符的模型名，以及首次自定义端点缺失/http/无主机/带账号密码/
  带片段/超长等非法值返回 `invalid_argument` 且保留原值；非自定义服务商的 `base_url`
  被清空；
  `illustration.config` 响应中没有任何密钥字段；未知 `illustration.*` 返回 `not_found`；
- C ABI v1.4：`illustration.config` / `illustration.configure` 往返（含新增的
  `provider`、`base_url`、`default_provider` 字段），版本号为 1.4.0。

## 2. Dart / Flutter

```text
cd app
flutter test
```

结果：

```text
All tests passed (67 tests；TV 客户端另 12 个)
```

包含：

- JSON 模型解析、模式默认设置、Draft 序列化、UUID 格式；
- 头像/阶段徽章渲染、长按 2 秒进入家长区；
- 通过 `dart:ffi` 加载 Universal `libwordsprout.dylib`，完整跑通档案 → 分组 → 卡片 → 会话 → 评分 → 重启读取 → 快照；
- Widget 层完整流程：首次引导 → 创建档案/分组 → 录入卡片 → 复习并评分 → 首页 → 花园详情 → 添加第二张卡 → 长按 2 秒进入家长区 → 学习设置 → 电视共享面板；
- 真实 ECDICT 查词：在录入表单输入 `  BANK  `，选择释义并填入音标；
- 同步模型、设备、租约和 `CoreClient` 的 `sync.status/configure` 往返；
- v1.2 首页显示「各组到期」和 `0 张到期`，并随新卡刷新；
- v1.2 `CoreClient.dictation` 通过 FFI 往返：先查可听写数量，再抽取；抽取后卡片仍保持
  已保存的 `learning` 状态；
- v1.2 听写界面在提交前不显示单词或释义，提交后显示标准拼写和答题结果，结束页显示
  答对张数与写错的词；答案比对忽略首尾空白和大小写、保留词内拼写差异；
- v1.2 图片预处理始终生成临时副本，不修改或删除用户原始截图；空图和非法图片给出错误；
- v1.3 模型解析：`InboxDraft`、`InboxDraftInput`、`ReviewLog.applied/revertedAt`、
  `ReviewUndoOutcome`、`CardEditResult`；
- v1.3 通过 FFI 的真实往返：收件箱只填单词保存 → 补全 → 转卡、查重保留草稿、删除草稿；
  跨档案复制（不复制备注、目标 `new`、重复/同组错误、删除源卡后目标仍在）；
  `study.undo` 恢复状态与额度、重复撤销返回核心错误 12、撤销后可重新评分；
- v1.3 真实 FFI Widget 测试：录入表单「存到收件箱」、草稿模式「保存为卡片」、收件箱
  转卡、复习页撤销按钮回到答案面、内容管理「复制给家人」弹窗；
- v1.4 生图提示词：只包含单词、当前中文释义和画面描述，不包含备注等其它字段；要求
  不出现文字/单词/答案；
- v1.4 生图 HTTP：`n=1`、模型与提示词请求体、Bearer 头；`b64_json` 与 `url` 两种响应；
  下载图片的请求不带 API Key；401/403、402、429、400/422、单张图 `data[].error`、非法
  响应分别映射错误；取消会中止请求；错误信息中的 API Key 被替换为 `***`；
- v1.4 生图服务：没有 Key 时 readiness 阻止生成；配置模型后按该模型请求；生成图通过
  `MediaService` 校验并返回临时 PNG；取消返回 `cancelled`；
- v1.4 服务商注册表：提供 OpenAI、MiniMax 国际版、MiniMax 国内版和自定义端点；MiniMax
  使用 `api.minimax.io`/`api.minimax.cn`、600 秒超时和独立钥匙串 account；自定义服务商
  使用保存的 https 端点和 `custom-images-api-key`；只有别的服务商的 Key 时，readiness
  会明确提示缺少当前服务商的 Key；
- v1.4 Widget：等待期间仍可编辑表单；预览后「使用此图」回填；编辑已有卡换图保存后
  `state`/`due_at`/`interval`/`reps`/`ease` 不变；失败保留原图和字段；取消后迟到结果
  不进入预览；未配置 Key 时弹出设置提示且不发起请求；
- v1.4 家长区「生成配图」：在模拟的 `wordsprout/platform` 通道上保存 API Key（写入的
  值正确、界面只显示末四位）、保存服务商和模型并读回、确认后删除密钥；切换到 MiniMax
  后先保存设置再保存 Key，Key 写入 `minimax-images-api-key` 而不是 OpenAI 的 account；
  自定义端点保存后读回，http 地址被界面拒绝且不覆盖已保存的 https 地址；不把 Key 放进
  核心。

## 3. macOS 构建

```bash
./scripts/build/embed_core.sh
cd app && flutter build macos --debug
./scripts/build/macos.sh
```

结果：

- Debug `.app` 构建成功；
- Release `.app` 于 2026-11-22 重新构建（包含配图服务商扩展）；附带 ECDICT 数据约
  281 MiB，完整应用包 331 MiB（`du`）；
- Release `.app` 于 2026-11-27 以 v1.5.1 词典重新构建；附带 ECDICT 数据 33,251,328
  字节，完整应用包 82 MiB（`du`）；
- `libwordsprout.dylib` 为 arm64 + x86_64 Universal binary，嵌入 `Contents/Frameworks` 并通过 CodeSignOnCopy 签名；
- `codesign --verify --deep --strict` 通过；
- `Info.plist` 包含 `NSMicrophoneUsageDescription`，Debug/Release entitlements 已关闭 App Sandbox、开启麦克风、网络客户端与动态库加载；
- 打包脚本把 `resources/ecdict/ecdict.sqlite` 复制到 `Contents/Resources/ecdict/` 并重新签名；
- `dist/WordSprout-1.4.0.app` 与 `dist/WordSprout-1.4.0-macos.zip`（149 MB）由同一
  Release 包刷新；zip 完整性检查通过，解压后的 app 也通过 `codesign --verify --deep --strict`；
- `codesign --verify --deep --strict` 通过（ad-hoc 签名）；
- `CFBundleShortVersionString` 为 1.4.0、`CFBundleVersion` 为 5，`Info.plist` 含
  `NSLocalNetworkUsageDescription`；Debug 包 entitlements 含 `com.apple.security.network.client`。

## 4. 运行时冒烟

用 `WORDSPROUT_DATA_DIR` 指向工作区临时目录启动 Release 应用包（v1.3 记录；v1.4 的 Debug 包构建与包内 dylib 冒烟见本节末尾）：

- 应用启动后创建 `current`、`data/{generation}/wordsprout.db`、`media/`、`backups/snapshots/daily-YYYY-MM-DD.db`；
- `PRAGMA user_version` 为 3，`inbox_drafts`、`review_undos`、`sync_devices`、`sync_leases` 存在；
- 通过 Flutter VM Service 的 `debugDumpApp` 确认首页已渲染：“小满”“英语单词”“有 2 个新条目在等你”“认识一两个新单词，今天就很好了。”；
- 日志中没有 Flutter 异常或核心错误；
- 通过 Python `ctypes` 调用应用包内 dylib 的 `ws_core_open_v2` + `dictionary.lookup`，
  `  BANK ` 返回 `bank`、`bæŋk`、`n. 银行, 堤, 岸`、`[医] 库`；
- v1.3 Release 包（1.3.0+4）再次启动冒烟：创建 `current`、数据库、每日快照和 `media/`，
  `PRAGMA user_version` 为 3，日志无 Flutter 异常或核心错误；
- 2026-11-22 用 `WORDSPROUT_DATA_DIR` 启动新 Release 包：创建 `current`、数据库、`media/`
  和 `backups/snapshots/daily-2026-11-22.db`；运行 8 秒后退出，日志无 Flutter 异常或
  核心错误；
- 通过 Python `ctypes` 调用应用包内 dylib 完成 v1.3 冒烟：`cards.copy` 到第二个档案、
  `inbox.save`（只填单词）→ 补全 → `inbox.convert`、`study.undo` 恢复新卡与额度；
  导出完整备份并在空数据目录恢复后，档案、卡片和媒体仍可用（草稿+媒体的备份恢复由 C++
  与 Flutter 测试覆盖）。
- Debug 包 (`CFBundleShortVersionString` 1.4.0、`CFBundleVersion` 5) 通过
  `codesign --verify --deep --strict`；核心 dylib 为 arm64 + x86_64 Universal；
- 2026-11-22 增量重编后 `App.framework` 的旧签名失效，按本地开发流程用
  `codesign --force --deep --sign -` 重新 ad-hoc 签名后再 verify；发布包仍由
  `scripts/build/macos.sh` 重新签名；
- 用 Python `ctypes` 调用 Debug 包内的 dylib：`ws_core_version` 返回 `1.4.0`，
  `illustration.config` 默认 provider/model 为 `openai`/`gpt-image-1`，
  `illustration.configure` 保存 `gpt-image-1-mini` 后再次读取一致，
  `app.info.version` 为传入的 `1.4.0-smoke`；
- 生图服务商冒烟：切到 `minimax` 后默认模型为 `MiniMax-H3-Image`；切到 `custom` 并保存
  https 端点后重开仍生效；http 端点返回 `invalid_argument`；只发 `model` 时沿用已保存的
  服务商和自定义端点；Release 包内 dylib 重跑同一冒烟也通过；
- v1.4 Debug 包（1.4.0+5）用 `WORDSPROUT_DATA_DIR` 启动：创建 `current`、数据库和每日
  快照，`PRAGMA user_version` 为 3，日志无 Flutter 异常或核心错误；尚未配置生图时
  `app_settings` 中没有 `illustration_provider` / `illustration_model` /
  `illustration_base_url`，`illustration.config` 返回 `openai` / `gpt-image-1`。

## 5. 尚未自动化的部分

- 真实鼠标/触摸的完整 UI 走查（首次引导→录入→复习→花园→家长区→恢复）需要人工在窗口内完成；
- 麦克风授权弹窗、系统朗读 voice 可用性、图片文件面板需要在有屏幕权限的桌面会话中确认；
- v1.2 的真实剪贴板截图（⌘⇧4 之后从系统剪贴板粘贴）、拖动裁剪和替换确认需要人工在窗口内确认；
- v1.3 的复制给家人弹窗、收件箱转卡、撤销后重新评分已有 Widget 测试，但真实鼠标操作与
  多档案家庭数据的人工走查仍需在窗口内完成；
- v1.2 听写的实际扬声器播放、录音优先于本机朗读、音量与重听体验需要人工确认；
- 10,000 张卡性能压测尚未执行；
- Android TV APK 构建成功（45.1 MB，`com.wordsprout.tv`，Leanback 入口与 cleartext 已确认），
  详见 `docs/verification-tv.md`；尚未在真实电视上侧载和人工走查；
- 真实 Android TV 上的 2–3 米可读性、D-pad 焦点、音频输出、低端盒子性能和断网切换
  仍需在自用设备上人工验收；
- 配对码错误/过期、租约冲突、网络中断已有 C++/Widget 测试，但没有在两个真实家庭网络间
  长时间跑通；
- v1.4 真实生图服务需要用户自己的 API Key，本次自动化只验证本地回环请求/响应、错误
  映射、取消和表单流程，没有向外部服务发起请求；OpenAI、MiniMax 国际版/国内版和自定义
  端点的真实出图都需要各自手动确认一次。M Plan 的图片用量只受每周额度限制；订阅 Key
  与按量 Key、国际版与国内版均不通用。钥匙串写入/读取也需在窗口内人工确认一次（保存
  Key → 重启 → 仍能生成）。本机 ad-hoc 重新签名后，系统可能再次询问钥匙串访问，选择
  「始终允许」即可。
