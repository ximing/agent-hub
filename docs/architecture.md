# Agent Hub 技术方案评审稿

状态：架构契约仍以本文和 [部署协议](deployment-protocol.md) 为准，行为以当前代码为准。`packages/compiler` 的 `deploymentEnabled` 只在资产种类为 skill、支持度为 native 且 `runtimeVerified` 时放行，当前四端 Skill 为开启，Command、Prompt、Rule 关闭。macOS 正式安装走 `DeploymentCore.apply(request:)` / `ManagedAssetInstaller`，带本机授权和已校验载荷。无载荷的 `DeploymentCore.apply(plan:context:)` 以及 CLI `deploy apply` 仍返回 `PRECONDITION_FAILED`，不写 Agent 目录。Sparkle（RR-16）与 Helper/通知（RR-17）未实施。复用过程记录在 [归档交付](archive/implementation/macos-reuse-result.md)。

2026-11-23 客户端方案正文是编写时的快照：[复用方案](archive/plans/macos-reuse-architecture.md)、[实施计划](archive/plans/macos-reuse-migration-plan.md)。其中「待实施」「正式 apply 全关」不代表当前安装入口。

日期：2026-11-22。服务端按当时核对的 Inwit 基建调整；源码差异见 [归档的基建参考](archive/research/inwit-server-baseline.md)。需求见 [PRD](prd.md) 和 [产品主线](product-core-workflow.md)，客户端能力见 [兼容矩阵](compatibility.md)。

评审 R1–R6 已落实为文档契约，细节以 [部署协议](deployment-protocol.md) 为准。T00–T12 的任务定义和台账已归档：[开发任务](archive/plans/development-tasks.md)、[实现台账](archive/plans/implementation-status.md)。

## 1. 总体决策

采用 Swift/SwiftUI 原生 macOS 客户端，服务端作为正式资产与版本的唯一权威来源，S3 私有桶存储内容包。客户端在线获取列表、正文和搜索结果，不复制完整业务数据库，不支持持久离线编辑。客户端保留安装产物和可靠部署不可缺少的少量状态。

服务端选型收敛为 **Node 22 + TypeScript ESM + Fastify 5 + Drizzle/pg + PostgreSQL + Zod 3 + AWS SDK v3**，使用 pnpm workspace，沿用 Inwit 的 API/独立 worker/迁移分进程模式。转换器放在服务端 worker，Swift 只实现本地发现、计划检查、合并、落盘和回报，不要求用户安装 Node.js/Rulesync。

生产复用 Inwit 的运维布局：GHCR 镜像、Docker Compose、入口反代、外部 PostgreSQL 和 S3-compatible 服务；Agent Hub 使用独立数据库、桶、凭据、镜像及容器。首版不引入 Redis、向量库或 LLM 服务，检索用 PostgreSQL。参考工程结构，不依赖 Inwit 服务运行。

适配层只封装四款 **CLI 的原生能力**。Command 仅用户主动调用，不生成 Skill 模拟；Rules 必须由 harness 随匹配文件/目录访问加载，不写 AGENTS/CLAUDE/GEMINI 启动指令充数。能力缺失返回 unsupported，证据不足返回 unknown，均不生成替代产物。最新结论以 [严格兼容矩阵](compatibility.md) 为准。

```mermaid
flowchart LR
    UI[SwiftUI 管理界面] --> API[Fastify 资产与版本 API]
    AG[其他 Agent] --> SK[管理 Skill]
    SK --> CLI[Swift CLI]
    CLI --> API
    API --> DB[(PostgreSQL)]
    API -->|同一事务入队| JOBS[(PostgreSQL jobs)]
    JOBS --> WORKER[独立 Node worker]
    WORKER --> CP[版本化编译器]
    CP --> S3[(S3 私有桶)]
    UI --> CORE[Swift 部署核心]
    CLI --> CORE
    BG[可选后台 Helper] --> CORE
    CORE -->|获授权后拉取计划| API
    CORE -->|短期签名 URL 下载| S3
    CORE --> FILES[Agent 配置和技能目录]
    CORE --> STATE[最小安装清单与恢复日志]
```

服务端维护 desired state，设备回报 observed state。浏览、编辑和发布版本不要求安装目标 Agent；部署必须在有该目录访问权的 Mac 上执行。

### 1.1 服务端工程约定

- `apps/server` 按领域组织薄 routes、业务 service、纯 `*-logic.ts`；`buildApp()` 统一装配，配置由 dotenv + Zod 启动校验。
- `packages/dto` 定义 Zod 请求/响应和 TS 类型；`packages/compiler` 维护独立确定性转换器。相对 TS 导入带 `.js`，运行前先构建共享包。
- schema 改动使用 Drizzle generate + 提交 SQL migration；生产单独 migrate 进程执行，不能直接推表结构。
- Swift 使用 Codable 对接同一 JSON 契约；共享 fixtures 校验空值、枚举、时间、游标和错误。首版不假设 Zod 能自动完整转换为 Swift。
- 业务错误统一 `AppError`，HTTP 返回 `{error:{code,message,details?}}`；Fastify request ID 关联日志。CLI 的 `{ok,data,error,requestId}` 是客户端包装。
- 所有资源操作按认证 `userId` 做属主校验；个人首版也不接受客户端提交任意 owner 作为查询权限。

版本以 Inwit manifest 为参考，在本仓库锁定并验证；不使用浮动 latest 作为生产依赖。具体参考版本、目录结构与代码链接见 [基建参考](archive/research/inwit-server-baseline.md)。

## 2. Swift 客户端划分

| 模块 | 职责 |
| --- | --- |
| `AgentHubApp` | SwiftUI 资产列表、编辑、项目绑定、部署预览和设备状态 |
| `HubAPIClient` | URLSession、分页、鉴权、revision 条件更新、错误模型 |
| `AgentDiscovery` | 读取版本、有效 home、配置来源、现有文件和共享路径；不全盘扫描 |
| `DeploymentCore` | 计划校验、S3 下载、包校验、锁、文件合并、日志、撤销 |
| `LocalStateStore` | 原子写 JSON manifest/journal；仅安装状态，不是业务内容库 |
| `agenthub` | Swift 命令行入口，与 GUI 共用 API 和 DeploymentCore |
| `AgentHubHelper` | 可选登录后台组件，拉取自动更新任务；关闭时由前台/CLI执行 |

建议以 Swift Package 拆分上述非 UI 模块。用 `actor` 隔离进程内状态，但多进程 GUI/CLI/helper 仍需 OS 文件锁；Swift actor 不解决跨进程互斥。

GUI 从 Finder 启动时不能假定有 shell 的 PATH 或 CODEX_HOME 等环境变量。首次检测可读取已知路径/应用信息，允许用户为每个 Agent profile 指定 binary/home；调用绝对二进制路径，不执行任意 shell profile。未确定 home 时不自动向默认目录写入。

发现上下文还包括 CWD、仓库根、`--add-dir`、信任与插件状态，不能仅按产品版本推断有效文件。路径根分别建模：Codex 的 `CODEX_HOME` 控制用户 config.toml/旧 skills，标准全局技能仍为用户 `HOME/.agents/skills`；Claude 使用有效 `CLAUDE_CONFIG_DIR`。启动指令仅只读盘点，不是部署目标。不以一个 `agentHome` 拼接全部路径。

macOS 首版直接交付未公证的 `AgentHub.app`。用户在 Finder 里按住 Control 点「打开」，或到「系统设置 → 隐私与安全性」点「仍要打开」。这不要求 Developer ID，也不把应用标成已公证。以后若有 Developer ID，可以再走 Hardened Runtime、公证和 DMG；那是另一条发行路径。首版不以 Mac App Store 沙盒为前提。若以后采用 App Sandbox，需要用户目录授权和 security-scoped bookmarks；文件访问仍可能受 POSIX/TCC 限制。默认不要求 Full Disk Access，也不尝试绕过权限。

后台组件由用户在设置中开启；可使用 `SMAppService` 管理 bundle 内 helper，展示系统注册状态。关闭后台时，服务器计划保持待执行，GUI/CLI下次在线再处理。[SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)

## 3. 数据模型

| 实体 | 关键字段 | 说明 |
| --- | --- | --- |
| Account / User | id | 同一个认证身份，数据库统一 userId；首版不实现团队角色矩阵 |
| Asset | id, kind, slug, title, tags, headRevisionId | 四类统一检索；slug不是跨设备文件身份 |
| Revision | id, assetId, baseRevisionId, contentDigest, sourceObjectKey, manifest | 不可变内容版本；保存内容引用及资产依赖 |
| Project | id, name, repositoryHint | 服务器项目身份，仓库 URL 只是提示，不要求所有项目有 Git |
| Binding | id, assetId, scope, projectId?, targets, revisionSelector, enabled, generation, requiredSemantics | 资产分发意图；版本、目标或授权语义变化递增 generation |
| Device | id, userId, name, credentialId, lastSeen | 元数据身份与 PAT 分开；设备 ID 不能独立认证 |
| DeviceProject | id, deviceId, projectId, localInstanceId, generation | 路径映射变化递增版本；绝对路径主要留本机；支持多个 worktree |
| DeviceSubscription | deviceId, bindingId, localInstanceIds, enabled, generation | 设备明确加入绑定；撤销也保留版本/tombstone |
| AgentProfile | id, product, surface, version, adapterVersion, capabilities, generation | home/配置/版本改变使旧计划失效；记录 support、证据与 runtimeVerified |
| Artifact | id, revisionId, adapterVersion, profileKey, digest, objectKey | 编译结果，不包含设备绝对路径 |
| DeploymentPlan | id, deviceId, planDigest, generationSnapshot, ownerSetDigest, targetGroups, operations, expiresAt | 冻结全部 owner 的 resolved revisions、映射/profile 和授权范围；按物理目标规划 |
| DeploymentAttempt | id, planId, acceptedGenerationSnapshot, startBefore, phase | begin 在线事务创建；一次本地有界事务的授权与恢复身份 |
| PhysicalTarget（本机） | groupId, rootId, relativePath, kind, owners, observedDigest, desiredDigest | 安装位置身份与当前 inode 分离；独立记录实体包和链接入口 |
| OwnershipBaseline（本机） | baselineId, target/key/entry, originallyPresent, originalValue, owners | 首次纳管原值；最后 owner 安全撤销前不可按短期 TTL 清理 |
| DeploymentReceipt | planId, operationId, phase, fileHashes, error, appliedAt | 不含临时签名 URL；与实际运行验证分开 |
| AccessToken | id, userId, deviceId?, hash, preview, revokedAt | 每设备/远程 Agent 独立令牌；明文只在签发时返回 |
| Job | id, userId, type, payload, status, attempts, runAt, leaseId | PG 队列，至少一次执行；业务产物幂等发布 |
| SyncChange / SyncCursor | userId, sequence, scope, resourceId, revision | 小型失效通知，游标以十进制字符串传输 |
| UploadSession / IdempotencyKey | userId, operationId, state, expiresAt | 管理上传状态、请求重试与结果复用 |

元数据、绑定和文本检索索引放 PostgreSQL。源文件/包和编译包放 S3；为了检索而派生的文本索引不是另一套正文编辑源。每个 revision 的 manifest 保存文件相对路径、长度、SHA-256、类型及执行位。

首版搜索采用 userId 过滤后的标题/描述/正文派生文本 `ILIKE`、标签筛选和稳定分页，支持中文子串；必要时评估 `pg_trgm`。不把内置英文分词配置当成中文全文检索。达到 PRD 的个人资产规模指标后再考虑独立搜索服务。

规则模型：`body + pathPatterns + matchBase + triggerEvents + scope + targets + perTargetOptions`。仅支持原生访问触发的路径条件，记录发现根与正文注入时机；不包括 always/model/manual 等其他语义。作用域属于 Binding，全局存放不意味着全局常驻。不能表达这些条件的 CLI 直接拒绝 Rule 绑定。

Command 模型：模板正文、参数 schema、`invocation: userOnly`、`nativeEntry` 和目标约束。Claude/Grok 使用原生命令文件，必须生成合法 `disable-model-invocation: true`；Codex 仅提供单独选择的 `codexPreset` 编号模板，不支持任意命名 `/name`。原生参数插值按目标核验，Codex presets 不伪造 `$ARGUMENTS`；需要未支持参数能力的绑定直接拒绝。Prompt 的 GUI 填参/复制仍独立，不视为 CLI 命令支持。

Codex preset 绑定保存 slot（0–9）、label、input 与配置作用域；槽位总数和 8,000 UTF-8 字节等限制在编译前检查。不能默认占据槽 0，也不自动把已有命名 Command 改成编号入口。Skill 的调用策略只影响 Skill 自身，不是 Command 适配选项。

Skill 包统一管理，额外记录 requiredSemantics 与 optionalExtensions。受管 Skill 的正文只放在本机 `~/.agent-hub/skills/<稳定资产键>/`。资产键是来源身份和版本通道的摘要，不是文件内容摘要：Hub 材料为服务、账户、资产，外部材料为 plugin 与 externalId，再加 `follow` 或 `pin`。内容更新后目录名不变。同一可更新组只有一份实体。各 Agent 的全局和项目入口是指向该实体的目录软链，中央原子替换后既有软链不用重建就能读到新内容。固定版本与自动更新不能共用一个实体：需要两种通道时分成两个目录，不能改写已固定的那一份。runtimeVerified 仍只放行已在该客户端验证过的原生 Skill；未知或不支持的语义继续阻止安装，不能把厂商字段的“可解析”当成跨端等价。旧的“`.agents/skills` 里放一份共享实体”不再是产品安装路径。

## 4. S3 内容发布与下载

桶始终私有。客户端持有 Hub 的设备凭证，不持有长期 AWS access key。沿用 Inwit 的 AWS SDK v3 与可配置 S3-compatible endpoint：服务端通过部署环境注入独立存储凭据；具备 IAM role 的云环境可使用默认凭据链。只签发属主校验后的精确对象 URL，签名 URL 不写入日志、不作为稳定资产地址。[AWS 预签名 URL](https://docs.aws.amazon.com/AmazonS3/latest/userguide/using-presigned-url.html)

沿用 `ATTACHMENT_S3_*` 配置风格，使用独立私有桶；不保留 Inwit 可选公开桶开关。数据库只保存 key/摘要/必要 VersionId。签名地址必须对 Mac 可达；VersionId、checksum、multipart 和生命周期能力按实际服务验收，不假设所有兼容服务完全等同 AWS。

### 4.1 发布流程

1. 客户端请求 upload session，提交文件数、大小、内容摘要和基础 revision。
2. 服务端返回短期 PUT URL，目标为独立 `staging/<account>/<upload-id>/...`，不能直写已发布对象。
3. 客户端上传；finalize 事务内标记 validating 并入队，返回 job ID；worker 校验实际长度、摘要、包路径及解包上限。此时不能显示正式发布成功。
4. 服务端把通过验证的字节复制/写入不可覆盖的正式 key；或固定 S3 VersionId 后引用。校验与发布必须绑定同一份字节：使用已验证的服务端暂存副本，或对固定 VersionId 校验并复制；不能先校验可变 key，再无条件复制可能被重传替换的对象。避免上传 URL 尚未过期时对象又被覆盖。
5. 校验完成的 upload session 才可创建不可变 revision；发布事务用基础 revision 条件更新 Asset head，并入队所需编译任务。基础 revision 已变则返回冲突，不移动 head。
6. 独立 worker 调用编译器生成目标包并保存 manifest/digest；源版本已发布和目标编译完成是不同状态。失败的目标标失败，不能标成可安装。
7. 未引用 staging 对象由生命周期规则清理；事务失败不影响旧正式 revision。

建议 key 形式：`accounts/<id>/revisions/<revision-id>/source.bundle` 与 `.../artifacts/<profile>/<adapter-version>/<digest>.bundle`。对外 API 使用资源 ID，不让客户端传任意 bucket/key 获得签名。

### 4.2 下载与本地生命周期

1. 设备获取冻结的计划和 artifact 摘要，再请求对应 GET URL，建议有效期 5 分钟。
2. URLSession 下载到临时 staging；过期后重新请求 URL，不能悄悄转公共访问。
3. 校验整个包及每个文件摘要；S3 ETag 不作为通用 SHA-256。
4. 解包禁止绝对路径、`..` 逃逸、越界 symlink/hardlink、同名大小写碰撞、特殊设备文件。首版导入软链转为包内普通文件或报错，不盲目保留外链。
5. 把已校验文件原子替换进 `~/.agent-hub/skills/<稳定资产键>/`，再把本机授权映射得到的 Agent 入口做成指向该目录的软链。入口路径只来自本机授权；服务端计划不携带任意绝对路径或 shell。同一资产的多个 Agent 入口复用同一实体。下载成功或计划生成都不是安装成功，本机台账记下实体和链接之后才算安装完成。默认迁移只搬台账已归属且内容仍与记录一致的旧真实目录。用户也可以在这一次安装里明确要求覆盖：CLI 在 `sources install` 加上 `--replace-selected`，macOS 安装表单打开「覆盖选定目录中已有的 Skill」。它只替换各选定位置上的同名真实 Skill 目录，包括已修改或没有旧记录的目录，并把它换成指向中央实体的软链，正文使用这次已校验的包。不跟随软链，不碰其他 Skill，后台自动更新也不会这样做。后台更新仍拒绝无归属同名目录，也不跟随用户已有软链去改外部目标。中央实体被手工修改后，自动更新停止并保留恢复资料。
6. filesApplied 且本地 manifest/receipt 持久化后删除下载压缩包/解包临时副本，不等待服务器 ACK；ACK 失败只保留小收据。回滚材料按事务状态独立保留。单文件包无需为了缓存再复制到长期 library。

“用的时候下载”定义为预览/编辑取正文、安装/更新取文件包。原生 `/命令` 和自动技能发现依赖磁盘文件，所以不是等模型调用技能时才下载首个 SKILL.md；否则菜单和发现阶段就没有资产。大附件按使用时下载可作为未来显式远程资源能力，首版完整安装已绑定包。

## 5. 最小本地状态与断网行为

| 数据 | 保存位置/生命周期 | 必要性 |
| --- | --- | --- |
| 登录和设备凭据 | Keychain；注销可撤销 | API 访问 |
| 项目路径/Agent home/设备 ID | Application Support 的小型配置 | 每台 Mac 的路径不同 |
| 安装清单 | 小型 JSON，按物理路径记录 owners/hash/revision | 判断拥有权、漂移、撤销 |
| 首次纳管基线 | 私有状态中按键/entry 保存原始存在性、值、来源及 baseline 摘要，直到最后 owner 撤销成功 | 长期恢复原配置；不能被后续更新覆盖或清缓存删除 |
| 同步游标和待 ACK 收据 | 小型 JSON，直到服务端确认 | 补偿事件丢失、避免假成功 |
| 未完成事务日志及备份 | 每次事务目录；终态后清理 | 处理中断时可恢复 |
| 无冲突成功事务的一代恢复副本 | 默认短期保留，建议 24 小时；可配置立即清理 | 仅用于近期事务恢复；不是首次纳管基线；冲突材料不适用此 TTL |
| 下载临时包 | 事务结束清理；异常启动时回收 | 传输/校验 |
| 已部署文件 | Agent 原生目录，直到解除绑定 | Agent 直接读取；不是可随意清除的缓存 |
| 列表、正文和编辑草稿 | 内存，不建完整磁盘缓存 | 在线 UI；窗口关闭前提示未保存 |

使用 ephemeral URLSession 配置或明确关闭磁盘 URLCache，避免“无缓存”设计实际被默认网络缓存破坏。日志不记录正文、令牌和签名 URL。调试导出由用户显式触发。

断网时不新建服务器 revision、不生成新的安装计划；已安装资产继续被 Agent 读取。本地未完成事务只做恢复/确认，不把未知旧计划当作最新授权。首版离线只允许取消未完成事务；解除已安装绑定必须在线更新 desired state，避免重连后被原绑定重装。若未来允许离线解绑，必须增加 durable local suspension 和待确认 mutation。

安装清单丢失或损坏时进入 `recovery-required`。服务端 desired state 只能重建分发意图，不能证明本机文件归属或原始存在状态；重新核验并显式纳管前，不凭同名或相同哈希删除文件。目录迁移/重命名保留稳定 localInstanceId，经用户重新选择并校验后更新映射，不依据目录名称自动认领。

不建设完整离线编辑队列。App 崩溃前未保存的内存草稿可能丢失，界面应持续显示保存状态；这是最小缓存设计的明确取舍。

## 6. 编译器与适配器边界

服务端先按 `assetKind × nativeEntry × scope × clientVersion` 检查能力，再执行 `compile(assetRevision, targetProfile, adapterVersion)`，输出确定性文件树或受限原生配置项、摘要和诊断。只转换同一原生类型的格式，不用 LLM 改写语义，不产生 Command→Skill 或 Rule→启动指令。unsupported/unknown 不入队编译替代产物，不能靠重试变成成功。

Swift `discover/plan/apply` 负责实际目录。服务器只下发逻辑路径，例如 `claudeProjectRules/agent-hub/ah-xxx.md` 或 `codexUserPresetSlot/3`；Swift 用本机受信任 profile 映射到授权根和固定 TOML 键。绝对路径、未知根、任意 shell 命令都不能成为服务器计划的可执行操作。

支持的本机操作是有限集合：创建/替换受管原生文件与 Skill 包、更新受管 Codex preset 键、创建指向受管 Skill 的逐包链接、添加受管 Antigravity skills.json entry，以及撤销这些产物。链接与 manifest 绝对路径由 Swift 按本机授权映射生成，不接收服务端任意路径；入口与实体分别记录所有权。客户端内置操作 schema，不提供任意 JSON 修改或 AGENTS/CLAUDE/GEMINI 区块操作。详见 [部署协议](deployment-protocol.md)。

原生 Command 校验不仅检查菜单名，还检查模型调用禁用字段，YAML 错误直接失败。Codex preset 只可更新 `tui.presets.<slot>.input/label`；用保留注释/格式的 TOML 编辑方式处理，既有槽未纳管时不能覆盖。同槽按字段合并，产物同时提供 input/label，无标签明确写空字符串。记录每键 preimage/owner，识别可信项目/CLI override 来源与 TUI 的只读限制，不能把它误当本机来源文件可任意覆盖。外部 TOML 变更热重载未验证，提示新会话/重启。不能整份重写配置或修改无关设置。

Rulesync 的 Codex 旧 prompts 输出不适用于已查当前 CLI，Antigravity Command→Skill 则违反本产品类型边界，均禁用，而非补元数据后继续使用。只评估真正同类原生格式的有限复用，并用自己的 golden fixtures 验证；不采用全目标生成。[复用评估](archive/research/open-source.md)

目录范围与任意 glob 不能混为一谈；存在缺口返回 `UNSUPPORTED_RULE_TRIGGER`，不提供改成始终加载的降级。能力状态 `native/native_limited/unsupported/unknown` 与 docs/source/runtime 证据分离；原生有限入口须明确选择，其限制不能靠“接受转换”绕过。

## 7. 共享路径、覆盖与所有权

安装清单按授权根下的物理安装位置建模，归并别名，但链接入口与目标实体分别拥有身份。规划先聚合全部 Binding/Subscription owners 并统一解析 desired revisions、digest 和必需语义：全部一致才生成一次物理操作并一起推进 observed 状态；分歧返回 `TARGET_PATH_CONFLICT`。不能拿另一个 owner 的旧 observed 内容阻止共同升级。ownerSetDigest 与 generation 是计划前置条件，详见 [协议第 1 节](deployment-protocol.md#1-按物理目标聚合期望状态r1)。

`effectiveReaders` 与 `requestedTargets` 分开：`.agents/skills` 可能被 Codex/Antigravity/Grok 读取，部分 `.claude` 资产也被 Grok 读取。按真实扫描深度判断；Rule 条件、Command 人工调用，以及 Skill 的 requiredSemantics 均须在全部实际读取者上保持。任一要求无法表达或证据未知，返回 `CROSS_READER_SEMANTIC_GAP` 并阻止共享应用。Skill 共享不能用于建立 Command 支持。

卸载一个 Agent 只移除该受管入口软链。同一中央实体仍被其他入口或检出引用时，实体保留。最后一个引用移除后，实体改名移到中央库里的恢复目录，不跟随链接删除外部目标。独立入口可以撤销，但还需列出剩余来源。严格不可见无法满足时返回 `TARGET_ISOLATION_UNSUPPORTED`，不修改兼容开关。管理状态、预计发现状态与实机验证状态分开保存。

规则重复加载按会话可能读取的路径检查；只能在触发语义一致时复用同一输出，否则阻止。不能关闭 Grok compatibility 或新建 CLAUDE.md 改变加载来掩盖问题。既有启动指令只读观察，本产品不接管。

Skill 同名冲突、command/skill 同名、内置命令同名由各适配档案单独判断。Hub 默认 slug 使用 `ah-` 前缀降低冲突，但前缀不是隔离保证。

## 8. 文件写入、冲突与恢复

1. 生成 plan：列出 expectedExistingHash、输出摘要、owner、格式差异与发现影响；plan 固定资产 revision 和适配版本。保存 binding 先前接受的能力语义快照，计算 capability delta：新增工具临时授权、Skill 允许隐式调用、新增 shell 预处理/脚本等超出范围时停止自动应用。Command 允许模型自主调用则直接拒绝，不能通过人工确认绕过 userOnly 约束。Claude `allowed-tools` 是临时授权，不是限制白名单；普通正文更新不因此重复确认。
2. 下载校验后持有全局协调锁和目标锁，重新发现本机映射/profile；在线 begin 校验设备、完整 generations、resolved revisions、ownerSetDigest 和计划期限。任一意图变化返回 STALE_PLAN。begin 是本次有界本地事务的授权边界；之后的新意图按新计划收敛，旧收据不覆盖新 desired。
3. 通过锚定授权目录的文件后端重新核对身份、类型、摘要与链接；本机映射修改使用同一锁。外部竞争按第 6 节协议保全和报错，不能只凭哈希预检查声称没有竞态。
4. 首次纳管持久化不可被更新覆盖的 baseline，每次操作另存 preimage/journal。替换/删除必须保全实际被移走的对象并验证，新建不能覆盖并发出现的文件；具体 macOS 原语先通过 POC。Codex 配置只改受管键并保留无关内容、必要 POSIX mode、ACL/xattr。私有状态目录 0700、文件 0600，脚本执行位按 manifest 生成。
5. 多文件 skill 以完整暂存目录切换，记录阶段；已有目录重命名/替换和跨目录操作不是全局事务。中断后按 journal 恢复，不保证读者从未见到短暂切换。
6. 更新安装清单，再持久化待 ACK receipt，随即清理下载临时副本；回报丢失只重传 receipt，不重写文件。备份按独立生命周期保留，不受 ACK 重试无限延长。
7. 失败回滚只对仍匹配本次写入摘要的产物恢复；如果期间出现外部修改，转 conflict，保留恢复材料。

条件 Rule 使用独立原生文件，不使用 AGENTS 受管区块。Codex preset 按 TOML 键记录所有权；重复键、解析异常、槽位被外部修改时停止。撤销只恢复该键原值/删除本工具创建的键，其他键不变；配置文件原本存在时即使最终为空也保留。文件或目录不在当前 native adapter 的允许集合中就不能写入。

原值来自首次纳管 baseline，不是最近一次更新备份；最后 owner 恢复成功并提交清单后才释放。文件写入不能保证与任意外部编辑器形成全局事务：部署前发现的修改停止覆盖，事务中捕获的竞争保全双方并报 conflict，长期旧句柄后续写入等边界按 [协议第 6 节](deployment-protocol.md#6-文件写入与外部竞争边界r6) 展示，不虚报自动合并或绝对无竞态。

不做通用 Markdown 自动三方语义合并。清单哈希能判定未改变；已变化则提供保留本地/明确恢复/显式导入新 revision。需要比较时从 S3 取基础包，避免常驻完整基础副本。权限/磁盘满/文件锁错误各自返回稳定错误码。

## 9. 服务端 API 草案

所有路径均为本项目拟议 API，并非已经存在的服务。采用 Inwit 的 `/api` 入口约定并增加 `/v1` 版本；运行健康检查保持 `/health`。HTTP 错误与 CLI envelope 按 §1.1 区分。

| API | 职责 |
| --- | --- |
| `POST /api/v1/auth/register` | 用显示名和至少 8 位密码创建个人账户，并返回短期 Bearer 会话 |
| `POST /api/v1/auth/login` | 个人账户密码登录，返回短期 Bearer 会话以签发设备凭据 |
| `POST /api/v1/auth/access-tokens` / `DELETE /api/v1/auth/access-tokens/{id}` | 签发或撤销本机/远端 Agent 的独立 PAT |
| `GET /api/v1/me` | 返回当前认证账户与关联设备信息 |
| `GET /api/v1/assets?kind=&q=&cursor=` | 分页检索与元数据 |
| `POST /api/v1/assets` | 新建资产身份 |
| `POST /api/v1/uploads` / `POST /api/v1/uploads/{id}/finalize` | S3 上传会话与校验 |
| `POST /api/v1/assets/{id}/revisions` | 基于基础版本发布；条件冲突返回 409 |
| `GET /api/v1/assets/{id}/revisions` | 版本列表 |
| `POST /api/v1/revisions/{id}/download` | 授权后获取短期下载地址 |
| `POST /api/v1/projects` / `POST /api/v1/devices` | 项目和设备注册 |
| `PUT /api/v1/device-projects/{id}` | 设备项目实例映射，不下发任意绝对路径 |
| `POST /api/v1/bindings` / `PATCH /api/v1/bindings/{id}` | 固定版本/跟随更新与目标设置 |
| `POST /api/v1/deployment-plans` | 冻结输入，生成目标操作和诊断 |
| `POST /api/v1/deployment-plans/{id}/begin` | 在线幂等校验完整 generation/owner 快照，创建执行 attempt；失效返回 STALE_PLAN |
| `PUT /api/v1/devices/{id}/subscriptions/{bindingId}` | 以 base generation 更新订阅/实例，撤销递增版本并保留 tombstone |
| `GET /api/v1/devices/{id}/desired-state` | 全量小型部署清单；用于游标失效后的重建 |
| `GET /api/v1/sync?since=` | PG 变更游标轮询；事件只带 ID/revision，失效后重建 |
| `POST /api/v1/deployments/{id}/receipts` | 幂等设备回执 |
| `GET /api/v1/jobs/{id}` | 上传校验/编译的进度和结果；不代表 Mac 已部署 |

Mutation 使用 idempotency key；写 revision 使用 ETag/baseRevision；文件操作用 expected hash。三者各解决重复请求、并发业务编辑、本地外部修改，不能互相替代。

状态机：`planned → queued → downloading → staged → applying → filesApplied → pendingReload/verified`。另有 `conflict / failed / canceled / partiallyApplied / recovery-required`。`verified` 必须记录 verification method、客户端版本、时间和证据；文件哈希检查只能得出 filesApplied。

## 10. CLI、管理 Skill 与远程 Agent

CLI 示例契约：`assets search|get|create|update`、`bindings add|remove`、`deploy plan|apply|status`、`import scan|apply`。默认输出人类可读文本，`--json` 输出统一 `{ok, data, error, requestId}`。

退出码建议：0 成功，2 参数错误，3 未认证，4 版本冲突，5 部署冲突，6 网络不可用，7 不支持，8 本地权限失败。具体数字在实现冻结后成为 CLI 稳定协议。

管理 skill 写清：先读 `--help`/接口版本、使用结构化输入文件、报告真实作用域和部署结果、不直接编辑安装 manifest、不把源资产保存成功说成已部署。

GUI、CLI、helper 共用 Swift core 并使用同一跨进程锁；凭据通过同开发者签名的 Keychain 访问策略或独立 PAT 登录接入，不能把 Token 放进 SKILL.md。首版优先 HTTP/CLI，MCP 后续复用同一 API，不再建立另一套管理逻辑。

鉴权采用 Inwit 的 Bearer PAT 模式，并针对多 Mac 裁剪：个人账户通过服务端初始化命令建立；密码登录（Argon2id 校验）获得短期 Bearer 会话，再签发本机专属 PAT，写入 Keychain。服务端仅保存 hash/preview，明文仅签发时返回；撤销设备同时撤销该凭据。CLI/helper 使用本机凭据，远端 Agent 单独签发。不复用 Inwit 账户数据库、JWT 密钥或 PAT。Mac 的「使用统一账号登录」走本服务的授权码 + PKCE：Keycloak client 为 `agent-hub`，audience 为 `agent-hub-api`，与 Inwit 和 `super-agent-native` 分开。服务端换票后用一次性 code 把 Hub 会话交回 `agenthub://`。运行时按 `(issuer, sub)` 找到或新建 Hub 账户，不按显示名并进已有密码账户。首版不依赖 OAuth device flow。

运行于云端的 Agent 使用独立可撤销 PAT/服务凭据调用资产 API，仅生成部署意图。Mac 在线且对应绑定已授权才落盘；远程 Agent 不能透过 API 指定任意本机路径或执行任意 shell。

## 11. 发布前技术验证

- Swift GUI 与 CLI 在不同 PATH/home 环境下识别同一配置。
- S3 URL 过期、上传后重复写 staging、对象损坏、内容摘要不符均不能发布错误 revision。
- 更新包中路径逃逸、大小写碰撞、外链、解包超限被拒绝。
- 两个进程同时更新同一项目、部署期间用户修改文件、磁盘满、进程中断均保留可解释状态。
- `.agents` 共享和 Grok 兼容读取导致的额外可见性在计划里出现。
- 四个客户端的发现/调用/重载使用独立运行证据；详见 [验收计划](archive/plans/acceptance.md)。

## 12. 需要评审的取舍

Swift 原生客户端不承载 Node 转换器；中心编译减少 Mac 依赖，但需维护服务端 adapter 与本机输出 schema 的兼容。首版是四款 CLI 的逐类型能力表，不是“四端全功能”。原生事实有据但运行未验证的项标清实验状态；缺失原生能力的项没有部署操作，不能让用户选择 Skill/启动指令兜底。

最小缓存意味着服务端不可用时无法搜索未安装资产、查看历史或持久保存新编辑；已安装资产不受影响。短期恢复副本、安装清单与原生产物是可靠部署所需状态，不以“清缓存”动作一并删除。

## 13. PG worker、同步与发行

服务端使用 Inwit 风格 PG `jobs` 表：业务事务内入队、独立 worker 用 `FOR UPDATE SKIP LOCKED` 领取、心跳、退避重试及超时回收。Hub 补充 leaseId 条件提交与唯一产物键，防止任务重试或旧 worker 迟到导致重复发布。验证、编译和清理是本产品任务，不搬入 Inwit 的 Agent/学习管线。

设备通知首版使用 `/api/v1/sync?since=` 游标轮询，携带资源 ID/版本而非正文；前台约 5 秒、后台 30–60 秒可调。变更事件与业务事务一致提交，每用户游标行锁确保该用户序号与提交顺序一致；游标失效时握手后重取小型 desired state，再补拉事件。定期核对 desired state，服务端通知不要求本地完整业务缓存。

生产三个进程共用一个固定 SHA/digest 的 GHCR 镜像：migrate 成功后启动 API 与 worker，发布前停止旧 worker；采用兼容迁移，避免旧 API 被新 schema 破坏。Compose 连接已有外部 PG/S3，通过独立反代域名/端口访问；具体资源在实施时分配。镜像仅打包 DTO、compiler、server 与迁移 SQL，Swift 单独发行。

CI 在构建镜像前运行类型检查、DTO/编译器构建、Vitest 与专用 PG 集成测试。纯单测不启动数据库；集成测试缺 PG 应失败。API 存活与 readiness、worker 心跳分别验证；PG 备份和不可变源包备份共同构成恢复基础。实现映射、与 Inwit 的差异和发布细节见 [基建参考](archive/research/inwit-server-baseline.md)。

### 已有云端 Skill 检出的纳管

`HubCheckoutInstaller` 是 GUI/CLI 共用的正式纳管能力：校验已认证云端版本与本机完整包、迁移到中央实体、原子替换已选软链并写入 `hubCheckout` 安装记录。该来源没有服务端部署回执；更新复用 `ManagedDirectoryCommitEngine`，按实体刷新所有入口记录。CLI `installations adopt/check/update/uninstall` 提供入口；GUI 的安装轮询识别此来源。`ManagedInstallationRecord.authorization()` 重建显式选择的原生配置目录，普通安装仍使用原有默认目录映射。
