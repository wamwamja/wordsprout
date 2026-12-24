# 电视共享复习：配对与局域网协议 v1

macOS、Windows 或 Android 手机运行词芽 App，充当电视的主机。电视领取到期卡和额度内的新卡，缓存后可断网复习，再按顺序回传评分。也可抽取图卡跟读，或查看共享分组的 7 天学习摘要。多设备间复制完整词库使用独立的[家庭词库同步服务](lan-database-sync.md)。

- 协议版本 `proto = 1`。使用 HTTP/1.1 与 UTF-8 JSON，媒体响应为二进制。**配对码、令牌和学习数据以明文传输，只在可信家庭局域网开启。**
- 主机 HTTP 默认端口为 `47820`，可在设置中修改。TV 配对时监听 TCP `47831`。双向发现广播均使用 UDP `47830`。
- 时间戳为 Unix 毫秒整数。主机按本地时间凌晨 04:00 划分学习日。ID 使用 UUIDv7，评分事件 ID 由 TV 生成，重传时保持不变。

## 1. 配对流程

### 1.1 TV 进入配对

1. 生成 `pairing_id`（UUIDv7）和一次性 6 位数字码（允许前导零，有效期 120 秒）。
2. 启动配对 HTTP 服务，在电视上显示 6 位码。
3. 每 1.5 秒向 `255.255.255.255:47830` 广播发现包，直到配对成功、取消或过期。

```json
{
  "service": "wordsprout-tv",
  "proto": 1,
  "pairing_id": "019a...",
  "name": "客厅电视",
  "port": 47831,
  "expires_at": 1763700000000
}
```

广播不含 6 位码。连续输错 5 次后本次配对立即失效，需要重新开始。

### 1.2 主机发现并确认

主机「家长区 → 电视共享 → 配对新电视」调用 `sync.discover`，在约 2 秒内收集广播，
按 `pairing_id` 去重并丢弃已过期的条目。用户选择电视、输入电视上的 6 位码后确认。

主机为 TV 生成 UUIDv7 格式的 `device_id` 和一个 `device_token`（32 字节随机数编码为 64 个十六进制字符），再向 TV 发送配对请求。

```http
POST http://{tv_host}:{tv_port}/v1/pair
Content-Type: application/json

{
  "code": "042913",
  "pairing_id": "019a...",
  "device_id": "019b...",
  "device_name": "客厅电视",
  "device_token": "64hex",
  "desktop_device_id": "019c...",
  "desktop_name": "MacBook",
  "desktop_host": "192.168.1.5",
  "desktop_port": 47820
}
```

TV 校验 `pairing_id`、配对码和有效期后返回结果。

| 情况 | HTTP | body |
| --- | --- | --- |
| 成功 | 200 | `{"ok":true,"device_id":"...","device_name":"客厅电视","desktop_name":"MacBook","desktop_host":"192.168.1.5","desktop_port":47820}` |
| 码错误 | 403 | `{"ok":false,"error":"bad_code","message":"配对码不正确"}` |
| 已过期 | 410 | `{"ok":false,"error":"expired","message":"配对码已过期，请在电视上重新开始"}` |
| 未知配对 | 404 | `{"ok":false,"error":"not_pairing"}` |
| 请求格式错误 | 400 | `{"ok":false,"error":"bad_request"}` |
| 连续输错 5 次 | 410 | `too_many_attempts` |
| 请求体超过 1 MiB | 413 | `too_large` |
| TV 保存失败 | 500 | `storage_error` |

TV 优先用收到配对请求时的来源 IP 作为 `desktop_host`。成功后 TV 保存主机地址、端口与 `device_token`，停止配对广播。主机保存 `device_id` 和令牌摘要。`desktop_*` 是协议字段名，手机主机也使用这些字段。

### 1.3 重新配对与撤销

- 主机撤销电视后，原令牌失效。收到 HTTP 401 时，TV 将该主机标记为 `needs_repair`，其他主机不受影响。
- TV 可添加新主机，重新配对已知主机时更新该主机的凭据。备份恢复后的主机会生成新设备 ID，需重新配对。
- 共享档案或分组不可用时，请在主机上重新选择共享目标。

## 2. 共享目标

主机在同一时刻只向 TV 共享**一个档案的一个分组**。TV 可以读取以下内容。

- 共享档案的 `id/name/avatar/mode`。
- 共享分组的 `id/name`。
- 该分组内的到期卡、额度内的新卡与随机练习图卡。
- 该分组的花园摘要和最近 7 天的学习统计。

TV 不接收家长备注（`note`）、其他档案、其他分组、家长设置、逐条复习历史或备份信息。
共享目标由主机「电视共享」设置决定。

## 3. 认证

除 `/v1/pair` 外，所有请求必须带上设备的认证头。

```http
Authorization: Bearer {device_token}
```

token 缺失或无效返回 `401 {"ok":false,"error":"unauthorized"}`。主机按
`SHA-256(token)` 查设备表。设备被撤销返回 401。请求体上限 1 MiB。

主机处理请求时如果正在执行其他核心操作，可返回
`503 {"ok":false,"error":"busy","message":"电脑正忙，请稍后重试"}`。TV 应退避重试。

## 4. API

除媒体文件外，成功响应为 JSON 对象。主机错误响应通常为
`{"ok":false,"error":"code","message":"可读中文"}`，并带对应 HTTP 状态码。

### 4.1 `GET /v1/session`

TV 首页和每次刷新时调用，不创建租约。

```json
{
  "ok": true,
  "desktop_name": "MacBook",
  "study_stats_v1": true,
  "server_time": 1763700000000,
  "profile": {"id": "...", "name": "小满", "avatar": "🌱", "mode": "child"},
  "group": {"id": "...", "name": "英语单词"},
  "due_count": 4,
  "available_new_count": 1,
  "total_count": 37,
  "garden": {"total_count": 37, "sprouting_count": 8, "blooming_count": 9},
  "active_lease": null
}
```

旧版电视根据 `/v1/session` 的 `due_count` 决定是否显示「开始复习」和「再来一批」。
为兼容旧版，该字段表示当前全部可学数量，**已包含** `available_new_count` 张新卡。
上例中有 3 张到期卡和 1 张新卡。旧版主机省略新卡字段时按 0 处理。

`desktop_name` 是主机显示名，用户可修改。`active_lease` 为 `{id, device_id, created_at, expires_at, card_count}`
或 `null`。共享目标未配置或不可用（档案/分组被归档或删除）时返回
`409 {"ok":false,"error":"not_configured"}`。`/v1/lease` 同样适用。

### 4.1.1 `GET /v1/study-stats`

当会话含 `study_stats_v1: true` 时，已配对电视可读取学习记录。请求带查询参数或正文时返回 `400 bad_request`，共享目标不可用时返回 `409 not_configured`。主机从共享设置确定唯一档案、分组。只读，不创建租约。返回示例如下。

```json
{"ok":true,"profile_id":"p","group_id":"g","generated_at":1798113600000,
 "today":"2026-12-24","days":{"2026-12-24":{"total":18,"new":2}},
 "due":{"2026-12-25":12}}
```

以主机学习日为准，`days` 最多含今天及前 6 天，`due` 为明天起 7 天。缺项为零。电视校验主机与共享范围，变化后丢弃旧值。旧主机不显示入口。统计不含单词、评分等级或用时。

### 4.2 `POST /v1/lease`

电视开始复习时申请租约，默认不接管其他设备的租约。

```json
{"force": false}
```

- 只选取共享分组内未暂停、未归档、题面可用的卡，复用主机的选卡顺序。
- 批次按档案设置截取，最多 8 张。到期卡按学习中或重学中优先、到期时间、卡片 ID 排序，再按创建时间和卡片 ID 补入当天剩余额度内的新卡。
- `batch.due_count` 和 `batch.new_count` 分别是本批到期卡和新卡的张数。新卡为 `state: "new"`、`due_at: null`。
- 领取卡片不占用额度。首次评分生效时，主机按接收时所在的学习日，在同一事务内更新调度、写入日志并扣减该档案的可用额度。
- 同一档案同一时间只有一个有效租约。已有其他设备的有效租约且 `force=false` 时返回
  `409 {"ok":false,"error":"lease_active","message":"电视正在复习","lease":{...}}`。
- 同一设备重新申请会结束旧租约并生成新批次。
- 租约有效期 15 分钟。到期后 TV 仍可完成本地缓存批，但回传只记历史。

以下响应中，本批只有一张到期卡。

```json
{
  "ok": true,
  "server_time": 1763700000000,
  "lease": {"id": "...", "device_id": "...", "expires_at": 1763700900000,
            "created_at": 1763700000000, "card_count": 1},
  "profile": {"id": "...", "name": "小满", "avatar": "🌱", "mode": "child"},
  "group": {"id": "...", "name": "英语单词"},
  "batch": {
    "batch_id": "...",
    "due_count": 1,
    "new_count": 0,
    "cards": [
      {
        "item_id": "...",
        "card_id": "...",
        "term": "penguin",
        "reading": "/ˈpeŋ.ɡwɪn/",
        "meaning_zh": "企鹅",
        "image_emoji": null,
        "prompt": "meaning_to_word",
        "prompt_version": 1763690000000,
        "state_version": 1763695000000,
        "scheduler_version": "sprout-srs-1",
        "state": "review",
        "due_at": 1763695000000,
        "image": {
          "url": "/v1/media/{card_id}/image",
          "sha256": "64hex",
          "mime": "image/jpeg",
          "bytes": 18234
        },
        "audio": {
          "url": "/v1/media/{card_id}/audio",
          "sha256": "64hex",
          "mime": "audio/mp4",
          "bytes": 8012
        },
        "speech": null
      }
    ]
  }
}
```

- `prompt_version` 是生成批次时的 `cards.updated_at`。`state_version` 是
  `learning_states.updated_at`。`scheduler_version` 是
  `learning_states.scheduler_version`。
- `state` 取 `new | learning | review | relearning`。
- `image` 和 `audio` 分别指向可用图片与录音，缺失时为 `null`。`image_emoji` 可直接用作图卡。录音不可用且档案开启本机朗读时，主机可提供合成语音 `speech`，结构与 `audio` 相同。无合成音时为 `null`，旧主机可能省略。
- 没有可学卡片时返回 HTTP 200 和空 `cards`。响应中仍有 `card_count=0`、有效期 60 秒的临时租约对象，主机不会将它保存为活动租约。
- 媒体 URL 是主机上的路径，TV 用配对时保存的 `desktop_host:desktop_port` 拼接。v1.6 起
  主机广播可以在 IP 变化后自动更新这个地址。

### 4.3 `GET /v1/media/{card_id}/{image|audio|speech}`

返回二进制媒体，带 `Content-Type` 和 `Content-Length`。仅允许共享分组内该卡的
图片、录音或合成发音。macOS 合成语音使用 `audio/mp4`，Windows 和 Android 合成语音使用 `audio/wav`，TV 的 `MediaPlayer` 按文件内容解码。文件缺失或发音不可用时返回
`404 {"ok":false,"error":"media_missing"}`。
GIF 图片的媒体类型为 `image/gif`，下载内容保留原始动画。
TV 按 `sha256` 命名缓存，在 `bytes` 为正时校验字节数。

### 4.4 `POST /v1/reviews`

TV 按实际评分顺序回传同一租约下的事件。

```json
{
  "lease_id": "...",
  "events": [
    {
      "event_id": "019d...",
      "card_id": "...",
      "item_id": "...",
      "prompt": "meaning_to_word",
      "prompt_version": 1763690000000,
      "state_version": 1763695000000,
      "scheduler_version": "sprout-srs-1",
      "rating": "good",
      "reviewed_at": 1763700100000,
      "elapsed_ms": 4200,
      "recall_ms": 8000,
      "answer_ms": 2000
    }
  ]
}
```

TV 只提供 `again | good`。主机按**接收时刻**计算下一次到期时间和日志的 `local_date`。正数 `reviewed_at` 用作评分发生时间，缺失或非正时用接收时间。

`recall_ms` 从题面显示到翻面，`answer_ms` 从翻面到评分，两段均只累计前台时间。旧电视可省略。主机逐项忽略非整数、负数及超过 7 天的用时，保留评分。兼容字段 `elapsed_ms` 仍为电视从展示题面到评分的墙钟时间，不参与分段计时统计。

请求缺少 `events` 数组、题面或评分枚举无效时返回 `400 bad_request`。以下为单事件判定顺序。

| 条件 | 结果 |
| --- | --- |
| 租约不存在或属于其他设备，事件、卡片或题项 ID 无效，或使用 `hard`、`easy` | `rejected`，不写日志 |
| 已有相同 `event_id` 的评分日志 | 依原日志返回 `applied` 或 `history_only`，标记 `duplicate:true`，不重复写入 |
| 批次或题项不匹配，卡片已删除、归档、暂停或移出分组，题面或 `prompt_version` 与批次和当前卡片不符 | `rejected`，不写日志 |
| 租约已结束或过期，学习状态、`state_version` 或 `scheduler_version` 不符，旧卡尚未到期或新卡额度已耗尽 | `history_only`，保留 `applied=0` 的历史，不改变调度、统计和额度 |
| 其余 | `applied`，更新学习状态、日志和适用的新卡用量 |

主机逐条返回处理结果。

```json
{
  "ok": true,
  "server_time": 1763700105000,
  "results": [
    {
      "event_id": "019d...",
      "status": "applied",
      "duplicate": false,
      "due_at": 1763700700000,
      "state": "review",
      "message": "已记录"
    }
  ]
}
```

TV 收到上述回执后移除对应待传事件。收到 `rejected` 时还会结束本批并提示刷新。网络中断或未收到回执的事件留待重传。

### 4.5 `POST /v1/lease/release`

```json
{"lease_id": "..."}
```

结束租约，返回 `{"ok":true}`。结束页调用。失败时 TV 本地不再使用该批次。

### 4.6 `GET /v1/ping`

`{"ok":true,"server_time":...}`，使用与会话接口相同的 Bearer 凭据，不创建复习租约。
电视在前台每 5 秒探测当前主机，单次等待 3 秒，连续 3 次失败后显示离线。
成功读取会话或心跳成功都会重置失败计数。离线后继续探测，恢复时刷新首页会话。
UDP 广播用于发现主机和更新地址，广播中断不计入心跳失败。

### 4.7 `POST /v1/practice`

从当前共享分组抽一轮看图练习。请求体可省略，或传入 `{"count":5}`，允许 1–5 张，
默认 5 张。响应包含 `ok`、`server_time`、`practice_id`、`profile`、`group`
和 `cards`。卡片沿用复习批的结构，题面固定为 `image_to_word`，可包含新卡。候选卡
需要图片或表情、录音或合成发音，且未暂停、未归档。每轮不重复，候选不足时按实际张数
返回，没有候选时返回空数组。共享目标不可用时返回 `409 not_configured`。

练习不创建租约，也不回传评分。TV 缓存本轮媒体，断开连接后仍能在本轮中重播。

## 5. 主机设置与状态

主机将共享设置保存在 `app_settings` 中。

| key | 含义 |
| --- | --- |
| `sync_enabled` | `1` / `0`，开启且未暂停时随 App 启动共享 |
| `sync_paused` | 暂停状态跨重启保留，重新保存共享配置会清除暂停 |
| `sync_port` | 主机 HTTP 端口，默认 47820 |
| `sync_profile_id` | 共享档案 ID |
| `sync_group_id` | 共享分组 ID |

主机通过 `sync_devices` 保存电视授权，`sync_leases` 保存租约和批次快照。`review_logs` 中的 `source`、`device_id`、`applied` 和分段用时与评分一起保存。字段迁移和设置接口见 [C ABI 说明](c-api.md)。

### 主机存在广播

主机共享开启且未暂停时，每 2 秒向 UDP `47830` 发送一次广播。

```json
{
  "service": "wordsprout-host",
  "proto": 1,
  "desktop_device_id": "019c...",
  "name": "爸爸的手机",
  "port": 47820,
  "ts": 1763700000000
}
```

- 广播用于发现主机和更新地址，不含 token。认证仍使用配对凭据。
- 优先从 Wi-Fi/热点接口发出，并排除 `tun/utun/rmnet/ccmni` 等 VPN/蜂窝接口。
- 电视的 `HostDirectory` 按 `desktop_device_id` 更新地址与名称。主机列表中，非当前主机 8 秒未被发现时显示离线，当前主机的连接状态见 4.6。
- 旧主机和旧电视会忽略该包。重新配对也依赖 UDP 发现，请确保路由器允许设备互通。
- 关闭共享立即停止广播。主机改名后下一包即带新名字，电视无需重新配对。

## 6. TV 本地缓存与离线

### 电视本地多主机

电视维护 `hosts.json`，可保存多台主机，但同一时间只连接一台。

```json
{
  "version": 1,
  "active_host_id": "019c...",
  "hosts": [
    {
      "desktop_device_id": "019c...",
      "desktop_name": "爸爸的手机",
      "desktop_host": "192.168.1.23",
      "desktop_port": 47820,
      "device_token": "...",
      "device_id": "019d...",
      "device_name": "客厅电视",
      "paired_at": 1763700000000,
      "last_used_at": 1763700000000,
      "last_seen_at": 1763700000000,
      "needs_repair": false
    }
  ]
}
```

TV 在应用文档目录下按如下结构保存数据。

```text
wordsprout_tv/
  hosts.json                       主机列表、当前主机、各自的地址与令牌
  cache/hosts/<host_id>/batch.json 该主机的批次与已评分卡片
  cache/media/{sha256}             各主机共享的媒体缓存
  pending/events.json              按发生顺序保存评分、host_id 和 lease_id
```

- 首次启动时将旧版 `config.json` 迁为单主机列表，旧事件补上 `host_id`，旧 `cache/batch.json` 移入活动主机目录。
- 开始复习前先尝试回传当前主机的待传事件，再领取批次并缓存媒体。单个媒体下载失败不阻塞整批。断网时可使用该主机的缓存批次。
- 每次评分先写入 `pending/events.json`，再更新批次进度。恢复网络后只向原主机按租约分组回传，移除规则见 4.4。
- 切换主机时尽力释放原租约。即使仍有缓存，已结束租约的有效迟到事件也只记历史。待传期间结束页显示「待同步」，成长结果以主机确认为准。

## 7. 遥控器与两键

| 键 | 动作 |
| --- | --- |
| 中键 / Enter / D-pad center | 提示面「看答案」。答案面确认当前聚焦的评分 |
| 左 / 右 | 答案面在「再想想」「记住了」之间移动焦点 |
| 返回 | 暂停/退出确认，不直接杀进程 |
| 播放/暂停（如有） | 重播发音 |

答案面初始不聚焦任何评分，必须先左右选择，避免误触。焦点态使用粗描边、放大和高亮。

## 8. 错误与恢复

| 场景 | 主机 | TV |
| --- | --- | --- |
| 配对码错误/过期 | `sync.pair` 返回错误提示 | 继续显示原码或提示重新开始 |
| token 撤销 | 401 | 仅标记对应主机需要重新配对 |
| 共享目标不可用 | 409 `not_configured` | 显示「请回电脑设置共享分组」 |
| 主机离线 | 请求失败 | 使用缓存批继续，评分进入 pending |
| 租约冲突 | 409 `lease_active` | 提示租约已占用，可稍后重试 |
| 事件过期 | `history_only` | 显示「这次评分只记入历史」 |
| 卡已变化 | `rejected` | 删除该事件、立即结束本批并提示刷新 |
