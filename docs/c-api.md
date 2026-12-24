# C ABI 接口说明

Flutter 通过 `dart:ffi` 调用 `libwordsprout.dylib`。当前 C ABI 版本为 1.6.3。所有字符串为 UTF-8，返回值由调用方释放。

```c
WsCore* ws_core_open(const char* data_root, const char* app_version, WsError* error);
/*
 * v1.1 起的实际入口：额外接收只读 ECDICT 路径。`dictionary_path` 可以为 NULL
 * 或空串，此时等同 `ws_core_open`，录入仍可手填。Flutter 客户端调用的是这个函数。
 */
WsCore* ws_core_open_v2(const char* data_root, const char* app_version,
                        const char* dictionary_path, WsError* error);
char*   ws_core_call(WsCore*, const char* method, const char* request_json, WsError* error);
void    ws_core_close(WsCore*);
void    ws_string_free(char*);
void    ws_error_free(WsError*);
```

`ws_core_call` 成功返回 JSON 字符串；失败返回 `NULL` 并填充 `WsError{code, message, detail}`。`code` 与 `ws::ErrorCode` 一致：

| code | 含义 |
| --- | --- |
| 0 | ok |
| 1 | invalid_argument |
| 2 | not_found |
| 3 | conflict |
| 4 | duplicate |
| 5 | archived |
| 6 | paused |
| 7 | not_due |
| 8 | database |
| 9 | io |
| 10 | unsupported |
| 11 | limit_exceeded |
| 12 | invalid_state |
| 13 | backup_invalid |
| 14 | restart_required |
| 15 | instance_locked |
| 16 | internal |

## 命令一览

### 应用与档案

| method | 请求 | 返回 |
| --- | --- | --- |
| `app.info` | `{}` | `{version, device_id, device_name, data_root, generation, now, local_date, last_warning, degraded, recovery_reason}` |
| `app.setDeviceName` | `{name}` | `{ok:true, device_name}`（1–32 个可见字符，去首尾空白，拒绝控制字符；下一包电视广播立即生效） |
| `app.clearWarning` | `{}` | `{ok:true}`（清除恢复/迁移后的一次性 `last_warning`，之后 `app.info` 不再返回） |
| `app.wipeLocalData` | `{confirm}` | `{ok:true}`（清空全部档案、媒体、快照与本机备份；`confirm` 必须为 `删除`） |
| `profiles.list` | `{}` | `[{profile, group_count, card_count}]` |
| `profiles.get` | `{profile_id}` | `profile` |
| `profiles.create` | `{name, avatar, mode}` | `profile` |
| `profiles.update` | `{profile_id, name?, avatar?, mode?, settings?, active_group_id?}` | `profile` |
| `profiles.setActiveGroup` | `{profile_id, group_id?}` | `profile` |
| `profiles.delete` | `{profile_id, confirm_name}` | `{deleted:true}` |

`app.info` 在数据库打不开（损坏、迁移失败或由更新版本创建）时仍可调用：
`degraded=true`，`recovery_reason` 给出中文原因，`device_id` 为空。此时只有
`backup.snapshots`、`backup.preflight`、`backup.preflightSnapshot`、`backup.restore`、
`backup.restoreSnapshot` 可用，其他命令返回 `invalid_state`；客户端据此展示快照/ZIP
恢复入口（产品设计 6.8）。

`profile`：

```json
{
  "id": "uuid",
  "name": "小满",
  "avatar": "🌱",
  "mode": "child",
  "active_group_id": "uuid|null",
  "settings": {
    "direction": "image_to_word",
    "new_per_day": 2,
    "session_chunk": 8,
    "auto_play_audio": true,
    "extra_grades": false,
    "max_interval_days": 180,
    "reduce_motion": false,
    "system_tts": true
  },
  "created_at": 1763700000000,
  "updated_at": 1763700000000,
  "archived_at": null
}
```

### 分组

| method | 请求 |
| --- | --- |
| `groups.list` | `{profile_id, include_archived?}` → `[{group, card_count, due_count}]`；`due_count` 与当前复习队列同一时刻、同一筛选规则（排除暂停、未首次学习和缺少可用题面的卡） |
| `groups.get` | `{profile_id, group_id, include_archived?}` |
| `groups.create` | `{profile_id, name}`（v1 固定 `en_word`） |
| `groups.rename` | `{profile_id, group_id, name}` |
| `groups.archive` / `groups.restore` / `groups.delete` | `{profile_id, group_id}` |

### 记忆卡

| method | 请求 |
| --- | --- |
| `cards.list` | `{profile_id, group_id?, search?, stage?, needs_care?, include_archived?, archived_only?, paused_only?, sort?, limit?, offset?}` |
| `cards.get` | `{profile_id, card_id, include_archived?}` |
| `cards.add` | `{profile_id, group_id, term, meaning_zh?, image_emoji?, image_source_path?, image_thumb_source_path?, audio_source_path?, reading?, example?, source?, note?}` |
| `cards.update` | 同上 + `card_id`、`keep_existing_image?`、`keep_existing_audio?` |
| `cards.archive` / `restore` / `pause` / `resume` / `reset` / `delete` | `{profile_id, card_id}` |
| `cards.history` | `{profile_id, card_id, limit?}` |

`image_source_path` / `audio_source_path` 是用户选择的**外部绝对路径**。核心会校验文件、复制到 `media/{profile}/...`，并在数据库中只保存相对路径。`image_thumb_source_path` 是 Flutter 侧生成的 320 px 缩略图，核心把它存成 `{image_path}.thumb.{ext}` 并作为媒体行一起备份；卡片 JSON 通过 `image_thumb_absolute_path` 返回。`cards.update` 中省略 `keep_existing_image` 视为移除图片；要保留旧图必须显式传 `true`。

卡片返回：

```json
{
  "id": "uuid",
  "term": "penguin",
  "meaning_zh": "企鹅",
  "image_absolute_path": "/.../media/.../x.png",
  "image_missing": false,
  "audio_missing": false,
  "usable": true,
  "prompt": "image_to_word",
  "stage": "seed",
  "paused": false,
  "needs_care": false,
  "state": {
    "state": "new",
    "due_at": null,
    "paused_at": null,
    "interval_seconds": 0,
    "ease": 2.5,
    "step": 0,
    "reps": 0,
    "lapses": 0,
    "last_reviewed_at": null,
    "scheduler_version": "sprout-srs-1"
  }
}
```

### 复习

| method | 请求 |
| --- | --- |
| `study.home` | `{profile_id, group_id}` → `{due_count, available_new_count, batch_size, total_cards, estimated_minutes, backlogged, allowance_exhausted, has_any_cards, state}` |
| `study.buildSession` | `{profile_id, group_id}`；可选 `card_id` 表示“现在学这一个” |
| `study.reveal` | `{session_id, item_id}` → `{item_id, card_id, prompt, card}`；若该卡已归档/暂停/被删或失去题面，会跳过它并返回下一题项，全部失效时返回 `not_found` |
| `study.submit` | `{session_id, item_id, event_id, rating, explicit_extra?, elapsed_ms?, recall_ms?, answer_ms?}`。后两项分别为回忆和核对的前台毫秒数。旧字段仍为翻面到按下评分的墙钟时间 |
| `study.stats` | `{profile_id, group_id?, summary_only?}` → `{profile_id, group_id, today, generated_at, days, due}`。按学习日索引，空白日省略。详见[学习记录](study-records-design.md) |
| `study.dayRecords` | `{profile_id, group_id?, date, offset?}` → `{total, cards}`。每页至多 30 张卡，同一卡的有效评分在 `events` 按时间、事件 ID 排序 |
| `study.abandon` | `{session_id}` |
| `garden.summary` | `{profile_id, group_id?}` |
| `garden.browse` | `{profile_id, group_id?, search?, stage?, letter?, needs_care?, include_archived?, archived_only?, paused_only?, sort?, limit?, offset?}` |
| `parent.overview` | `{profile_id, group_id?}` |

`garden.browse` 返回 `{cards, total, scope_total, letters}`。省略 `group_id` 时查询当前
档案的所有未归档分组。`total` 为叠加全部筛选条件后的张数。`scope_total` 为当前分组与
归档范围内的卡片数。`letters` 按 `A` 至 `Z` 和 `#` 统计，计算时忽略选中的 `letter`。

`rating`：`again | hard | good | easy`。儿童档案未开启“更多评分”时只接受 `again/good`；成人固定四档。

`study.submit` 返回：

```json
{
  "log": { "...": "..." },
  "card": { "...": "..." },
  "duplicate": false,
  "next": {"item_id":"...", "card_id":"...", "prompt":"...", "card":{}},
  "reviewed_count": 3,
  "remaining": 4,
  "distinct_cards": 3,
  "bloomed_cards": 1,
  "completed": false
}
```

`next` 为 `null` 时本批结束。`event_id` 必须由 UI 生成 UUID；同 ID 重试会返回 `duplicate:true` 且不重复写日志。

### 备份

| method | 请求 | 说明 |
| --- | --- | --- |
| `backup.snapshots` | `{}` | 列出快照 |
| `backup.createSnapshot` | `{}` | 立即数据库快照 |
| `backup.export` | `{destination}` | 导出完整 ZIP，返回预检摘要 + `path` |
| `backup.preflight` | `{zip_path}` | 校验 ZIP，不修改数据 |
| `backup.preflightSnapshot` | `{snapshot_path}` | 校验快照并列出缺失媒体 |
| `backup.restore` | `{zip_path}` | 预检 + 恢复；核心内部重新打开数据库 |
| `backup.restoreSnapshot` | `{snapshot_path}` | 快照恢复，保留当前媒体 |
| `backup.cleanupMedia` | `{}` | `{removed}`：删除没有卡片或草稿引用的媒体文件，可重复调用 |

`BackupPreflight` 字段：`valid, source, created_at, schema_version, profile_count, card_count, media_count, profile_names, missing_media, warnings`。

## v1.6.3 局域网词库复制

| 命令 | 请求 | 响应 |
| --- | --- | --- |
| `replication.capture` | `{}` | 返回本机同步记录 `rows`、摘要 `digest`、同步状态 `state`、媒体目录 `media_root` 和暂存目录 `blob_dir`。 |
| `replication.commit` | `{expected, state, rows?}` | 校验 `expected` 等于最近读取的本机摘要，然后保存同步状态。提供 `rows` 时，在同一数据库事务中应用词库记录并保存状态。成功返回 `{ok: true}`。 |

`rows` 使用 `table`、`key` 和 `values` 描述记录。客户端在提交需要的媒体前将文件暂存到 `blob_dir`。如果摘要已变化，客户端需要重新读取本机状态再合并。网络接口与配对流程见 [服务器手册](../server/README.md)。

## v1.4 新增

C ABI 版本号更新为 1.4.0。本版不新增 schema，也没有任何密钥字段。

### 生成配图的设置

| method | 请求 | 返回 |
| --- | --- | --- |
| `illustration.config` | `{}` | `{provider, model, base_url, default_provider, default_model}` |
| `illustration.configure` | `{provider?, model, base_url?}` | 同上 |

- `provider` 可选 `openai`、`minimax`、`minimax-cn`、`custom`，默认 `openai`；
  `minimax` / `minimax-cn` 的默认模型为 `MiniMax-H3-Image`，其余为 `gpt-image-1`。
- 设置保存在 `app_settings`：`illustration_provider`、`illustration_model` 和
  `illustration_base_url`（仅 `custom` 使用），随数据库和完整备份保存；恢复备份后沿用。
  旧数据库只有 `illustration_model` 时按 `openai` 读取；`configure` 不带 `provider`
  时沿用当前服务商，旧客户端只发 `model` 仍然可用。
- 模型名会去掉首尾空白。为空、只含空白、超过 100 字符或包含空白/控制字符时返回
  `invalid_argument`，已保存的设置保持不变。`provider` 不在允许列表中同样返回
  `invalid_argument`。
- `custom` 的 `base_url` 必须是完整的 `https://` 地址（不能带账号密码、片段或空白），
  最多 500 字符；从未保存过且缺失，或格式不符时返回 `invalid_argument`。只改模型而
  省略 `base_url` 时沿用已保存的地址。非 `custom` 服务商传入的 `base_url` 会被忽略并
  清空。URL 会随 `app_settings` 进入数据库和完整备份，因此不能用来代替 API Key；
  密钥仍应放在钥匙串。
- **API Key 不经过 C ABI。** 桌面客户端通过 macOS 钥匙串读写密钥，每个服务商一个
  account（`openai-images-api-key`、`minimax-images-api-key`、
  `minimax-cn-images-api-key`、`custom-images-api-key`）；核心、数据库、备份和日志都
  不会包含密钥。
- 生图请求本身由 Flutter 客户端直接向所选服务商发起；生成后的图片按普通
  `image_source_path` 交给 `cards.add` / `cards.update`，沿用现有媒体校验、落盘和备份流程。

## v1.3 新增

C ABI 版本号更新为 1.3.0。

### 复制卡片给家人

| method | 请求 | 返回 |
| --- | --- | --- |
| `cards.copy` | `{profile_id, card_id, target_profile_id, target_group_id}` | 目标分组里新建的 `card` |

- 复制英语单词、中文释义、图片或表情、音标、录音、例句和来源。
- **不复制**个人备注（`note`）、评分历史和学习进度。目标卡从 `new` 开始，首次评分时
  计入目标档案的新卡额度。
- 图片和录音在目标档案下重新落盘，是独立副本；之后编辑或删除源卡不会影响目标卡。
- 目标分组必须与源分组是同一学习类型且未归档；复制到源分组本身返回
  `invalid_argument`。
- 目标分组已有同表单（去除首尾空白、英文大小写不敏感）的未归档卡时返回 `duplicate`，
  `detail` 是目标已有卡 id，目标分组保持原样。

### 生词收件箱

| method | 请求 | 返回 |
| --- | --- | --- |
| `inbox.list` | `{profile_id}` | `[draft]`，按创建时间倒序 |
| `inbox.save` | `{profile_id, draft_id?, group_id?, term, reading?, meaning_zh?, image_emoji?, image_source_path?, audio_source_path?, keep_existing_image?, keep_existing_audio?, example?, source?, note?}` | `draft` |
| `inbox.delete` | `{profile_id, draft_id}` | `{ok:true}` |
| `inbox.convert` | `{profile_id, draft_id, group_id}` | 新建的 `card` |

`draft`：

```json
{
  "id": "uuid",
  "profile_id": "uuid",
  "group_id": "uuid|null",
  "term": "penguin",
  "reading": "/ˈpeŋ.ɡwɪn/",
  "meaning_zh": "企鹅",
  "image_emoji": null,
  "example": "",
  "source": "",
  "note": "",
  "image_absolute_path": "/.../media/.../x.png",
  "audio_absolute_path": null,
  "image_missing": false,
  "audio_missing": false,
  "created_at": 1763700000000,
  "updated_at": 1763700000000
}
```

- 只填写英语单词即可保存草稿；释义、图片、分组都可以之后再补。`group_id` 是建议目标
  分组（可为 `null`），转换前用户可以改选。
- 草稿按档案保存，重启和完整备份恢复后仍在；不会出现在花园或复习队列，也不占用新卡
  额度。
- 草稿的图片和录音与卡片一样保存在 `media/{profile}/` 下，进入完整备份，但媒体索引
  暂存在草稿行上；转换成功后转为卡片媒体。
- 同档案已有相同单词的草稿时返回 `duplicate`（`detail` 为已有草稿 id）。更新时省略
  `draft_id` 以外的新文件字段会移除对应图片/录音，要保留旧文件必须显式传
  `keep_existing_image` / `keep_existing_audio`（与 `cards.update` 相同）。
- `inbox.convert` 复用现有查重规则：目标分组已有同词卡返回 `duplicate`，草稿保留；
  草稿缺中文释义且无图片/表情返回 `invalid_argument`；只有全部写入成功才删除草稿。

### 撤销上一张评分

| method | 请求 | 返回 |
| --- | --- | --- |
| `study.undo` | `{session_id}` | `{log, item, card, reviewed_count, remaining, distinct_cards, bloomed_cards, completed}` |

- 撤销当前批次最近一次已保存的评分；在下一次评分成功、离开批次、切换档案/分组之前可用。
  包括本批小结页：最后一张刚评完时仍可撤销。
- 在同一事务中恢复评分前的状态、步骤、到期时间、间隔、ease、reps、lapses 和
  `last_reviewed_at`；如果该评分引入了新卡，归还该评分所在日期的每日新卡额度。
- 复习历史保留原日志，但标记 `applied=false`、`reverted_at=<撤销时间>`，并追加一条
  `review_undos` 记录；已撤销的评分不再计入有效统计。
- 撤销后返回答题面：`item` 的 `item_id` 与刚评分的复习项相同，`item.card` 是最新卡片
  快照，UI 可以直接重新评分（不需要再调用 `study.reveal`）。
- 重复撤销、没有可撤销评分、离开批次或卡片状态在评分后已被改变时返回
  `invalid_state` 或 `not_found`。
- `cards.history` 的每条日志现在包含 `applied`（bool）、`reverted_at`（int|null）。旧备份
  迁移后 `applied` 为 `true`、`reverted_at` 为空。

### schema v3

- 新增 `inbox_drafts`：按档案保存单词草稿，含可选的建议分组和媒体路径/哈希/类型/大小。
- `review_logs` 新增 `reverted_at`（可空）；新增 `review_undos` 记录撤销操作，外键级联到
  原日志。
- v1/v2 数据库与备份在打开或恢复后自动迁移到 v3；迁移前照常生成快照。

## v1.2 新增

### 随机听写

| method | 请求 | 返回 |
| --- | --- | --- |
| `study.dictation` | `{profile_id, group_id, count}` | `{available_count, cards:[card]}` |

- `count` 为请求抽取的张数；`count=0` 只返回可听写的总数，`cards` 为空；`count<0` 返回
  `invalid_argument`。
- 候选范围：当前档案、分组未归档、卡片未归档、未暂停，并且有可用录音或该档案启用
  `system_tts`。返回的卡已经随机排序且不会重复；不足时按实际数量返回。
- 这是练习接口：不创建会话、不写评分日志、不改变学习状态、到期时间、步骤、计数或
  每日新卡额度。UI 不应再对返回的卡调用 `study.submit`。
- 播放由 UI 负责：优先使用 `audio_absolute_path`，缺失时按档案设置使用本机朗读。

```json
{
  "available_count": 7,
  "cards": [
    {
      "id": "uuid",
      "term": "penguin",
      "audio_absolute_path": "/.../media/.../x.m4a",
      "audio_missing": false,
      "state": {"state": "review", "due_at": 1763796000000}
    }
  ]
}
```

## v1.1 新增

### 离线查词（v1.1，v1.5.1 双向）

| method | 请求 | 返回 |
| --- | --- | --- |
| `dictionary.lookup` | `{word}` | `DictionaryLookup` |

`DictionaryLookup`：

```json
{
  "available": true,
  "path": "/.../Resources/ecdict/ecdict.sqlite",
  "reason": "",
  "query": "BANK",
  "direction": "en-zh",
  "entries": [
    {
      "word": "bank",
      "phonetic": "bæŋk",
      "translation": "n. 银行, 堤, 岸\n[医] 库",
      "meanings": ["n. 银行, 堤, 岸", "[医] 库"],
      "definition": ""
    }
  ]
}
```

- `direction` 由输入决定：含 CJK 时为 `zh-en`，否则为 `en-zh`。`word` 为空（或只有
  空白）时返回 `invalid_argument`。
- `en-zh`：去掉首尾空白、忽略英文大小写，只做精确词头查询，返回英文词头和中文释义。
- `zh-en`：先精确匹配中文词条，再按前缀补足候选，按词条长度和常用度排序；返回的 `word` 是英文
  词头，UI 选中后回填「英语单词」和「中文释义」。v1.5.1 的词典只索引常用词原形。
- 词典文件缺失或损坏时 `available=false`，`reason` 为中文提示，调用仍然成功；UI 继续允许手填。
  词典缺少 `stardict_cn` 时英文查词正常，中文反查返回空 `entries`。
- `translation` 保留 ECDICT 原始多行文本，`meanings` 是 UI 可直接展示的分行候选。
- 词典是独立只读 SQLite，不进入用户数据库、备份或档案隔离范围。

### 电视共享复习

| method | 请求 | 返回 |
| --- | --- | --- |
| `sync.status` | `{}` | 桌面共享设置、运行状态、地址、设备、活动租约 |
| `sync.configure` | `{enabled, port, profile_id?, group_id?}` | 同 `sync.status`；保存设置并恢复（取消暂停） |
| `sync.setPaused` | `{paused}` | 同 `sync.status`；只暂停/恢复运行中的 HTTP 与主机广播，不改 `enabled`/档案/分组/端口 |
| `sync.discover` | `{}` | 约 2 秒内发现的电视 `[{pairing_id,name,host,port,expires_at}]` |
| `sync.pair` | `{pairing_id, code}` | `{ok, device}` |
| `sync.revokeDevice` | `{device_id}` | `{ok:true}` |
| `sync.endLease` | `{}` | `{ok:true}` |

`sync.status`：

```json
{
  "enabled": true,
  "running": true,
  "paused": false,
  "port": 47820,
  "host": "192.168.1.5",
  "hosts": ["192.168.1.5"],
  "profile_id": "uuid",
  "group_id": "uuid",
  "profile_name": "小满",
  "group_name": "英语单词",
  "devices": [
    {"id": "uuid", "name": "客厅电视", "paired_at": 1763700000000,
     "last_seen_at": 1763700100000, "revoked_at": null}
  ],
  "active_lease": {"id": "uuid", "device_id": "uuid", "created_at": 1763700000000,
                   "expires_at": 1763700900000, "card_count": 6},
  "batch_card_count": 6,
  "error": ""
}
```

- `sync.configure` 开启后会启动局域网 HTTP 服务；应用下次启动时按 `sync_enabled` 自动启动，
  并把 `paused` 重置为 false。
- `sync.setPaused` 是主页分享图标使用的运行时开关：暂停时停止 HTTP 服务、主机广播和端口，
  但保留 `enabled`、档案、分组和端口设置；恢复时重新监听。手机端同时停止/启动电视共享前台服务。
  暂停状态保存在 `app_settings.sync_paused`，App 重启后仍是暂停；在设置页重新保存共享设置
  （`sync.configure`）会清除暂停并恢复共享。
- 端口被占用时返回错误，`sync.status.error` 记录原因；应用本身仍可正常打开。
- 桌面复习 `study.buildSession` 在活动租约存在时返回 `conflict`；请求带 `"force": true`
  时结束电视租约并接管。
- 电视协议（配对、租约、媒体、评分回传）见 `docs/sync-protocol.md`，不通过 C ABI 直接暴露。

### schema v2

- `review_logs` 增加 `applied`、`source`、`device_id`。电视迟到或租约失效的评分写为
  `applied=0`，保留历史，不改变调度和成长统计。
- 新增 `sync_devices`、`sync_leases`。设备只保存 token 的 SHA-256。
- 旧 v1 备份和数据库在打开或恢复后自动迁移到 v2。

## v1.6：Android 主机与语音格式

v1.6.0 不改变现有命令的语义，只做向后兼容的扩展：

- `app.info` 新增 `device_name`（电视主机列表显示名，默认 `词芽`）。`app.setDeviceName` 保存
  用户改名；Android 首次启动用手机型号，macOS 用电脑名。广播的下一包立即使用新名字。
- `ws_core_version()` 返回 `1.6.3`。
- 恢复备份或快照后，核心把这次恢复视为**新副本**：重新生成 `device_id`、恢复默认设备名、
  强制 `sync_enabled=0`、结束所有租约并清空 `sync_devices`。`last_warning` 会说明电视需要
  重新配对。这样两台设备不会以同一个 `desktop_device_id` 出现在电视主机列表里。
- 合成语音的容器由平台 provider 决定：macOS 仍是 `audio/mp4`（`.m4a`），Android TTS 是
  `audio/wav`（`.wav`）。同步批次与 `/v1/media/.../speech` 响应中的 `mime` 反映真实格式；
  没有语音时字段仍为 `null`。
- 共享开启时额外广播 `wordsprout-host`（见 [sync-protocol.md](sync-protocol.md)），不新增
  C ABI 命令。
