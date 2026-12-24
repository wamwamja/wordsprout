# ADR 0006：配图服务商扩展到 MiniMax 和自定义 OpenAI 兼容端点

- 状态：已采用（v1.4 未发布修订）
- 日期：2026-11-22
- 修订：[ADR 0005](0005-generated-illustration-provider.md) 中“只适配一家服务商”的范围

## 背景

v1.4 首版只接 OpenAI Images API。用户手上已有 MiniMax M Plan（包含 H3 Image），希望
直接用自己的订阅 Key 试用；同时希望以后能填入其它兼容 OpenAI Images API 的服务，不必
每次换服务商都改代码。MiniMax 的 M Plan 订阅 Key 与按量计费的 API Key 不通用，国际版
和国内版也使用不同域名。

可选做法：

1. 只加 MiniMax，复制一份请求客户端；
2. 仍然只存模型名，在 Flutter 里用全局开关切换；
3. 核心保存 provider id、模型名和自定义 URL，Flutter 维护服务商注册表，HTTP 客户端
   复用同一套请求与响应格式。

## 决策

采用第 3 种。

- 核心的 `illustration_provider` 只允许 `openai`、`minimax`、`minimax-cn`、`custom`；
  `illustration_model` 继续保存模型名；`custom` 额外保存 `illustration_base_url`，必须
  是完整的 `https://` 地址。旧数据库只有 `illustration_model` 时按 `openai` 读取。
- Flutter 的 `IllustrationProvider` 注册表保存显示名、默认模型、固定 endpoint、钥匙串
  account 和超时；核心不保存预置 endpoint 或密钥（自定义 endpoint 除外）。
- 每个服务商一个钥匙串 account：`openai-images-api-key`、`minimax-images-api-key`、
  `minimax-cn-images-api-key`、`custom-images-api-key`；service 仍为
  `com.wordsprout.illustration`。
- 请求/响应仍走同一条 OpenAI Images 兼容路径：`POST .../v1/images/generations`、
  `n=1`、`size=1024x1024`，响应读 `data[].b64_json` 或 `data[].url`。MiniMax H3 使用
  `https://api.minimax.io` 或 `https://api.minimax.cn`，默认模型 `MiniMax-H3-Image`，
  客户端超时 600 秒。
- 402（余额/套餐额度不足）映射为“额度不足”提示，429 同时覆盖限流和 M Plan 用量上限；
  单张图返回的 `data[].error` 作为拒绝信息显示。

## 理由

- MiniMax H3 的请求字段和响应结构与 OpenAI Images 足够接近，一个客户端即可覆盖，避免
  两套几乎相同的 HTTP、取消和错误映射代码。
- provider、model、URL 都是用户可见的偏好，放核心可随数据库和完整备份保存；密钥仍只
  在钥匙串，满足 ADR 0005 的隐私边界。
- 区域作为两个预设（国际版/国内版）而不是自动探测：用户最清楚 Key 来自哪个平台，选错
  时服务商会返回 401，比猜测更可解释。
- 自定义端点让之后接入其它兼容服务不需要改客户端；强制 https，避免把 Bearer Key 发到
  明文连接。自定义 URL 会随数据库和备份保存，界面明确提示不要把密钥写进 URL。

## 代价

- 核心的 `illustration.configure` 新增字段；旧客户端只发 `model` 时沿用当前 provider。
- 模型名全局保存一份，切换服务商时面板填入该服务商的默认模型；每个服务商的模型名不在
  核心分别持久化（本次会话内保留草稿）。
- MiniMax 可能等待数分钟，卡片表单的等待计时和取消更重要，600 秒超时也更长。
- 自定义端点的兼容性由用户自己保证；不同服务的尺寸、模型名或参数限制仍可能返回 400。
- 区域和预置端点写死在客户端；服务商迁移域名时需要发版，或让用户改用自定义端点。

## 备选方案

- **只加 MiniMax**：能满足当前试用，但下一次换服务商还要再改一次；不选。
- **核心内 HTTP / 多协议**：仍然违背核心无网络依赖的取舍；不选。
- **自动探测区域**：需要额外请求或猜测，且 Key 可能同时属于两个平台；不如显式选择。
