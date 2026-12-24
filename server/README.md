# 词芽词库同步服务器

1.6.4 的 Windows x64 服务提供局域网发现、HTTPS 配对、SQLite 词库快照、增量和媒体同步。Mac 和 Android 可在词芽 App 的「多设备同步」配对、预览首次合并，并在前台自动交换增量。`library` 命令可用于诊断和批量备份。电视共享继续使用原端口。

## 学习记录升级

本版把词库数据库从 v3 升至 v4，每条评分可带回忆和核对毫秒数。升级前请保留完整备份。使用家庭词库时，先停止各端同步，再更新服务器与参与同步的所有客户端，一起恢复同步。旧版桌面和手机客户端对同步字段做严格校验，无法接收新版记录。电视仍可向旧主机评分，但旧主机不保存分段用时，也不提供学习记录页。回退旧版客户端或服务器时需使用升级前的备份。

## Windows 安装

在家庭网络上将选定网卡设为「专用」。解压 `WordSprout-Sync-1.6.4-windows-x64.zip`，用管理员 PowerShell 在解压目录运行以下命令。将 `Wi-Fi` 换成实际网卡名称。

```powershell
Get-NetConnectionProfile | Format-Table InterfaceAlias, NetworkCategory
.\install-windows.ps1 -InterfaceAlias 'Wi-Fi'
Get-Service WordSproutSync
```

如果 PowerShell 阻止了解压后的脚本，确认发布包来源后，可以在当前窗口运行 `Unblock-File -LiteralPath .\install-windows.ps1, .\windows-pairing.ps1` 和 `Set-ExecutionPolicy -Scope Process RemoteSigned`，再执行安装。

安装脚本将程序放在 `%ProgramFiles%\WordSprout Sync`，以 LocalService 账户运行，启动类型为自动。服务用 `%ProgramData%\WordSprout\Sync` 保存密钥和设备记录。防火墙规则仅允许选定网卡上 Private 配置文件的本地子网访问服务。安装支持 `-Port` 自定义 HTTPS 端口，Android 广播发现仍使用 UDP `47840`。

### 从词芽 App 加入

1. Windows 上打开桌面的 **WordSprout Sync - Pair a device**。窗口会显示四组配对码，每次有效 5 分钟，只能使用一次。
2. Mac 或 Android 上打开「家长区 → 多设备同步」。新装的设备可从欢迎页点「加入家庭词库」。App 会自动搜索词库同步服务器，输入配对码后点「配对并预览」。搜索无结果时，可输入配对窗口上的地址。
3. 查看两边的档案、卡片和同名候选，确认需要归并的条目与差异保留方向。词芽回到前台时尝试同步，断网时仍可录入和复习。发生同字段冲突时，在同步页选择保留本机或服务端版本。重名、删除和引用关系等结构性冲突需先修改本地词库，再在同步页重试。
4. 连接成功后，同步页顶部会显示状态及上次成功时间。「连接详情」可以查看和更改地址，也可以重新配对。

也可以先以前台模式运行：

```powershell
.\wordsprout-syncd.exe serve -interface 'Wi-Fi' -data "$env:LOCALAPPDATA\WordSprout\SyncDev"
```

控制台模式带 `-interface` 时同样要求 Private 网络。测试本机配对时可省略 `-interface`，此时只监听 `127.0.0.1`。控制台测试与已安装服务可以使用不同数据目录和端口。

### 升级已安装的服务

在管理员 PowerShell 解压新版，停止服务并替换原位置的程序和配对窗口脚本。已有词库、证书、设备、网卡与端口沿用原配置。

```powershell
Stop-Service WordSproutSync
$installDir = Join-Path $env:ProgramFiles 'WordSprout Sync'
Copy-Item -LiteralPath .\wordsprout-syncd.exe, .\windows-pairing.ps1 -Destination $installDir -Force
Start-Service WordSproutSync
& (Join-Path $installDir 'wordsprout-syncd.exe') version
```

如果从没有广播兜底规则的预览版升级，可在最后一条命令后补上规则。将 `Wi-Fi` 换成服务安装时选择的网卡。

```powershell
if (-not (Get-NetFirewallRule -Name WordSproutSync-LAN-Discovery -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name WordSproutSync-LAN-Discovery -DisplayName 'WordSprout LAN Sync (Discovery fallback)' `
        -Direction Inbound -Action Allow -Program (Join-Path $installDir 'wordsprout-syncd.exe') `
        -Profile Private -InterfaceAlias 'Wi-Fi' -Protocol UDP -LocalPort 47840 -RemoteAddress LocalSubnet
}
```

## 发现与手动地址

服务在所选专用网卡上发布 `_wordsprout-sync._tcp.local.`，响应包含 PTR、SRV、TXT 和 IPv4 地址记录。TXT 包含 `proto=1`、`server_id`、`ipv4` 和 `port`。地址和端口来自实际监听的网卡。可在同一家庭网络的 Mac 上检查发布：

```bash
dns-sd -B _wordsprout-sync._tcp local
dns-sd -L '从列表复制的实例名' _wordsprout-sync._tcp local
```

Android 遇到组播搜索无结果时，会把同一 DNS-SD 查询发往当前 Wi-Fi 子网的 UDP `47840` 广播地址。Windows 只回答词芽的服务查询，并向请求设备单播回应。安装脚本为应用添加 HTTPS、mDNS 组播和广播兜底的入站规则，均限选定网卡的专用网络。配对和查询也可用 `-address 192.168.1.20:47840` 覆盖地址。Windows 事件查看器的「应用程序」日志可按 `WordSproutSync` 来源筛选。

## HTTPS 配对

在服务机上生成邀请，用可信渠道把 JSON 文件交给要加入的设备。以控制台模式使用其他数据目录时，为管理命令加相同的 `-data`。

```powershell
$server = "$env:ProgramFiles\WordSprout Sync\wordsprout-syncd.exe"
& $server invite -out "$env:USERPROFILE\wordsprout-invite.json"
```

在另一台 Windows 设备上运行配对。可省略 `-address` 来使用邀请中的地址。连接文件含设备密钥，应存到自己的用户目录。

```powershell
.\wordsprout-syncd.exe pair -invite .\wordsprout-invite.json -name '书房电脑' `
    -address 192.168.1.20:47840 -out "$env:USERPROFILE\wordsprout-connection.json"
.\wordsprout-syncd.exe info -connection "$env:USERPROFILE\wordsprout-connection.json"
```

邀请有效期 10 分钟，只能成功兑换一次。客户端在发送邀请码前固定证书公钥 SHA-256 指纹，重连时继续验证同一公钥。更换服务 IP 不需要重配。服务保存凭据哈希，配对成功后客户端应删除已使用的邀请文件。若配对结果在网络中断时丢失，管理员可撤销未保存凭据的设备并重新生成邀请。

在服务机以管理员身份查询和撤销设备：

```powershell
& $server devices
& $server revoke -id '<device_id>'
```

## 词库快照与增量

以下命令使用已配对的 `connection.json`。同一台设备的 `state.json` 保存最新已确认的词库和拉取游标，`stage` 在本地生成待上传文件和同名 `.blobs` 目录，可以断网运行。`push` 可重复提交同一文件，服务以操作 ID 去重。`pull` 逐页保存已应用的增量，再推进游标。

### 用现有备份建立词库

第一次从 App 导出完整备份，再用 `seed` 初始化空词库已有的评分、进度和额度。

```powershell
.\wordsprout-syncd.exe library snapshot -connection connection.json -state state.json
.\wordsprout-syncd.exe library stage -state state.json -backup MyWords.zip -mode seed -out first.json
.\wordsprout-syncd.exe library push -connection connection.json -batch first.json
.\wordsprout-syncd.exe library pull -connection connection.json -state state.json
.\wordsprout-syncd.exe library export -connection connection.json -state state.json -out FamilyWords.zip
```

其他设备配对后直接下载快照。如果它也已有词库，先拉到最新状态，再用 `stage -mode merge -backup OtherWords.zip -state state.json -out merge.json` 预览。相同 UUID 按同一条记录处理。发现已有值不一致时，命令生成 `merge.json.conflicts.json`，确认后用 `-prefer server` 保留服务器上的同 ID 字段，或用 `-prefer backup` 采用导入的字段，新的对象仍加入。之后使用 `push` 和 `pull` 完成合并。

各自创建的档案和组拥有不同 UUID，可用 `-map mapping.json` 指定归并到哪个现有档案、分组或卡片。映射为 `{"profiles":{"旧 UUID":"服务端 UUID"},"groups":{"旧 UUID":"服务端 UUID"}}`，需要归并卡片时可添加 `cards` 映射。若同组同词或同档案同名分组的 UUID 不同，预览会列出候选项供确认。查看 `state.json` 中的 `key` 可获得服务端 UUID。

### 补传离线编辑与处理冲突

1. 先从某个 `state.json` 导出 ZIP，并在 App 中恢复该 ZIP 后录入或复习。保留这份 `state.json` 作为编辑基线。
2. 从 App 导出编辑后的 ZIP，使用原基线执行 `library stage -state state.json -backup Edited.zip -mode offline -out edits.json`。如果确实要同步本次永久删除，加 `-delete-missing`。应保留原基线和 App 备份，直至确认合并结果。
3. 回到局域网后用 `library push -connection connection.json -batch edits.json`，再执行 `pull`。不同字段自动合并。同一张卡在同一学习状态下离线评分两次，先入库的保留下一次到期时间，后来的追加为只记历史的记录。
4. 若同一字段收到不同修改，`push` 返回冲突，原待传文件和 `edits.json.conflicts.json` 保留。用 `library resolve -batch edits.json -take server -out resolved.json` 或 `-take local` 明确选择后，再上传 `resolved.json`。删除和重名等结构性冲突需复核原备份并重新暂存。

完整快照目前用单次 JSON 下载，增量按完整事务分页。CLI 的单个快照或上传上限为 64 MiB，图片和录音按 SHA-256 单独传输，每个文件上限为 10 MiB。导出的 ZIP 包含媒体，可以通过原版 App 的备份预检再恢复。

## 接口

| 方法和路径 | 请求 | 成功响应 |
| --- | --- | --- |
| `POST /replication/v1/pair-code` | JSON `code`（最后一组字符）、`device_name`。前面三组由客户端用于校验 TLS 公钥 | HTTP 201，`protocol`、`server_id`、`library_id`、`epoch`、`device_id`、`device_token` |
| `POST /replication/v1/pair` | 旧版邀请文件的 `server_id`、`library_id`、`code`、`expires_at`、`device_name` | HTTP 201，同上 |
| `GET /replication/v1/info` | `Authorization: Bearer <device_token>` | HTTP 200，以上身份字段 |
| `POST /replication/v1/bootstrap` | 配对凭据及词库和恢复代号请求头 | HTTP 200，单一 SQLite 读事务的 `seq` 和词库记录 |
| `POST /replication/v1/push` | `op_id`、`library_id`、`epoch`、`mode`、`changes` 与媒体描述 | HTTP 200，提交游标和回执。冲突时 HTTP 409，返回当前记录与字段修订 |
| `GET /replication/v1/pull?after=N` | `N` 为本地最后应用的提交游标 | HTTP 200，`commits` 和 `next` |
| `HEAD/GET/PUT /replication/v1/blobs/{sha256}` | 上传用原始文件及 `Content-Length` | 下载、存在性查询或 HTTP 204 上传回执 |

时间字段为 UTC Unix 毫秒。所有配对与查询通过 TLS 1.3。JSON 错误响应含 `error` 字段，例如邀请无效或已过期（403）、邀请已用（409）或凭据无效（401）。

同步接口要求 `Authorization`、`X-WordSprout-Library` 和 `X-WordSprout-Epoch`。服务采用现有 SQLite 表和约束投影业务记录，字段修订、删除标记、游标和回执与业务写入处于同一事务。提交日志目前保留在服务端，暂未实现日志压缩与服务器备份恢复管理。

## 构建与测试

从仓库的 `server` 目录使用 Go 1.25 或更新版本。Windows x64 可从 macOS 或 Linux 交叉编译：

```bash
go test ./...
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -o ../dist/wordsprout-syncd.exe .
```

Windows 用户可在 PowerShell 直接用 Go 构建：

```powershell
$env:CGO_ENABLED = '0'
go build -trimpath -o .\wordsprout-syncd.exe .
go test ./...
```

Windows 联调时，先验证 Private 网络下 Mac 能浏览并解析实例，随后用发现的地址配对。从 Windows 重启后确认服务恢复、旧凭据可查询，再切换为 Public 验证 HTTPS 和发布都停止。

## 卸载

在管理员 PowerShell 停止并删除服务，移除由安装脚本创建的入站规则。服务数据与程序目录留在原位置。

```powershell
Stop-Service WordSproutSync
sc.exe delete WordSproutSync
Remove-NetFirewallRule -Name WordSproutSync-LAN-HTTPS
```
