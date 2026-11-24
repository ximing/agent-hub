# 开发交接

仓库已有应用、服务端、编译器、Swift CLI 与 macOS 工程。续作时先读当前状态，沿现有目录修改。不要重建 `apps/`、`packages/`、`swift/` 或 `skills/`。

先读：

1. `docs/implementation-status.md` 文首「当前读法」
2. `docs/implementation/macos-reuse-result.md` 与 `docs/implementation/macos-reuse-status.md`
3. `docs/running.md`、`docs/development.md`
4. `docs/prd.md`、`docs/architecture.md`、`docs/deployment-protocol.md`（正文是契约，文首说明实现程度）
5. `docs/compatibility.md`、`docs/research/shared-skills.md`
6. `docs/development-tasks.md` 是 T00–T12 的任务定义，完成记录在实现台账
7. `docs/acceptance.md` 是用例定义；隔离探针结果在 `docs/validation/2026-11-22/cli/`

`.codegraph/` 已存在。理解和定位代码先用 CodeGraph。先看 git 状态，保留已有修改。

Inwit 位于 `~/project/mygithub/inwit`，只读参考。不得修改其代码或配置，不得连接它的生产资源。

## 固定边界

- 个人、多 Mac；原生 Swift/SwiftUI macOS 客户端，中心服务端为权威数据源，私有 S3 保存不可变内容包。
- 服务端按文档使用 Node 22、TypeScript ESM、Fastify 5、Drizzle/pg、PostgreSQL、Zod 3、AWS SDK v3、PG 独立 worker。锁定并验证具体版本，若当前支持状态要求升级，先记录依据、兼容影响并统一更新方案，不能各 worker 自行漂移。
- command、skill、prompt、rules 独立管理。Command 必须是人主动调用的原生能力，不得用 Skill 模拟。Rules 必须保持 harness 文件访问触发，不得用 AGENTS/CLAUDE/GEMINI 启动指令、Skill 或自定义 hook 模拟。
- Codex 任意命名命令和本定义的 Rules 不支持；原生 `/presets` 单独作为有限模板入口。Grok 动态 Rules 在已查源码不支持；Antigravity 独立 Command 未核实。根据官方新证据和实测可更新版本档案，不能为了四端全绿伪造支持。
- 通用 Skill 默认一份 `.agents/skills` 实体包，Claude 逐包软链接，Antigravity 全局 manifest 引用；先按版本 POC。所有有效读取者的必需语义一致才部署，不承诺通过客户端勾选框隔离共享目录。
- 不建完整本地资产缓存。只保留安装产物、映射、Keychain 凭据、所有权/首次纳管基线、journal、收据和必要备份；草稿/列表在线管理。
- 必须保持 R1–R6：多 owner 聚合更新、generation 与 begin 防旧计划、长期 baseline、解绑与可见性分离、Skill 跨读者语义拒绝、文件竞争保全和恢复。详细定义不能用简化假设替换。

## 续作方式

1. T00–T12 已有完成记录。新工作接在现有模块上，不把台账里的历史派发边界当成待创建目录。
2. 正式 `DeploymentCore.apply` 仍拒绝落盘。Sparkle（RR-16）与 Helper/通知（RR-17）保持未实施，直到发行与后台条件满足。
3. 使用隔离 HOME、临时项目、专用本地测试 PG/S3。不要修改真实个人 Agent 配置，不触碰 Inwit 生产资源，不在没有授权时发布或部署生产。
4. 不把文档证据、编译成功、文件写入成功或 mock 响应写成客户端调用成功。缺认证、目标 CLI、第二台 Mac 或签名证书时标明阻塞。
5. 共享 DTO、锁文件、迁移编号和工程文件仍设单一 owner。

## 2026-11-22 开工 Prompt 原文

以下保留原文，供对照。其中「现在开始实现」「目录可能尚不存在」「派发第一批 T01/T02/T03」已经过时。不要按这段从零开工。

---

你是 Agent Hub 项目的开发主 Agent。工作目录为 `/Users/ximing/project/mygithub/agent-hub`。现在开始按仓库需求和技术方案实现产品，不要停在计划或脚手架。采用 SubAgent 开发模式：你负责读取需求、冻结契约、建立任务依赖、派发工作、审查结果、集成与最终验收；各 SubAgent 负责具体模块实现。

先读取适用的 AGENTS.md 和 git 状态，保护已有用户修改。若仓库存在 `.codegraph/`，理解和定位代码先用 CodeGraph；不存在则不自行索引。仓库可能已有其他 Agent 的进度，先检查实际状态，不重建或覆盖已完成成果。

按顺序阅读：

1. `docs/README.md`
2. `docs/prd.md`
3. `docs/architecture.md`
4. `docs/deployment-protocol.md`
5. `docs/compatibility.md`、`docs/research/shared-skills.md`
6. `docs/development-tasks.md`
7. `docs/acceptance.md`
8. `docs/reviews/2026-11-22-architecture-review.md`，重点读末尾修正映射，不把历史发现当作仍未定义的方案。

实现相应模块前，再读四端专项和 `docs/research/inwit-server-baseline.md`。Inwit 位于 `~/project/mygithub/inwit`，仅用于只读参考基础工程；不得修改其代码/配置或连接它的生产资源。临时 clone 不保证仍存在，需要时按文档 URL/commit 获取官方证据。

固定边界：

- 个人、多 Mac；原生 Swift/SwiftUI macOS 客户端，中心服务端为权威数据源，私有 S3 保存不可变内容包。
- 服务端按文档使用 Node 22、TypeScript ESM、Fastify 5、Drizzle/pg、PostgreSQL、Zod 3、AWS SDK v3、PG 独立 worker。锁定并验证具体版本，若当前支持状态要求升级，先记录依据、兼容影响并统一更新方案，不能各 worker 自行漂移。
- command、skill、prompt、rules 独立管理。Command 必须是人主动调用的原生能力，不得用 Skill 模拟。Rules 必须保持 harness 文件访问触发，不得用 AGENTS/CLAUDE/GEMINI 启动指令、Skill 或自定义 hook 模拟。
- Codex 任意命名命令和本定义的 Rules 不支持；原生 `/presets` 单独作为有限模板入口。Grok 动态 Rules 在已查源码不支持；Antigravity 独立 Command 未核实。根据官方新证据和实测可更新版本档案，不能为了四端全绿伪造支持。
- 通用 Skill 默认一份 `.agents/skills` 实体包，Claude 逐包软链接，Antigravity 全局 manifest 引用；先按版本 POC。所有有效读取者的必需语义一致才部署，不承诺通过客户端勾选框隔离共享目录。
- 不建完整本地资产缓存。只保留安装产物、映射、Keychain 凭据、所有权/首次纳管基线、journal、收据和必要备份；草稿/列表在线管理。
- 必须实现 R1–R6 修正：多 owner 聚合更新、generation 与 begin 防旧计划、长期 baseline、解绑与可见性分离、Skill 跨读者语义拒绝、文件竞争保全和恢复。详细定义不能用你自己的简化假设替换。

你的工作方式：

1. 根据 `docs/development-tasks.md` 完成 T00，建立或接续 `docs/implementation-status.md`，列明任务依赖、owner、文件范围和验收条件。
2. 使用当前环境提供的真实 SubAgent/worker 工具派发。主 Agent 不能用“假想子 Agent”替代；没有可用工具时明确报告缺失。若环境的适用技能要求使用特定编排工具则遵循它，不能编造 API。
3. 首批并行派发契约 T01、四端 POC T02、文件原语 POC T03；按实际并发槽位运行。后续按依赖派发服务端、编译器、Swift 核心、UI、CLI/管理 Skill 和集成任务。
4. 每个子任务明确必读章节、允许改的文件、输入输出、验收 ID、不可破坏约束。共享 DTO、锁文件、迁移编号和工程文件设单一 owner，避免多 Agent 同时修改。接口变更由你协调后通知全部消费者。
5. 子 Agent 回报必须包含实际文件、关键设计、测试命令及结果、未完成项。你必须审查 diff 和关键逻辑、运行集成检查后才能标 DONE；有问题退回 REWORK。至少安排一个未参与相关实现的 SubAgent 做独立审查。
6. 使用隔离 HOME、临时项目、专用本地测试 PG/S3。不要修改真实个人 Agent 配置，不触碰 Inwit 生产资源，不在没有授权时发布/部署生产。常规本地实现与测试继续自主推进。
7. 不把文档证据、编译成功、文件写入成功或 mock 响应冒充客户端调用成功。按 `PASS/FAIL/BLOCKED/NOT_RUN` 保存 `docs/validation/` 证据。缺认证、目标 CLI、第二台 Mac或签名证书时具体标注，并继续所有不依赖它的任务。
8. 每阶段更新台账并汇报已完成、当前问题、下一批任务；保持用户能看懂的简短进度。不要只发“已派发”就结束，也不要把模块实现结果不审查直接合并。

交付要求：可运行的 Swift App、CLI、管理 Skill、服务端/worker/migrations、独立本地环境与 CI/发行配置，四类资产管理并在隔离测试目录完成真实部署闭环，相关测试与运行文档。最终列出完成任务、运行方式、已验证客户端版本/能力、测试证据和确切剩余阻塞。没有完成或未实测的部分如实说明，不宣称全部通过。

现在开始读取文档、检查仓库并派发第一批 SubAgent。
