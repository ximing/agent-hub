# 归档

归档日期：2026-11-25。这里保存历史调研、已完成的阶段计划、过期交接和验证证据。判断当前行为时以仓库代码、调用关系和测试为准，不以这些正文的日期或旧限制为准。

当前索引是 [docs/README.md](../README.md)。产品边界见 [产品主线](../product-core-workflow.md)。[技术方案](../architecture.md) 和 [开发指南](../development.md) 仍留在原路径。

正文里的「不落盘」「目录尚未创建」「现在开始实现」「正式部署门禁保持关闭」「本轮不直接实现应用」是编写当时的句子。无载荷的计划 apply 今天仍然拒绝；带授权和已校验载荷的 Skill 安装已经存在，不要从这些旧句把后者读没。

## 计划与交接

| 文档 | 历史状态 |
| --- | --- |
| [开发任务 T00–T12](plans/development-tasks.md) | 2026-11-22 的派发定义。任务表已记完成。 |
| 开发交接 | 2026-11-22 开工稿。没有独立测量或决策，已删除，避免被当成续作入口。 |
| [实现台账](plans/implementation-status.md) | 任务、冻结词汇和当时的测试计数。 |
| [验收计划](plans/acceptance.md) | 2026-11-22 的用例定义。记分在验证证据里。 |
| [macOS 复用方案](plans/macos-reuse-architecture.md) | 2026-11-23 方案。主体已落地，RR-16/17 仍未做。 |
| [macOS 复用计划](plans/macos-reuse-migration-plan.md) | 同一轮的工作包和盘点处置。 |
| [凭据与本机视角方案](plans/macos-credentials-global-agents-plan.md) | 2026-11-25 已实施的技术方案。需求仍见现行文档。方案里「正式 apply 保持拒绝」只描述无载荷的 `apply(plan:)`，不否定后来的 `apply(request:)`。 |

## 调研

`research/` 是开源方案、四端 CLI、Inwit 基建和 macOS 复用盘点的快照。兼容矩阵仍引用它们作为证据，不把它们当成待执行的开工说明。

## 评审

`reviews/2026-11-22-architecture-review.md` 保留三方评审原文和修正映射。

## 实现记录

`implementation/` 包含 macOS 复用交付、RR 台账，以及安装、凭据、清单和发布验证。这些是记录，不是下一轮的操作清单。

## 验证证据

- `validation/probes/`：2026-11-22 与 2026-11-24 的隔离探针。
- `validation/design/`：2026-11-23 的界面对照截图和报告。
