> **历史文档，归档于 2026-11-25。** 这不是当前产品要求，也不是续作入口。当前边界见 [产品主线](../../product-core-workflow.md)、[技术方案](../../architecture.md) 和 [开发指南](../../development.md)。正文里的「不落盘」「目录尚未创建」「现在开始实现」「正式部署门禁保持关闭」是编写当时的记录，不要照做。

# Agent Hub 实现台账

> 最新边界（2026-11-25）：用户已确认按[云端资产、安装与自动更新主线](../../product-core-workflow.md)实施，旧只读阶段的正式不落盘限制已由根 AGENTS.md 新条款替换。build 12 已安装并启动，生产服务为 deec3c9；已修正普通 Skill 默认值，并补此 Mac 旧共享订阅冲突的显式处理。Core 256 tests（4 skipped）、macOS 267 tests（2 skipped）零失败，复现四条旧设置的真实隔离完整链路通过。用户明确反馈 build 10 调用方式修正后安装正常；build 12 真实 Grok 安装、界面自动点击及真实 Agent 运行仍未验收。当时的交付记录见[最新修复及交付记录](../implementation/validation/macos-legacy-subscription-conflict.md)、[调用方式修复](../implementation/validation/skill-invocation-installation-fix-2026-11-25.md)和[分层验收记录](../implementation/validation/macos-core-installation-workflow.md)，不要把下文历史阶段限制重新带回产品。


## 当前读法

更新：2026-11-24。应用、服务端、编译器、Swift CLI 与 macOS 应用已在仓库中。T00–T12 在下方任务表记为 DONE。表内测试次数是各次标完成时的复验记录。后来的集成结果见 [macOS 复用交付](../implementation/macos-reuse-result.md) 与 [RR 实施台账](../implementation/macos-reuse-status.md)。

无载荷的 `DeploymentCore.apply(plan:)` 仍拒绝落盘；`apply(request:)` 安装已验证的原生 Skill。Sparkle（RR-16）与 Helper/通知（RR-17）未实施。真实钥匙串、macOS 14、签名与公证尚未验收。GUI Keychain 适配、本机当前 PAT 吊销、Skill 包导入与上传已在代码中。其他设备的 PAT 列表和完整恢复中心仍未接入。

「仓库起点」「冻结布局」「本批派发边界」是 2026-11-22 首批派发规则。当时 `apps/server`、`packages/compiler`、`swift/AgentHubCore`、`swift/AgentHubCLI`、`apps/macos`、`skills/agent-hub` 尚未创建。这些段落不表示当前仓库只有 `docs/`。

## 2026-11-22 首批记录

更新：2026-11-22。主 Agent 维护本文件。Worker 只改自己的文件范围，不改本台账。

仓库起点：无提交，仅有 `docs/` 调研与方案。无 `AGENTS.md`，无 `.codegraph/`。未覆盖用户修改。未连接 Inwit 生产，未改真实 Agent 配置。

## 冻结布局（2026-11-22 历史派发规则）

| 路径 | Owner | 说明 |
|---|---|---|
| `package.json`、`pnpm-workspace.yaml`、`tsconfig.base.json`、`.node-version`、`.gitignore` | 主 Agent | 依赖版本与 workspace 边界。Worker 不得改。 |
| `pnpm-lock.yaml` | 当前唯一安装者 | 同一时间只允许一个任务更新。本批只有 T01 可创建它。 |
| `packages/dto/**` | T01 | `@agent-hub/dto`。网络契约唯一来源。 |
| `tests/fixtures/contract/**` | T01 | TS 与 Swift 共用的 JSON 样例。 |
| `swift/AgentHubContract/**` | T01 | Swift Codable 与 fixture 测试。不放部署逻辑。 |
| `docs/archive/validation/probes/2026-11-22/cli/**`、`tests/fixtures/cli-probes/**` | T02 | 隔离 POC 证据与探针模板。 |
| `swift/FileBackend/**`、`docs/archive/validation/probes/2026-11-22/file-primitives.md` | T03 | 文件身份、保全、恢复原语与 POC 证据。 |
| `apps/server/**` | T04 起，迁移编号单一 owner | 本批禁止创建。 |
| `packages/compiler/**` | T06 | 本批禁止创建。 |
| `swift/AgentHubCore/**`、`swift/AgentHubCLI/**`、`apps/macos/**`、`skills/agent-hub/**` | T08–T11 | 本批禁止创建。 |
| `docs/archive/plans/implementation-status.md` | 主 Agent | Worker 不得改。 |

建议但尚未创建的后续目录：`apps/server`、`packages/compiler`、`swift/AgentHubCore`、`swift/AgentHubCLI`、`apps/macos`、`skills/agent-hub`。未到所属任务不得抢建。

## 版本策略

本机默认 Node 是 v26.7.0。项目锁定 Node 22，因为交接指令和服务端方案指定 Node 22，且 Inwit `engines.node` 为 `>=22`。开发与 CI 使用 `.node-version` 的 `22.22.1`（fnm 已安装）。不要用宿主机默认 Node 安装依赖。

以下精确版本来自 Inwit 锁文件解析结果（核查日 2026-11-22，Inwit HEAD 记录于基建文档）。生产依赖不使用浮动 latest。若安装或类型检查失败，Worker 停止并报告，由主 Agent 统一改版本；不得自行升到最新。

| 依赖 | 锁定 |
|---|---|
| pnpm | 10.30.3 |
| typescript | 7.0.2 |
| zod | 3.25.76 |
| vitest | 5.0.0 |
| fastify | 5.12.4 |
| drizzle-orm | 0.45.2 |
| drizzle-kit | 0.31.10 |
| pg | 8.23.1 |
| @aws-sdk/client-s3 与同主版本 client 包 | 3.1132.0 |

Swift 工具链：Apple Swift 6.2.1，最低平台 macOS 14。T03 在本机 macOS 15.6 / arm64 / APFS 上实测，结论只覆盖该组合。

## 已冻结的下游约束

T08 及以后的文件写入必须调用 `swift/FileBackend`，不得另写覆盖式替换。发布顺序是：journal 记录预期，`renameat` 把当时的目录项挪进恢复区，再核对 inode 与 SHA-256，相符才用 `linkat` 或目录 `renameatx_np(RENAME_EXCL)` 发布。冲突不换回。`enableAutomaticReplace == false` 时不得退回 `FileManager.replaceItem`。ACL/xattr、跨卷和提交后的旧 fd 写入仍未保证。

T06 不得把共享 Skill 布局标成可部署。D-16 四端都是 BLOCKED。Claude/Codex/Grok 的 skill `runtimeVerified: true` 只表示隔离环境里的发现名单，资源文件没有被打开。Codex command/rules 的 `runtimeVerified` 为 false。Claude 2.1.330 与 Grok 1.0.92 的坏 YAML 命令仍会被列出且没有诊断，这是 C-08 FAIL，编译器仍必须拒绝坏 YAML。Antigravity 1.5.14 没有运行认证，独立 Command 保持 unknown。隔离环境没有登录，模型调用和规则注入都没有 PASS。

## 契约词汇 v0

T01 必须按此命名实现，不得改成简化模型。审查通过后本表升为冻结 v1。

- 标识：字符串 UUID。`generation`、同步游标、用户内序号都是十进制字符串，禁止用 JSON number。
- 时间：带时区的 ISO-8601 字符串。摘要：小写 64 位十六进制 SHA-256。
- 响应包含文档中的每个键；可空值为 `null`。请求可省略 optional。请求拒绝未知键和未知枚举。响应忽略未知键。未知枚举保留原始字符串，不得映射成某个已知值。
- HTTP 错误：`{error:{code,message,details?}}`。CLI 的 `{ok,data,error,requestId}` 只作为独立 schema，不是 HTTP body。
- 资产 `kind`：`command`、`skill`、`prompt`、`rule`。
- 能力 `support`：`native`、`native_limited`、`unsupported`、`unknown`。证据种类：`docs`、`source`、`runtime`。`runtimeVerified` 独立布尔。
- 部署阶段：`planned`、`queued`、`downloading`、`staged`、`applying`、`filesApplied`、`pendingReload`、`verified`、`conflict`、`failed`、`canceled`、`partiallyApplied`、`recoveryRequired`。
- 管理/发现/运行：`managementState` = `bound|unbound|conflict`；`discoveryState` = `expectedVisible|expectedNotVisible|unknown`；`runtimeState` = `notVerified|pendingReload|verified`。
- 稳定错误码至少包括：`UNAUTHENTICATED`、`FORBIDDEN`、`NOT_FOUND`、`VALIDATION`、`CONFLICT`、`IDEMPOTENCY_REPLAY`、`STALE_PLAN`、`TARGET_PATH_CONFLICT`、`CROSS_READER_SEMANTIC_GAP`、`TARGET_ISOLATION_UNSUPPORTED`、`EXTERNAL_WRITE_CONFLICT`、`ROOT_IDENTITY_CHANGED`、`RECOVERY_REQUIRED`、`PENDING_COMPILATION`、`UNSUPPORTED`、`PRECONDITION_FAILED`。
- 版本选择：`pinned`（revision id）或 `followLatest`。Binding、Subscription、DeviceProject、AgentProfile 都有 `generation`。删除用 tombstone，不复用旧 id 表示“仍有效”。
- 计划冻结：device、localInstance、generations、resolved revisions、artifact/adapter digest、capability snapshot、`ownerSetDigest`、`targetGroupId`、`localMappingGeneration`、`rootIdentityDigest`、expectedExistingState、`planDigest`、`expiresAt`、operation ids。路径只使用逻辑根，不出现绝对路径。
- 逻辑根：`claudeProjectCommands`、`claudeUserCommands`、`grokProjectCommands`、`grokUserCommands`、`claudeProjectRules`、`claudeUserRules`、`antigravityProjectRules`、`antigravityUserRules`、`agentsProjectSkills`、`agentsUserSkills`、`claudeProjectSkillLink`、`claudeUserSkillLink`、`antigravityUserSkillsManifest`、`codexUserPresetSlot`、`codexProjectPresetSlot`。
- 本机操作：`upsertManagedFile`、`replaceManagedDirectory`、`upsertCodexPresetKeys`、`createSkillSymlink`、`removeSkillSymlink`、`addAntigravityManifestEntry`、`removeAntigravityManifestEntry`、`removeManagedTarget`、`restoreBaseline`。
- Skill：`requiredSemantics` 与 `optionalExtensions` 分开。语义表达：`preserved`、`unsupported`、`unknown`、`nativeDefault`。
- Command：`invocation` 固定能力为 `userOnly`。Codex preset 只表达 slot、label、input，不表达任意 `/name`。
- Rule：`body`、`pathPatterns`、`matchBase`、`triggerEvents`、`scope`、`targets`、`perTargetOptions`。不得包含 always/model/manual 作为可部署模式。
- expectedExistingState 显式区分 `absent`、`file`、`directory`、`symlink`，并带身份、摘要和必要 mode。
- `ownerSetDigest` 覆盖排序后的 owner id、generation、resolved revision、digest、semantics。不能只哈希 owner id。

### v1 冻结补充（2026-11-22）

T01 已通过主 Agent 复测和独立审查。下游按下面的形状使用，不要再改：

- 线上枚举是字符串。`classifyPreserved` 只在内存里区分 `{known}` 与 `{unknown}`。把 schema 解析结果 `JSON.stringify` 后不得出现 `{"known":`。
- 请求和响应都写出已文档化的键。可空值是 `null`，不是省略。
- `revisionSelector` 始终是 `{kind, revisionId}`。`followLatest` 的 `revisionId` 为 null；`pinned` 必须有 revision id。
- `ownerSetDigest` 的规范行是 JSON 数组 `[ownerId, generation, resolvedRevisionId, digest, semantics]`。按 JavaScript UTF-16 码元序排序，LF 连接，小写 SHA-256。Swift 使用同样的码元序，不做法规范化。
- `linkTarget` 只要不是 null，就必须是安全相对路径。未知 `kind` 也不能携带绝对路径、`..` 或空字节。

## 任务

下表的测试次数是各任务标 DONE 时的复验记录。后来的集成计数见 [复用交付](../implementation/macos-reuse-result.md)。

| ID | 状态 | 依赖 | 验收 | 证据 |
|---|---|---|---|---|
| T00 | DONE | 无 | 台账、布局、版本和词汇已写入本文件；未覆盖已有文档 | 本文件与根工程文件 |
| T01 | DONE | T00 | I-06；上述词汇的 Zod、JSON fixture、Swift Codable 互操作 | v1 已冻结。主 Agent 复跑 DTO 95 项与 Swift FixtureTests 7 项通过。独立审查 ACCEPT |
| T04 | DONE | T01 | 身份、四类 CRUD、属主隔离、条件更新。集成测试必须连专用 PG | `apps/server`。身份与资产已在远端 `agent_hub_test` 复测。后续上传见 T05 |
| T06 | DONE | T01，采用 T02 证据 | 编译器与能力门。未实测 profile 不可部署 | `packages/compiler`。主 Agent 重跑 16 项通过。16 个 profile 全部不可部署。独立审查 ACCEPT |
| T08a | DONE | T01、T03 | API 客户端与本地状态骨架。不含部署写入 | `swift/AgentHubCore`。主 Agent 重跑 13 项通过。登录字段已对齐为 `displayName`。不是完整 T08 |
| T02 | DONE | T00 | C-01–C-12、N-01–N-10、D-16。结果只能是 PASS/FAIL/BLOCKED/NOT_RUN | `docs/archive/validation/probes/2026-11-22/cli/`。独立审查后降级。92 格：PASS 17、FAIL 2、BLOCKED 49、NOT_RUN 24。主 Agent 复核标题计数一致。共享布局未开放 |
| T03 | DONE | T00 | D-12–D-15 的临时目录故障注入；未通过的自动替换保持禁用 | `swift/FileBackend`。主 Agent 重跑 `swift test`：16 项通过。独立审查 ACCEPT。只覆盖 macOS 15.6 arm64 APFS |
| T05 | DONE | T04 | S-03、S-04、I-01、I-02、I-05 | 远端 `agent_hub_test` 与桶 `agent-hub-test`。主 Agent 重跑 Vitest 31 项通过。正式对象由已校验字节写入，不复制可变 staging key。没有内容包的 revision 下载仍是 501 |
| T07 | DONE | T04，接口接 T05/T06 | D-01–D-05 | 迁移 `0002_deployment.sql`。主 Agent 重跑部署集成测试 9 项通过。HTTP begin 在门关闭时 409 `PRECONDITION_FAILED`，不写 attempt。远端库单测超过 30 秒，Vitest `testTimeout` 改为 120 秒 |
| T08 | DONE | T01、T03，接口接 T06/T07 | S-05–S-14 的本机部分，D-01–D-16 的本机部分。骨架见 T08a，完成前不得标 DONE | `swift test` 33 项通过。产品入口 `apply` 在门关闭时拒绝落盘。fixture 只在临时目录验证文件机制 |
| T09 | DONE | T01，接口接 T04/T08 | SwiftUI 管理面；不以 mock 结束 | `apps/macos`。`swift test` 15 项通过。对 3040 实跑：revision 已保存，部署返回 `PRECONDITION_FAILED`，未显示已安装 |
| T10 | DONE | T08，接口接 T04/T07 | CLI 退出码与管理 Skill 闭环 | `swift/AgentHubCLI` 7 项通过。`skills/agent-hub/SKILL.md`。门关闭时 apply 退出码 7 |
| T11 | DONE | T05、T07–T10 | helper、隔离多实例、CI/Compose。无证书不得声称公证通过 | Dockerfile 本地构建通过。Compose 使用根 `.env`，不内置数据库。CI 用一次性 Postgres，无密钥的 job 不访问真实桶。没有 helper、DMG、签名或公证，也没有部署生产 |
| T12 | DONE | T02–T11 | 独立审查与主 Agent 复验 | 2026-11-23 只读审查 ACCEPT。未支持端没有替代文件。四端调用、共享布局、编译 worker、helper、DMG、签名和生产部署仍未完成 |

DONE 只在主 Agent 审查 diff、运行检查，并在相关实现者之外安排独立审查后更新。Worker 声称完成不会直接标 DONE。

## 本批派发边界（2026-11-22 历史派发规则）

- T01 用 `fnm exec --using=22.22.1`。只改上表 T01 路径。只读参考 `~/project/mygithub/inwit/packages/dto`，不修改 Inwit。
- T02 使用临时 HOME 和临时仓库。开始前记录真实配置目录清单，结束后比对。发现写到临时树之外立即停止该客户端并记污染路径。不改真实个人 Agent 配置。
- T03 只在临时目录和 `swift/FileBackend` 试验。不碰用户 Agent 配置。
- 三方都不部署生产，不使用 Inwit 数据库或对象存储。


## 2026-11-23 原生基础功能补齐

- 设置支持持久化的跟随系统／浅色／深色、列表摘要开关、启动资源类型。主窗口保存侧栏／检查器显示状态，显示名跨启动保留。
- 服务地址可编辑、校验、保存及恢复默认值；保存地址优先于环境变量，重启生效。进程内连接地址固定，避免将当前会话凭据发往新地址。
- 资产列表新增刷新按钮与 Command-R、搜索清除；详情可直接收藏／取消收藏及复制原始正文。收藏只 PATCH favorite，失败保留已有列表状态。
- 本地状态页可导出 JSON 诊断，只含版本、状态、数量和活动 action/outcome/errorCode，不导出密码、token、正文、路径或活动错误原文。
- 验证：`swift test --package-path apps/macos` 共 60 项，59 通过、1 个 opt-in live 集成测试跳过。新增地址验证与收藏成功／失败测试。原生实测摘要和默认类型重启保存、无效地址禁用保存、收藏筛选、搜索清除和诊断导出；导出 JSON 已解析并核查字段。
- 当时列出的剩余能力，到 2026-11-24 的对应事实：GUI Keychain 适配、本机当前 PAT 吊销、Skill 包导入与上传已在代码中。正式 apply 仍关闭。Sparkle（RR-16）与 Helper/通知（RR-17）未实施。真实钥匙串、macOS 14、签名公证尚未验收。其他设备的 PAT 列表与完整恢复中心仍未接入。上面的 60 项测试计数是 2026-11-23 的记录。
