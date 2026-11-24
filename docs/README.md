# Agent Hub 调研与方案评审

2026-11-24 macOS复用工程与本机自动集成检查完成：[交付汇总](implementation/macos-reuse-result.md)、[RR实施台账](implementation/macos-reuse-status.md)、[最终验证](implementation/validation/final-integration.md)。由主Agent调度Worker并复核汇总；原生/macOS14/真实Keychain验收与签名发行仍待条件满足，Sparkle和Helper按方案保持未实施。

2026-11-23 技术方案：[macOS组件复用与基础设施收敛](design/macos-reuse-architecture.md)，配套[实施任务与64项处置映射](design/macos-reuse-migration-plan.md)。方案编写时尚未实施，当前结果以上方交付记录为准；正式部署门禁保持关闭。

2026-11-23 补充：[macOS 成熟能力与库组件深入盘点](research/macos-reuse-deep-audit.md)，含64条源码映射和网络、格式/文件、基础设施、界面遗漏四份深入报告；前序 [组件盘点](research/macos-component-reuse.md) 包含基础 UI、编辑与差异、系统集成三份专项报告。两轮均只做调研，未实施组件迁移。下文保留 2026-11-22 方案评审时的历史状态；当前实现进度见 [实现台账](implementation-status.md)。

日期：2026-11-22。状态：文档评审稿，尚未开始应用实现或服务部署。

已修正三方评审发现的 R1–R6，接下来可按 [开发任务](development-tasks.md) 实施。新主 Agent 可直接使用 [开发交接 Prompt](development-handoff-prompt.md)，先读需求与协议，再派发 SubAgent 开发；本轮没有启动应用实现。

## 结论

本次核查的开源方案中，没有发现能直接满足全部条件的应用。建议自建 **Swift/SwiftUI macOS 客户端 + 中心 API/数据库 + S3 私有内容桶**；将现有项目作为有限组件和交互参考。关键成本在准确维护客户端能力与可靠部署，不在把 Markdown 文件复制到目录。

本次按用户定义重新核查四款 CLI：**禁止 Skill 模拟 Command，禁止 AGENTS/CLAUDE/GEMINI 启动指令模拟访问触发 Rules。** Claude/Grok 采用原生命令目录且必须禁用模型调用；Codex 不支持任意命名文件命令，但官方有用户主动调用的 `/presets` 编号模板；Antigravity CLI 独立 Command 尚未核实。

Rules 方面，Claude `paths` 有官方文件访问触发契约；Codex 与 Grok 已查实现不满足本定义；Antigravity `glob` 有文档依据，具体 CLI 触发事件/时序待核实。缺能力直接不部署，自建管理器不能替客户端创造原生功能。证据、作用域和限制见 [严格兼容矩阵](compatibility.md)。

“最小缓存”可以实现为不保留完整本地资产库，但原生客户端读取的安装文件必须留在磁盘。S3 包在安装/更新时下载；本地另保留少量所有权清单、路径映射、凭据和恢复日志。管理 Skill 经 Swift CLI/API 操作同一中心数据与部署核心。

根据补充要求，服务端已参考本地 Inwit 调整为 Node 22 / Fastify 5 / Drizzle + PostgreSQL / Zod / AWS SDK v3，采用 PG 独立 worker 和 GHCR + Compose 部署；Swift 客户端保持原方案。

## 推荐评审顺序

| 文档 | 评审重点 |
|---|---|
| [开源方案对比](research/open-source.md) | 为什么现成应用尚不满足；哪些部分值得复用；已检查源码的具体问题 |
| [四端兼容矩阵](compatibility.md) | 目录、原生调用、自动发现、优先级、条件规则、共享路径与重载 |
| [产品需求 PRD](prd.md) | 四类资产、个人多 Mac、项目/全局、导入、版本、管理 Skill、范围与验收 |
| [技术方案](architecture.md) | Swift 模块、服务端模型、S3 发布、最小状态、部署恢复、API 与发行 |
| [macOS复用技术方案](design/macos-reuse-architecture.md) | 网络/产物身份与摘要、Core复用、CLI、diff、凭据、原生交互与依赖边界 |
| [macOS复用实施计划](design/macos-reuse-migration-plan.md) | RR工作包、依赖和文件owner、验收/回退、64条盘点项的全部处置 |
| [部署协议](deployment-protocol.md) | R1–R6：共享更新、意图版本、长期基线、解绑可见性、策略校验、文件竞争 |
| [共享 Skill 布局](research/shared-skills.md) | 一份实体包与必要发现入口；通用 Skill 默认方案，按版本 POC 开放 |
| [Inwit 服务端基建参考](research/inwit-server-baseline.md) | 已核查源码、具体技术选型、采用/裁剪边界、鉴权、PG 队列和部署 |
| [兼容性与产品验收计划](acceptance.md) | 实机 POC、跨客户端冲突、双 Mac 同步和故障恢复的发布门槛 |
| [开发任务与分工](development-tasks.md) | T00–T12 依赖、SubAgent 文件所有权、完成条件和阻塞处理 |
| [评审与修正记录](reviews/2026-11-22-architecture-review.md) | 原始发现及文档修正/验收映射，不代表运行通过 |

深入核对目标应用：

- [Claude Code 详细报告](research/claude-code.md)
- [Codex 详细报告](research/codex.md)
- [Grok Build 详细报告](research/grok-build.md)
- [Antigravity 详细报告](research/antigravity.md)

## 已确认的用户要求

- 首版个人使用，多台 Mac；客户端用 Swift 开发。
- 资产类型为 command、skill、prompt、rule；支持项目级和当前用户全局级。
- 目标限定 Claude Code CLI、Codex CLI、xAI 官方 Grok Build CLI、Google Antigravity CLI；不借 App/IDE 能力推定 CLI 支持。
- Command/原生 Prompt 由人主动调用；Rules 随 harness 对匹配目录/文件的访问自动加载。无原生机制就标不支持，不做跨类型模拟。
- 服务端维护正式数据，文件可存私有 S3；本地遵循最小缓存原则。
- 服务端基建参考本地 `~/project/mygithub/inwit`。
- 提供统一管理界面，也可通过管理 Skill 让 Agent 操作。
- 本轮交付调研、需求、技术方案供评审，不直接实现应用。

## 建议采用、待评审的设计选择

| 选择 | 建议 |
|---|---|
| 服务端技术 | 按 Inwit：Node 22、Fastify 5、Drizzle/pg、PostgreSQL、Zod、AWS SDK v3；PG worker 执行编译 |
| 生产部署 | GHCR 同镜像运行 migrate/server/worker，Compose + 外部 PG/S3 + 入口反代；独立业务资源 |
| 登录 | 密码登录后签发每设备独立 PAT，Keychain 保存；OIDC 后续接入 |
| macOS 发行 | 最低 macOS 14，签名公证 DMG；可选登录 helper |
| 更新策略 | 首次绑定固定 revision；用户可开启跟随最新，超出已接受能力范围时暂停自动更新 |
| 离线范围 | 已安装资产继续可用；不建设完整离线编辑与业务缓存 |
| CLI 能力边界 | 四端逐类型开放；Antigravity 仅 agy CLI，原生能力未知的项不部署 |
| Codex Prompt | 原生编号 presets 为有限支持，用户明确选槽；不作为任意 /name 命令或 Skill 转换 |
| 共享路径隔离 | 展示额外读取者及语义差异；不能保证的隔离明确拒绝，不偷偷改 Agent 配置 |
| 通用 Skill | `.agents/skills` 实体包 + Claude 逐包链接 + Antigravity 全局 manifest；按版本运行验收后开放 |
| Agent 操作入口 | Swift CLI + 管理 Skill 先行，MCP 后续复用同一 API |
| 开源复用 | Rulesync 固定版本、逐项核验；不原样执行全目标生成 |

## 调研证据与边界

已查询官方文档、阅读公开源码并克隆检查 Grok Build、Codex、Rulesync、Agentver 等实现；专项文档记录 commit、文件链接、来源和未决事项。Claude Code 的公开仓库提供示例/变更记录，不能等同完整运行时源码；Antigravity 主要依赖官方文档。搜索摘要和第三方适配表不能取代厂商契约。

本轮未在真实客户端中完成四端安装、发现、调用和重载测试，也未执行多设备同步。所有运行验收仍标为待执行。文档明确区分“官方描述”“源码确认”“第三方实现”“设计建议”和“待实测”，不把调研报告当作已通过的兼容认证。

下一阶段先按验收计划做隔离 POC，确定支持版本和能力边界，再实现正式客户端与服务端。调研使用的临时克隆不作为项目依赖，不包含在本仓库交付文件中。
