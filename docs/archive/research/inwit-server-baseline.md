# Inwit 服务端基建参考与 Agent Hub 选型

时点说明：这是 2026-11-22 的选型快照。下文「采用 / 尚未实现」对应当时的设计决定。服务端已按该选型落地，见 [实现台账](../plans/implementation-status.md)。本文行号仍对应当时的 Inwit 工作树。

核查日期：2026-11-22。参考本地 `~/project/mygithub/inwit`，读取时 HEAD 为 `c483aacabc280190915ac469b83a8177cb8cd500`；以下事实以本次工作树源码为准，不代表已核验线上部署。通过 CodeGraph 定位并阅读实现，同时检查 package manifests、Dockerfile、Compose 与发布 workflow。未读取实际 `.env`、部署凭据文件，未连接生产服务，未修改 Inwit。

本文件中的 Inwit 源码链接以两个仓库位于同级目录为前提。标记“采用”表示 Agent Hub 的设计决定，尚未实现。

## 1. 调整后的技术选型

| 层次 | Inwit 实际实现 | Agent Hub 采用方式 |
|---|---|---|
| 运行时/仓库 | Node 22+、pnpm 10.30.3、ESM、TypeScript | 同样采用 pnpm workspace；TS 相对导入带 `.js` |
| HTTP | Fastify 5，`buildApp()` 统一装配领域路由 | 采用，API 前缀 `/api/v1`，健康检查 `/health` |
| 数据访问 | PostgreSQL、`pg`、Drizzle ORM | 采用；独立业务库/角色，复用现有 PG 服务的部署方式 |
| 迁移 | Drizzle schema → generate → SQL migration；独立 migrate 进程 | 采用，禁止生产 `push` 或应用启动时任意改表 |
| 契约 | `packages/dto` 的 Zod schema、推导 TS 类型、ISO 时间字符串 | 新建 `@agent-hub/dto`；Swift Codable 通过契约样例验证，不直接导入 TS |
| 配置 | dotenv + Zod 启动校验，测试独立 `.env.test` | 采用，只保留本产品必要配置 |
| 鉴权 | Argon2id、JWT/cookie、Bearer PAT，可选 OIDC | 原生端/CLI 使用每设备独立 PAT；密码登录建立短期会话以签发 PAT；OIDC 后续可接 |
| 对象存储 | AWS SDK v3，S3-compatible endpoint，服务端签发 URL | 采用，独立私有桶，服务端注入凭据；增加不可变版本发布协议 |
| 异步任务 | PG `jobs` 表，事务入队，独立 worker，`SKIP LOCKED`、心跳/重试/超时回收 | 采用队列结构，任务改为校验、编译、清理；首版不引入 Redis/BullMQ |
| 多端通知 | PG 变更记录、游标轮询、失效后重新同步 | 采用小型失效通知；不复制 Inwit 的客户端实体缓存方案 |
| 日志/错误 | Fastify 结构化日志、request ID、AppError、统一 error handler | 采用；HTTP DTO 与 CLI 输出 envelope 分开 |
| 生产运行 | GHCR 同一镜像运行 migrate/server/worker，Compose，入口反代 | 采用；独立镜像、容器名、域名/端口与配置 |
| 测试 | Vitest、真实 PG 隔离 schema、服务注入 seam | 采用测试结构；纯单测独立配置，CI 集成测试必须有专用 PG |
| 搜索/AI | Qdrant + Meilisearch + embedding/rerank、Agent worker | 首版资产检索用 PG；不引入学习业务所需的向量/LLM 链路 |
| 桌面 | Tauri 远程站点壳 | 本项目仍为 SwiftUI；不复制 Tauri 或 Web 静态站点构建 |

证据：[根 package](../../../../inwit/package.json)、[server package](../../../../inwit/apps/server/package.json)、[服务端约定](../../../../inwit/apps/server/CLAUDE.md)、[app 装配](../../../../inwit/apps/server/src/app.ts)、[DTO 约定](../../../../inwit/packages/dto/CLAUDE.md)。

依赖范围的参考快照为 Fastify `^5.2.1`、Drizzle ORM `^0.45.1`、drizzle-kit `^0.31.9`、pg `^8.14.1`、Zod `^3.24.2`、AWS SDK `^3.1132.0`、TypeScript `^7.0.2`、Vitest `^5.0.0`。这是 Inwit manifest 的声明，**不是对全部实际解析版本或当前最新版本的断言**。Agent Hub 初始化时建立自己的锁文件，验证这组版本后固定；Docker 使用 `pnpm install --frozen-lockfile`，不在部署时临时升级。

## 2. 建议仓库结构

```text
apps/
  server/
    src/
      app.ts / index.ts / worker.ts / config.ts
      auth/ assets/ revisions/ projects/ devices/ bindings/
      deployments/ uploads/ storage/ jobs/ sync/
      db/ plugins/ utils/
    drizzle/
    Dockerfile
  macos/                 # SwiftUI App、签名与发行工程
packages/
  dto/                   # Zod、TS 类型、API 契约及 JSON 测试样例
  compiler/              # 确定性编译器、四端 adapters、golden fixtures
swift/
  AgentHubCore/           # API client、发现、部署、最小状态；Swift Package
  AgentHubCLI/            # 复用 core 的 agenthub 可执行文件
skills/agent-hub/
scripts/                 # 契约/管理 skill 文档生成与校验
docker-compose.prod.yml
.env.production.example
```

按领域分层沿用 Inwit：`*.routes.ts` 只鉴权、parse 与调用 service；`*.service.ts` 做事务/查询和 DTO 映射；`*-logic.ts` 放纯函数。编译器不依赖 Fastify、数据库或用户设备绝对路径；worker 提供源文件并存储结果。

DTO 是网络语义的唯一来源，但不是承诺一键生成全部 Swift 代码。首版 Swift `Codable` 可手工维护，通过共享 JSON fixtures 校验 required/optional/null、枚举未知值、ISO 时间、decimal-string 游标与错误结构；后续再评估生成器。不得将 Zod transform/refine 当作能无损自动翻译到 Swift 的契约。

## 3. 数据库、任务与变更通知

独立数据库建议命名 `agent_hub_dev/test/prod`，独立角色；同一 PG 实例可复用，Inwit 的表、迁移历史、账号记录与凭据不共用。所有业务查询携带当前 `userId` 并做资源属主校验；个人首版也保留这一边界，不引入团队 RBAC。生产 PG 大版本在建库时确认，不能从客户端依赖或历史部署记忆推定线上版本。

除原方案领域表外，新增基础设施表：`users`、`access_tokens`、`jobs`、`sync_changes`、`sync_cursors`、`idempotency_keys`、`upload_sessions`。认证用户即领域 Account，二者不维护两套身份；原模型的 `accountId` 在数据库统一映射为 `userId`。

任务流程：

1. API 在业务事务内写 revision/上传会话状态并 `enqueueJob(tx, ...)`，避免已提交业务却未入队。
2. 独立 worker 用 `FOR UPDATE SKIP LOCKED` 领取到期任务，事务内切换 running。
3. 在事务外下载/校验/编译；以 `(revisionId, profileKey, adapterVersion)` 等唯一键幂等发布 Artifact。
4. 成功/失败更新任务与业务状态，并写失效事件；UI 能看到编译中、可安装或失败。
5. 心跳、退避、次数上限和超时回收沿用机制；补 `leaseId` 条件更新，旧 worker 失去租约后不能提交迟到结果。队列为至少一次执行，不宣称 exactly-once。

任务建议为 `verify_upload`、`compile_artifact`、`reconcile_bindings`、`cleanup_objects`；不运行上传技能包的脚本。服务端 worker 负责准备内容与意图，本机 helper 才能安装文件。两者状态独立，worker 成功不等于所有 Mac 已部署。

参考：[事务入队](../../../../inwit/apps/server/src/jobs/enqueue.ts)、[领取与回收](../../../../inwit/apps/server/src/jobs/queue.ts)、[数据库连接](../../../../inwit/apps/server/src/db/index.ts)。租约 fencing 与本产品任务类型属于新增设计，不冒称 Inwit 已有通用实现。

通知选择 `GET /api/v1/sync?since=` 轮询，返回 cursor、changes、more、resetRequired；只带 ID/版本/操作，不带完整正文。Mac 被通知后重新请求所需元数据或 desired state。前台建议约 5 秒，后台 30–60 秒加抖动/退避，恢复连接立即核对；这是可调参数，不照搬 Inwit 的高频轮询。

游标使用十进制字符串。变更与业务事务一致提交；每个用户先锁 `sync_cursors` 行，再分配该用户序号并写事件，使同一用户的提交顺序可被游标表达，避免普通 sequence 分配顺序与提交顺序不同造成漏事件。过期、未知或越界游标要求 reset：先握手取游标，再取 desired state，随后补拉握手之后的事件。重复通知幂等处理，定期完整核对小型 desired state。参考 Inwit 的[游标服务](../../../../inwit/apps/server/src/sync/sync.service.ts)，上述提交顺序保证是 Hub 的补充设计。

## 4. 鉴权与原生客户端

沿用 `authenticate → requireUser → getOwnedX` 结构。HTTP 错误为 `{error:{code,message,details?}}`，request ID 通过响应头关联日志；Swift CLI 再包装为既定 `{ok,data,error,requestId}`。首版服务端初始化命令创建个人账户，公开注册默认关闭。

Swift App 密码登录获得短期 Bearer 会话，随后为本机创建设备 PAT，明文只在签发时返回一次并写 Keychain；以后 GUI/CLI/helper 使用 PAT。新 Mac 单独签发，设备撤销同时撤销其 PAT；云端 Agent 使用单独 PAT。设备 ID 是元数据，不是认证凭据。首版只保存 token hash/preview 和属主/设备关联，不提供“重新显示原令牌”，遗失后重签。

这是对 Inwit 的有意裁剪：Inwit 当前 PAT 同时保存 hash 和加密明文，支持 reveal；其移动端会按名称查找并复用 PAT。Hub 多 Mac 应按设备身份签发，不能把同名 token 当成同一台机器，也无需引入其 LLM 加密密钥来保留可恢复 PAT。[认证入口](../../../../inwit/apps/server/src/auth/authenticate.ts)、[PAT 实现](../../../../inwit/apps/server/src/auth/access-tokens.ts)、[密码实现](../../../../inwit/apps/server/src/auth/password.ts)

沿用现有 OIDC provider 的方案可后续接入，但使用独立 client/audience 和本产品账户映射；当前不依赖 OAuth device flow，也不共用 Inwit cookie/签名密钥。原生端不需要复制 Web cookie 自动刷新流程。

## 5. 私有 S3 与现有存储基建

采用 Inwit 的 AWS SDK v3 包和可配置 S3 endpoint/region/bucket/path-style。可使用相同 S3-compatible 服务，创建独立私有 bucket（建议 `agent-hub`）及权限限定的服务端凭据；不使用 Inwit bucket 或把其 `.env` 复制过来。

服务端通过部署环境注入 access key/secret，云环境具备 role 时也可使用默认凭据链；客户端只得到限定对象的短期签名 URL。原方案“仅 IAM role/短期凭据”的措辞调整为兼容现有自托管服务。对外签名 endpoint 必须能被 Mac 访问，不能签发仅 Docker 内网可达的地址。

配置建议保留 Inwit 风格 `ATTACHMENT_S3_*` 名称以减少运维差异，但不存在允许公开桶的产品开关。Inwit `ATTACHMENT_S3_IS_PUBLIC` 的可选行为不迁入。Hub 建议 GET 5 分钟、PUT 15 分钟；Inwit 源码默认 GET 1 小时，不能把原值当 Hub 已选策略。[存储客户端](../../../../inwit/apps/server/src/storage/client.ts)、[配置 schema](../../../../inwit/apps/server/src/config.ts)

保留主方案 staging → 校验固定字节 → 正式不可变对象 → revision 的发布协议。S3-compatible 不保证具有 AWS 全部功能：VersionId、checksum header、multipart 和生命周期需针对实际服务验收；不支持 VersionId 时由 worker 对已校验暂存字节写入唯一正式 key。DB 存 object key、摘要和必要 VersionId，不保存 presigned URL。PG 与 S3 不是分布式事务，用状态和可重入清理恢复。

## 6. 生产部署与运维

参考 Inwit 的 Compose 结构，`agent-hub-migrate`、`agent-hub-server`、`agent-hub-worker` 使用同一 GHCR 镜像与同一固定 SHA/digest，分别启动 `dist/db/migrate.js`、`dist/index.js`、`dist/worker.js`。迁移成功才启动新 API/worker；迁移任务由一个发布执行者运行，不在每个进程内竞争执行。发布前停止旧 worker，数据库改动使用向后兼容的 expand/contract 方式。

复用现有应用机/入口反代/外部 PG/S3 的运维布局；为本项目分配独立域名和未占用端口，具体值实施时确定。Compose 首版不额外部署 PG、S3、Redis、Qdrant 或 Meilisearch。API 镜像不打包 Inwit 的 SPA、移动编辑器、OCR、fontconfig 与 Agent/LLM 依赖。

GH Actions → Docker Buildx → GHCR；参考当前 `linux/amd64` 目标，应用宿主架构变化时再扩展。Mac 的 arm64 架构不要求 Linux 服务端同时构建 arm64。`stable` 可作发现别名，实际发布记录固定 digest，server/worker/migrate 必须一致。迁移 SQL、DTO dist、compiler dist 都需进入镜像。

增加 typecheck、DTO 构建、单测与 PG 集成检查作为镜像发布前置步骤；Inwit 当前检查的 Docker workflow 主要负责 build/push，不能把新增测试门槛描述成直接继承的已有步骤。Swift 发行是独立 macOS workflow。

`/health` 用于存活，另设 readiness 检查 PG/schema 与必要配置；worker 用心跳与队列积压指标判断健康，不能用 API 200 代替。S3 短暂失败在相关任务中重试并呈现状态，不触发所有 API 无限重启。日志保留 requestId/jobId/revisionId/planId，排除正文与凭据。

备份覆盖 PG 元数据、已发布源包和必要存储配置；编译包可按固定编译器重建，源包不可丢失。回滚镜像不自动回滚数据库；按 migration 兼容性选择恢复。参考：[Compose](../../../../inwit/docker-compose.prod.yml)、[Dockerfile](../../../../inwit/apps/server/Dockerfile)、[镜像 workflow](../../../../inwit/.github/workflows/docker-build.yml)、[迁移实现](../../../../inwit/apps/server/src/db/migrator.ts)。

## 7. 测试与复用边界

沿用 Vitest + Fastify 测试注入 + PG 隔离 schema 的思路。纯函数/编译器测试不加载数据库 globalSetup；集成测试连接显式配置的专用测试 PG，CI 缺数据库视为失败，不能“跳过 DB 测试但整体绿灯”。Inwit 默认 server Vitest setup 会创建 schema 并执行迁移，因此本轮没有运行其测试。[测试配置](../../../../inwit/apps/server/vitest.config.ts)、[global setup](../../../../inwit/apps/server/src/testkit/global-setup.ts)

优先覆盖：事务入队、并发领取/租约失效、同 revision 重编译、游标提交顺序、资源属主校验、撤销设备 PAT、S3 兼容服务、迁移失败阻止启动、Swift/TS 契约一致性。完整条目合入 [验收计划](../plans/acceptance.md)。

采用的是 Inwit 的工程结构和运维模式，不把 Agent Hub 作为 Inwit 模块，也不建立运行时依赖；不迁移学习数据库、模型密钥、检索索引或 Tauri 壳。未来若多个项目确需共享基础包，再按稳定接口抽取；首版避免为了复用提前建设通用平台。
