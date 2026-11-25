> **历史文档，归档于 2026-11-25。** 这不是当前产品要求，也不是续作入口。当前边界见 [产品主线](../../product-core-workflow.md)、[技术方案](../../architecture.md) 和 [开发指南](../../development.md)。正文里的「不落盘」「目录尚未创建」「现在开始实现」「正式部署门禁保持关闭」是编写当时的记录，不要照做。

# 开发任务与 SubAgent 分工

状态：任务定义。T00–T12 的完成记录在 [实现台账](implementation-status.md)，首批均已记为 DONE。本文里的 TODO，以及「目录可能尚不存在」，是 2026-11-22 派发时的写法。

## 1. 阅读与契约

先读仓库适用 AGENTS.md，再读 [PRD](../../prd.md)、[技术方案](../../architecture.md)、[部署协议](../../deployment-protocol.md)、[兼容矩阵](../../compatibility.md)、[共享 Skill](../research/shared-skills.md)、[验收计划](acceptance.md)。服务端实现者额外读 [Inwit 基建参考](../research/inwit-server-baseline.md)，适配者读四端专项。

用户最新明确指令优先。产品需求和部署协议是实现约束；research 是支持证据，历史评审报告保留旧行号与问题背景，修正状态以报告末尾映射表为准。发现真正矛盾先由主 Agent 定位并修正文档，不由不同 worker 各自选择解释。

建议结构：`apps/server`、`packages/dto`、`packages/compiler`、`apps/macos`（Swift App/Packages/CLI/helper）、`skills/agent-hub`、`tests/fixtures`、`docs/archive/validation/probes`。这些目录已在仓库中。本节保留当初的任务划分，避免各 worker 自建一套项目结构。

## 2. 任务依赖与完成条件

| ID | 任务 / 建议负责人 | 前置 | 主要产物与完成条件 |
|---|---|---|---|
| T00 | 主 Agent：建立台账与工程边界 | 无 | 检查已有文件/用户修改；冻结目录所有权、依赖版本策略、共享契约 owner；创建 docs/archive/plans/implementation-status.md，不覆盖已有进度 |
| T01 | 契约 SubAgent：DTO、错误、状态模型 | T00 | Zod/JSON fixtures 与 Swift Codable 边界；完整 CRUD、绑定/订阅、按组计划/begin/receipt、generations、baseline、可见性状态；覆盖未知枚举/空值/字符串游标，主 Agent 审查后冻结 v1 |
| T02 | 兼容性 SubAgent：四端隔离 POC | T00 | 按客户端/版本/类型跑 C/N/D-16；保存证据和能力档案；不支持项明确拒绝；缺客户端或认证记 BLOCKED，不伪造 PASS |
| T03 | Swift 文件 SubAgent：写入原语 POC | T00 | 临时目录复现 D-12–15；选择具体文件身份/保全/恢复原语并记录平台边界；不通过的自动替换能力禁用 |
| T04 | 服务端 SubAgent：基础服务与身份/资产 | T01 | Fastify/Drizzle migration、独立账户/PAT、四类 CRUD/标签收藏搜索历史、属主隔离、并发条件更新；通过 API/PG 集成测试 |
| T05 | 存储 SubAgent：上传与 PG worker | T04 | 私有 S3 staging→校验→不可变 revision、编译 jobs/lease/重试；通过 S-01–04、I-01/02/05；正式发布前不能显示成功 |
| T06 | 适配器 SubAgent：确定性编译与共享能力 | T01，使用 T02 证据 | 版本化 capability/adapter、Command/Skill/Rule/原生 preset、全部读取者策略；unsupported/unknown 无产物；golden/负向 fixtures；验证失败的 profile 保持禁用 |
| T07 | 服务端同步 SubAgent：分发与计划 | T04，接口接 T05/T06 | Binding/Subscription/DeviceProject、游标、物理分组快照、完整 generation/ownerSetDigest、begin/receipt；D-01–05 与乱序/迟到回执通过 |
| T08 | Swift 核心 SubAgent：部署与最小状态 | T01、T03，接口接 T06/T07 | HubAPIClient、Discovery、DeploymentCore、LocalStateStore；baseline、逐包链接/entry、锁/journal/恢复/撤销；S-05–14、D-01–16 对应本机部分通过 |
| T09 | Swift UI SubAgent：统一管理面 | T01，接口接 T04/T08 | 登录、四类列表/编辑/导入/版本/Prompt填参复制、项目/绑定、差异和设备状态；离线/冲突/仍可见/待重载；键盘、VoiceOver、深浅色；不以 mock 界面结束交付 |
| T10 | CLI/Skill SubAgent：Agent 管理闭环 | T08，接口接 T04/T07 | Swift CLI 与 GUI 共用 API/核心；稳定 JSON/退出码；管理 SKILL.md 无令牌；search→create/update→bind→plan→apply→status 在隔离环境实跑 |
| T11 | 集成 SubAgent：多 Mac/helper/发行 | T05、T07–10 | helper 生命周期、多实例/双设备、恢复与断网；CI、Compose/镜像/migration、开发 DMG；有证书才声明签名公证通过，不部署用户生产资源 |
| T12 | 独立审查 SubAgent + 主 Agent：最终验收 | T02–11 | 针对需求和 R1–R6 做代码审查、复现重要用例；主 Agent 集成修复、跑完整相关检查，给出真实完成/阻塞/支持版本清单 |

“接口接”允许在契约冻结后用 fixture 开发并行模块，不代表可以提前把只接 mock 的模块标 DONE。T02/T03 的运行阻塞只阻塞相应能力，不阻止独立服务端或 UI 工作。不得为了交付齐全制造不支持客户端的替代能力。

## 3. 建议派发批次

1. 主 Agent 完成 T00；并行 T01/T02/T03。
2. T01 冻结后派发 T04、T06、Swift API/状态骨架；共享 fixtures 由契约 owner 统一合入。
3. T04 后并行 T05/T07，Swift 按接口继续 T08，UI 可从已冻结 ViewModel/API 边界开发 T09。
4. T08 可集成后完成 T09/T10，再 T11/T12。

通常同时运行 2–3 个实现 worker，按实际槽位调整。不同 worker 不同时修改同一迁移编号、锁文件、DTO、Xcode 工程文件或 Package.swift；这些设单一 owner。需要改共享契约先提交 proposal 给主 Agent，由 owner 修改并通知下游重测。

## 4. 任务台账与回报

`docs/archive/plans/implementation-status.md` 每项记录 ID、TODO/IN_PROGRESS/REVIEW/REWORK/DONE/BLOCKED、负责人、依赖、文件范围、交付摘要、测试命令/结果、证据链接及阻塞。主 Agent 更新台账，worker 回报结果。DONE 必须对应已集成的实际文件与验证，不能只凭 worker 声称完成。

每次派发包含：目标、必读文档/章节、允许修改路径、禁止修改内容、输入输出契约、前置任务状态、验收 ID、运行环境和预期回报。worker 必须说明改了什么、如何测试、失败/未运行项、是否需要上游变更。主 Agent 检查 diff 和关键实现，必要时交给未参与实现的 reviewer；退回修改直到满足条件。

## 5. 发布与完成门槛

- UI、CLI、服务端、真实隔离目录写入形成闭环；禁止仅交脚手架或静态演示。
- 重要数据完整性、权限、R1–R6 与原生类型边界的测试通过；未核实版本能力保持关闭。
- 多设备记录真实证据。只有一台 Mac 时进程/配置隔离测试可验证协议，但标明不是双物理 Mac 验收。
- 缺客户端登录、网络服务、签名证书等只报告具体阻塞和可复现准备，继续完成其他任务，不拿 mock 替代运行通过。
- 不擅自部署生产、使用 Inwit 生产数据库或修改真实个人 Agent 配置。完成本地工程、隔离验证、可审查发行配置；需要外部资源时提出具体缺项，不重复问已授权开发步骤。
