# 电视共享复习：配对与局域网协议 v1

主机管理卡片与复习调度。TV 拉取到期卡和额度内的新卡，缓存后可断网复习，并按发生顺序回传评分。
从 v1.4.1 起，TV 也可以抽取共享分组的图卡进行看图跟读。

- 协议版本：`proto = 1`
- 传输：家庭局域网内的 HTTP/1.1 + JSON（UTF-8），不做 TLS（自用、同一网段）
- 主机监听端口：`47820`（默认，可在设置中改）。主机可以是 Mac，也可以是 Android 手机
- 主机存在广播：共享开启时每 2 秒向 UDP `47830` 发送 `wordsprout-host`（v1.6）
- TV 配对监听端口：`47831`
- 局域网发现 UDP 端口：`47830`
- 所有时间：UTC 毫秒整数；本地日期由桌面计算
- ID：UUIDv7 文本；评分事件 ID 由 TV 生成且永不重用

## 1. 配对流程

### 1.1 TV 进入配对

TV 打开配对页时：

1. 生成 `pairing_id`（UUIDv7）和一次性 6 位数字码（允许前导零，有效期 120 秒）。
2. 在同一端口启动 HTTP 服务，显示大号 6 位码和「请在电脑上确认」。
3. 每 1.5 秒向 `255.255.255.255:47830` 广播发现包，直到配对成功、取消或过期：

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

TV 不回显 6 位码，码只显示在电视屏幕上。连续输错 5 次后本次配对立即失效，需要重新开始。

### 1.2 桌面发现并确认

桌面「家长区 → 电视共享 → 配对新电视」调用 `sync.discover`，在约 2 秒内收集广播，
按 `pairing_id` 去重并丢弃已过期的条目。用户选择电视、输入电视上的 6 位码后确认。

桌面生成：

- `device_id`：TV 的设备 ID（UUIDv7，桌面生成）；
- `device_token`：32 字节随机数的十六进制（64 字符），桌面只保存其 SHA-256。

然后桌面向 TV 发起：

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

TV 校验 `pairing_id`、码和有效期：

| 情况 | HTTP | body |
| --- | --- | --- |
| 成功 | 200 | `{"ok":true,"device_id":"...","device_name":"客厅电视","desktop_name":"MacBook","desktop_host":"192.168.1.5","desktop_port":47820}` |
| 码错误 | 403 | `{"ok":false,"error":"bad_code","message":"配对码不正确"}` |
| 已过期 | 410 | `{"ok":false,"error":"expired","message":"配对码已过期，请在电视上重新开始"}` |
| 未知配对 | 404 | `{"ok":false,"error":"not_pairing"}` |
| 请求格式错误 | 400 | `{"ok":false,"error":"bad_request"}` |

成功后 TV 保存桌面地址、端口和 `device_token`，停止广播，进入首页；桌面保存
`device_id` 和 token 哈希，配对完成。随后 TV 的所有 API 请求带
`Authorization: Bearer {device_token}`。

### 1.3 重新配对与撤销

- 桌面可随时撤销设备；撤销后该 token 立即失效（HTTP 401）。
- TV 首页提供「重新配对」；重新配对会覆盖本机保存的桌面地址和 token。
- 桌面删除档案或归档共享分组时，TV 下一次请求得到 409/404，提示回桌面重新选择共享分组。

## 2. 共享目标

桌面在同一时刻只向 TV 共享**一个档案的一个分组**。TV 只能看到：

- 共享档案的 `id/name/avatar/mode`；
- 共享分组的 `id/name`；
- 该分组内的到期卡与随机练习图卡；
- 该分组的花园摘要。

TV 永远不接收：家长备注（`note`）、其他档案、其他分组、家长设置、复习历史、备份信息。
共享目标由桌面「电视共享」设置决定；默认是当前档案和当前分组。

## 3. 认证

除 `/v1/pair` 外，所有请求必须带：

```http
Authorization: Bearer {device_token}
```

token 缺失或无效返回 `401 {"ok":false,"error":"unauthorized"}`。桌面按
`SHA-256(token)` 查设备表；设备被撤销返回 401。请求体上限 1 MB。

桌面处理请求时如果正在执行其他核心操作，可返回
`503 {"ok":false,"error":"busy","message":"电脑正忙，请稍后重试"}`；TV 应退避重试。

## 4. API

所有成功响应为 JSON 对象。错误响应统一为
`{"ok":false,"error":"code","message":"可读中文"}`，并带对应 HTTP 状态码。

### 4.1 `GET /v1/session`

TV 首页和每次刷新时调用，不创建租约。

```json
{
  "ok": true,
  "desktop_name": "MacBook",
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

### TV 侧实现补充

TV 的配对请求/响应在上面表格之外还有几个本地错误码：`too_many_attempts`（410，连续输错
5 次）、`storage_error`（500，本地保存配对信息失败）、`too_large`（413，请求体超过 1 MB）。
TV 本地缓存 `pending.json` 还额外保存 `lease_id`、`version`、`saved_at`、`rated_card_ids`
用于离线恢复；这些字段不参与桌面协议。

`active_lease` 为 `{"id":"...","device_id":"...","expires_at":...,"card_count":...}`
或 `null`。共享目标未配置或不可用（档案/分组被归档或删除）时返回
`409 {"ok":false,"error":"not_configured"}`；`/v1/lease` 同样适用。

### 4.1.1 `GET /v1/study-stats`

当会话含 `study_stats_v1: true` 时，已配对电视可读取学习记录。请求不带查询参数或正文。主机从共享设置确定唯一档案、分组。只读，不创建租约。返回示例如下。

```json
{"ok":true,"profile_id":"p","group_id":"g","generated_at":1798113600000,
 "today":"2026-12-24","days":{"2026-12-24":{"total":18,"new":2}},
 "due":{"2026-12-25":12}}
```

以主机学习日为准，`days` 最多含今天及前 6 天，`due` 为明天起 7 天。缺项为零。电视校验主机与共享范围，变化后丢弃旧值。旧主机不显示入口。统计不含单词、评分等级或用时。

### 4.2 `POST /v1/lease`

开始一批电视复习。请求体：

```json
{"force": false}
```

规则：

- 只选取共享分组内未暂停、未归档、题面可用的卡，复用主机的选卡顺序。
- 批次按档案设置截取，最多 8 张。到期卡按学习中或重学中优先、到期时间、卡片 ID 排序，再按创建时间和卡片 ID 补入当天剩余额度内的新卡。
- `batch.due_count` 和 `batch.new_count` 分别是本批到期卡和新卡的张数。新卡为 `state: "new"`、`due_at: null`。
- 领取卡片不占用额度。首次评分生效时，主机按接收时所在的学习日，在同一事务内更新调度、写入日志并扣减该档案的可用额度。
- 同一档案同一时间只有一个有效租约。已有其他设备的有效租约且 `force=false` 时返回
  `409 {"ok":false,"error":"lease_active","message":"电视正在复习","lease":{...}}`；
- 同一设备重新申请会结束旧租约并生成新批次；
- 租约有效期 15 分钟。到期后 TV 仍可完成本地缓存批，但回传只记历史。

成功响应：

```json
{
  "ok": true,
  "server_time": 1763700000000,
  "lease": {"id": "...", "device_id": "...", "expires_at": 1763700900000,
            "created_at": 1763700000000, "card_count": 4},
  "profile": {"id": "...", "name": "小满", "avatar": "🌱", "mode": "child"},
  "group": {"id": "...", "name": "英语单词"},
  "batch": {
    "batch_id": "...",
    "due_count": 4,
    "new_count": 0,
    "cards": [
      {
        "item_id": "...",
        "card_id": "...",
        "term": "penguin",
        "reading": "/ˈpeŋ.ɡwɪn/",
        "meaning_zh": "企鹅",
        "image_emoji": "🐧",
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
        }
      }
    ]
  }
}
```

- `prompt_version` 是生成批次时的 `cards.updated_at`；`state_version` 是
  `learning_states.updated_at`；`scheduler_version` 是
  `learning_states.scheduler_version`。
- `state` 是 `learning | review | relearning`（不会出现 `new`）。
- `image`/`audio` 为 `null` 表示没有可用的图片文件或录音；`image_emoji` 可直接做图卡。
- v1.4.1 增加可选的 `speech`。录音不可用且档案开启本机朗读时，桌面用本机英语语音生成 AAC
  音频，使用与 `audio` 相同的媒体引用结构。没有合成音频时为 `null`，旧客户端可忽略此字段。
- 没有到期卡时返回 `200`，`lease` 仍可存在（方便结束页展示）但 `cards` 为空。
- 媒体 URL 是主机上的路径，TV 用配对时保存的 `desktop_host:desktop_port` 拼接；v1.6 起
  主机广播可以在 IP 变化后自动更新这个地址。
- `desktop_name` 是主机的真实显示名（手机型号或电脑名，用户可改），TV 主机列表用它区分。

### 4.3 `GET /v1/media/{card_id}/{image|audio|speech}`

返回二进制媒体，带 `Content-Type` 和 `Content-Length`。仅允许共享分组内该卡的
图片、录音或合成发音。录音与 macOS 合成语音使用 `audio/mp4`；v1.6 起 Android 合成的
语音使用 `audio/wav`，TV 的 `MediaPlayer` 按文件内容解码。文件缺失或发音不可用时返回
`404 {"ok":false,"error":"media_missing"}`。
GIF 图片的媒体类型为 `image/gif`，下载内容保留原始动画。
TV 按 `sha256` 命名缓存，校验字节数（可选校验哈希）后再使用。

### 4.4 `POST /v1/reviews`

按 TV 实际评分顺序回传。请求体：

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

TV 首版只允许 `again | good`。评分在桌面**接收时刻**计算新到期时间，`reviewed_at`
仅作为设备端发生时间记录。

单事件处理规则：

| 条件 | 结果 |
| --- | --- |
| 该 `event_id` 已存在 | `duplicate`，返回原处理结果，不重复写日志 |
| 租约存在、属于该设备，但已结束或已过期 | `history_only`：写一条评分日志，`applied=0`，不改变调度 |
| 卡片当前 `state_version` 或 `scheduler_version` 与事件不符（桌面已复习/重置） | `history_only` |
| 卡片当前 `updated_at` 与 `prompt_version` 不符（题面已编辑） | `rejected`：不写日志；TV 移除该事件并结束本批 |
| 租约不存在或不属于该设备 | `rejected` |
| 卡片已删除/归档/暂停，或不属于租约分组 | `rejected`：不写日志，提示 TV 刷新 |
| 新卡回传时已无可用额度 | `history_only`，不改变进度和用量 |
| 题面或租约批次不匹配 | `rejected` |
| 其余 | `applied`：按桌面评分事务更新状态、写日志 |

成功响应：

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

`status` 取值：`applied | history_only | rejected`。重复事件返回原状态并置
`"duplicate":true`。TV 收到 `applied`、`history_only` 或重复确认后删除本地待回传
事件；收到 `rejected` 时同样删除该事件、结束本批并提示「回首页刷新后再开始新的一批」，
不会自动重试（这样撤销设备或换卡后不会永久卡住待传队列）。

### 4.5 `POST /v1/lease/release`

```json
{"lease_id": "..."}
```

结束租约，返回 `{"ok":true}`。结束页调用；失败时 TV 本地不再使用该批次。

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

## 5. 桌面设置与状态

桌面核心保存以下 `app_settings`：

| key | 含义 |
| --- | --- |
| `sync_enabled` | `1` / `0`，应用启动时自动开服 |
| `sync_port` | 桌面 HTTP 端口，默认 47820 |
| `sync_profile_id` | 共享档案 ID |
| `sync_group_id` | 共享分组 ID |

数据库新增（schema v2）：

- `sync_devices(id, name, token_hash, paired_at, last_seen_at, revoked_at)`
- `sync_leases(id, profile_id, group_id, device_id, created_at, expires_at, ended_at, batch_json)`
- `review_logs.applied INTEGER NOT NULL DEFAULT 1`
- `review_logs.source TEXT NOT NULL DEFAULT 'desktop'`
- `review_logs.device_id TEXT`

`review_logs.applied = 0` 的评分保留历史，但不参与调度和成长统计。

## 6. TV 本地缓存与离线

TV 在应用文档目录保存：

```text
wordsprout_tv/
  config.json             桌面地址、端口、token、名称
  cache/batch.json        当前批次 + 卡片字段
  cache/media/{sha256}    图片/录音
  pending/events.json     待回传事件（按发生顺序，稳定 ID）
```

- 开始复习前先尝试上传 `pending/events.json`；失败则继续。
- `POST /v1/lease` 成功后写入 `batch.json`，逐张下载媒体；单张媒体失败不阻塞批次，
  该卡按缺图降级（有释义走释义）。
- 断网时继续使用缓存批次；评分事件追加到 `pending`，界面显示「待同步 N 条」。
- 恢复网络后按原顺序回传；桌面按事件 ID 去重。只有收到 `applied`/`history_only`/
  重复确认才移除本地事件。
- 结束页的成长阶段以桌面确认的调度状态为准；待回传时显示「待同步」，不伪造开花数。

## 7. 遥控器与两键

| 键 | 动作 |
| --- | --- |
| 中键 / Enter / D-pad center | 提示面「看答案」；答案面确认当前聚焦的评分 |
| 左 / 右 | 答案面在「再想想」「记住了」之间移动焦点 |
| 返回 | 暂停/退出确认，不直接杀进程 |
| 播放/暂停（如有） | 重播发音 |

答案面初始不聚焦任何评分，必须先左右选择，避免误触。焦点态使用粗描边、放大和高亮。

## 8. 错误与恢复

| 场景 | 桌面 | TV |
| --- | --- | --- |
| 配对码错误/过期 | `sync.pair` 返回错误提示 | 继续显示原码或提示重新开始 |
| token 撤销 | 401 | 清除本地配置，回到配对页 |
| 共享目标不可用 | 409 `not_configured` | 显示「请回电脑设置共享分组」 |
| 桌面离线 | 请求失败 | 使用缓存批继续，评分进入 pending |
| 租约冲突 | 409 `lease_active` | 提示电脑正在复习，可稍后重试 |
| 事件过期 | `history_only` | 显示「这次评分只记入历史」 |
| 卡已变化 | `rejected` | 删除该事件、立即结束本批并提示刷新 |

## v1.6：多主机与主机存在广播

v1.6.0 不改变配对、租约和评分接口，只增加两项本地/广播行为：

### 主机存在广播

主机（Mac 或手机）共享开启期间，每 2 秒向 UDP `47830` 发送：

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
- 旧主机会忽略该包；旧电视也会忽略。广播被路由器隔离时仍可手动重新配对。
- 关闭共享立即停止广播。主机改名后下一包即带新名字，电视无需重新配对。

### 电视本地多主机

电视维护 `hosts.json`，可保存多台主机，但同一时间只有一台 active：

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

- 每台主机有各自的 token、电视 `device_id`、待同步评分和缓存批次；A 的评分只发给 A。
- 切换主机时尽力结束当前租约；未结束的批次留在该主机自己的目录，切回可继续。
- 某台主机返回 `401` 时只把该主机标记为 `needs_repair`，其他主机不受影响。
- 旧版 `config.json` 在首次启动时迁移为单主机列表；旧 pending 事件补上 `host_id`，
  旧 `cache/batch.json` 移入活动主机的目录。
- 媒体缓存仍全局按 `sha256` 共享，不按主机复制。
