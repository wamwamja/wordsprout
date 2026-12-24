# ADR 0001：C++20 核心 + Flutter 界面

- 状态：已接受
- 日期：2026-11-21

## 背景

词芽需要在 macOS 上离线运行，未来还要复用调度与数据层到 Android TV。产品设计已确定 Flutter 作为 UI 技术栈，并要求核心可独立测试、SQLite 由核心独占。

## 决策

1. 核心使用 C++20，构建为静态库（测试/CLI）和动态库（Flutter）。
2. 领域逻辑、调度器、校验、SQLite、媒体与备份全部位于核心；Flutter 不写 SQL。
3. 核心通过 C ABI 暴露有限命令，Flutter 用 `dart:ffi` 调用。
4. 核心不依赖 Flutter、Qt 或任何 UI 框架。

## 结果

- 调度与仓储可以用 Catch2 快速测试，不启动 UI。
- Flutter 侧只维护 JSON 模型与界面状态，降低跨语言耦合。
- 代价是需要维护一层 C ABI 与 JSON 序列化；已通过集中 dispatcher 限制其范围。
