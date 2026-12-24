# 词芽文档

安装和日常使用从[项目首页](../README.md)开始。升级前请先查看[版本记录](../CHANGELOG.md)，尤其留意 Android 签名和家庭词库数据库的变化。

## 使用与维护

| 要做什么 | 阅读哪一份 |
| --- | --- |
| 查看学习图表，了解记得率、回忆和核对用时 | [学习记录](study-records-design.md) |
| 让电视连接一台电脑或手机，用遥控器复习 | [电视安装、配对与操作](../tv/README.md) |
| 在电脑和手机之间同步词库，安装或升级 Windows 同步服务 | [家庭词库服务器手册](../server/README.md) |
| 从源码运行、测试或打包 | [开发指南](development.md) · [构建脚本](../scripts/README.md) |
| 推送版本标签、签名和发布五个安装包 | [发布指南](releases.md) |

电视把评分回传给当前共享主机。仅使用电视复习时，无需部署家庭词库服务器。

## 开发参考

- [架构说明](architecture.md)介绍客户端、核心和存储之间的分工。[C ABI 接口](c-api.md)列出 Flutter 调用核心的命令与字段。
- [电视共享协议](sync-protocol.md)说明电视如何配对、领取复习批次和回传评分。[局域网词库同步设计](lan-database-sync.md)说明多设备合并和冲突处理，末节列出尚未实现的早期设想。
- [离线词典](../resources/ecdict/README.md)记录 ECDICT 的来源、裁剪规则和许可。[架构决策记录](adr/)按决策发生时的背景解释技术选择。

## 历史资料

以下资料保留当时的范围、限制和测试结果。复现旧问题时请对照相应版本，当前安装与发布步骤见上方指南。

| 类别 | 记录 |
| --- | --- |
| 产品与平台规划 | [v1.5.0 产品设计](product-design-v1.md) · [v1.6.0 Android 移植规划](plan-v1.6.0-android.md) |
| 代码与文档审计 | [2026-11-22 审计](audit-2026-11-22.md) |
| 验证记录 | [核心与 macOS](verification.md) · [Android 手机](verification-android.md) · [Android TV](verification-tv.md) |
| 语音方案比较 | [试听样例](tts-samples/README.md) · 当前手机端使用的模型见[语音资源脚本](../scripts/setup/fetch_tts.sh) |
