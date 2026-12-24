# ADR 0005：生成配图使用 OpenAI Images API，密钥留在 macOS 钥匙串

- 状态：已采用（v1.4）；服务商范围由 [ADR 0006](0006-multi-provider-illustration.md) 扩展
- 日期：2026-11-21

## 背景

v1.4 要在新建或编辑卡片时，按英语单词和当前中文释义生成一张配图。已确认的需求是：

- 首版只适配一家支持图片生成的服务商，服务商在开发时确定；
- 用户在设置里配置自己的 API Key 和生图模型；
- API Key 存入 macOS 钥匙串，完整备份和日志都排除密钥；
- 请求只发送单词、当前中文释义和用户为这次生成主动填写的画面描述；
- 生成失败或取消时保留原图和已填字段。

可选做法：

1. 在 C++ 核心实现通用 HTTP 客户端和多服务商适配；
2. 在 Flutter 客户端直接调用一家服务商的 HTTPS API，核心只保存模型名；
3. 由原生 Swift 层完成请求。

## 决策

采用第 2 种：**Flutter 侧的 `ImageGenerationService` 直接调用 OpenAI Images API；
钥匙串由 `AppDelegate.swift` 的 Security 框架方法读写；核心只保存模型名。**

- 首版固定 `POST https://api.openai.com/v1/images/generations`，每请求 `n=1`，默认模型
  `gpt-image-1`；用户可以修改模型名。
- API Key 的钥匙串 service/account 为 `com.wordsprout.illustration` /
  `openai-images-api-key`。
- 提示词只拼接英语单词、当前中文释义、画面描述和固定的风格/禁文字要求；不发送备注、
  例句、来源、档案名或其它卡片。
- 生成的图片由 `MediaService` 做 10 MiB/最长边 1600 px 校验和缩放，然后作为普通
  `image_source_path` 交给核心；保存卡片复用 `cards.update`，复习状态、到期时间和历史
  不变。
- 取消通过关闭当前 `HttpClient`；迟到的结果按请求令牌丢弃；展示服务端错误前把 API Key
  替换为 `***`。

## 理由

- Key 不进入 C ABI、数据库或备份，天然满足“备份和日志排除密钥”；核心也没有任何密钥
  字段可供误用。
- 核心保持离线、无第三方网络依赖；C++ 测试不需要 HTTP mock，服务层测试使用本地回环
  HTTP 服务即可验证请求、响应和取消。
- Flutter 已有图片裁剪、校验和换图流程，生成图可以直接复用。
- 一家服务商加模型名配置的范围最小；将来换服务商只需替换 Dart 客户端，不影响核心或
  卡片数据。

## 代价

- 桌面不再是“零网络请求”：用户主动生成配图时需要联网。README、关于页和隐私说明已
  更新这一边界。
- Key 会在 Dart 内存和钥匙串之间短暂存在；调试构建的 VM service 仍可能看到内存值，
  因此不应在不可信环境使用调试包。
- 依赖服务商的响应格式和模型名。客户端兼容 `b64_json` 与 `url` 两种响应，并对
  `401`/`403`、`429`、`400`/`404`/`422`、`5xx` 做错误映射，降低耦合。
- 非 macOS 目标需要新的密钥存储实现；v1 只交付 macOS 桌面。

## 备选方案

- **核心内 HTTP + 多家服务商**：需要引入 TLS/HTTP 依赖和更多密钥处理，超出 v1.4 自用
  范围，也会让核心失去“无网络依赖”的简单性。
- **原生 Swift 生图**：UI 与请求状态需要跨平台通道同步，失败、取消和预览流程更难测试。
- **只保存提示词、不调用服务**：不满足“生成配图”的验收。

## 后续

[ADR 0006](0006-multi-provider-illustration.md) 保留“Flutter 直连服务商 + 钥匙串保存密钥”
的决策，把单一 OpenAI Images 扩展为 OpenAI、MiniMax（国际版/国内版）和自定义
OpenAI 兼容端点，并给每个服务商独立的钥匙串 account。
