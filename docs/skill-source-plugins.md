# 外部技能源插件与仅元数据同步技术方案

> 状态：v1 已完成编码与自动化验证（契约、服务端迁移与守卫、Core 插件运行时与本地受管安装、CLI 与 macOS GUI 均已合入 `main`）；真实多台物理 Mac 联调、Finder 交互验收与签名发行待实机验收。既有基线见 [技术方案](architecture.md) 和 [产品主线](product-core-workflow.md)。

## 1. 范围与已确认决策（v1）

本版交付完整闭环，覆盖开源 `agent-hub` 侧的通用插件基础设施、全栈「仅元数据同步（`externalReference`）」机制，以及客户端预览、安装、更新与 CLI 能力。开源仓库保持**零厂商硬编码**，任何企业/第三方适配器均以独立私有仓库或本地插件目录方式接入。

已确认的 3 项核心决策：

1. **插件安装来源（A1）**：
   - 支持 **通用 Git URL**（SSH / HTTPS，支持仓库子目录定位，底层调用本机 `git` 复用用户已有 SSH 密钥与内网凭据）
   - 支持 **HTTPS 归档包 / 清单 URL**（`.tar.gz` / `.tgz` / `.zip` 或含 `downloadUrl` + `sha256` 的 `provider.json`）
   - 支持 **本机目录选择**（通过系统目录选择器复制到托管目录，或显式勾选本地开发链接）
2. **交付范围（A2 — 全栈闭环）**：
   - 客户端（`AgentHubCore` + `apps/macos` + `AgentHubCLI`）：插件安装/审查/配置/更新/卸载、外部广场搜索/筛选/预览、本机受管落盘与更新
   - 服务端（`@agent-hub/dto` + `apps/server` + `AgentHubContract`）：`Asset` 支持 `storageMode = 'externalReference'` 仅元数据同步（零正文、零 S3、零服务端编译），实现多台 Mac 间的引用同步
   - 本版不含服务端跨机插件安装 URL 同步表（`user_plugin_refs` 留待后续版本）
3. **仅元数据脱敏边界（A3 — 严格最小化）**：
   - 仅同步 `slug`、`title`、`tags`、`pluginId`、`externalId`、`externalName`、`upstreamVersion` 与单向 `expectedDigest`（SHA-256 指纹）
   - `description` 默认置空不上传（允许用户在创建/编辑引用时手动填写非敏感备注，不自动拷贝上游描述正文）

### 1.1 非目标与红线

- 不放宽 `packages/compiler/src/gate.ts` 的原生能力门禁：外部插件仅支持原生 **Skill**，不通过插件安装 Command、Prompt 或 Rule。
- 不支持 `.dylib` / 动态库插件。
- 插件子进程绝不直接读写 `~/.claude/skills`、`~/.agents/skills` 等 Agent 目录；所有落盘与文件保全统一由 `AgentHubCore` + `FileBackend` 执行。
- 服务端绝不接收企业内网凭据，也绝不代调外部/企业内网接口。

---

## 2. 总体架构

```mermaid
flowchart TB
    subgraph Client["客户端（Swift 6，GUI 与 CLI 共用 AgentHubCore）"]
        MAC["apps/macos\nAgentHubUI（状态机） + AgentHubAppUI（SwiftUI）"]
        CLI["swift/AgentHubCLI\nplugins / sources 子命令"]
        subgraph Core["swift/AgentHubCore"]
            PI["PluginInstaller\nGit URL / HTTPS / 本机目录 + Trust Gate"]
            PR["PluginRegistryStore + Keychain\n托管目录 0700 / registry.json 0600"]
            ER["ExecPluginRunner + StableBinaryResolver\nstdin/stdout JSON · 超时 · 受控环境"]
            SP["SkillPackage 校验\n根 SKILL.md · 无软链 · UTF-8 · 限额"]
            LI["LocalExternalSkillInstaller\n复用 ManagedInstallationAuthorization"]
        end
        FB["swift/FileBackend\nAnchoredRoot · 跨进程 OS 锁 · 原子目录切换"]
    end

    subgraph Plugin["用户本机插件（独立私仓或本地目录）"]
        MF["provider.json"]
        EX["adapter 可执行文件"]
    end

    subgraph Server["服务端（Node 22 + Fastify + PostgreSQL）"]
        API["Assets API\nstorageMode = hosted | externalReference"]
        GUARD["硬拦截守卫\nexternalReference 禁止 revision / upload / plan"]
        SYNC["/api/v1/sync 变更游标"]
    end

    MAC --> Core
    CLI --> Core
    PI --> PR
    ER -->|stdin JSON + 临时 stagingDir| EX
    ER -.读取清单.-> MF
    EX -->|写入临时 stagingDir| SP
    SP --> LI
    LI --> FB
    MAC -->|仅非敏感元数据| API
    API --> GUARD
    API --> SYNC
```

---

## 3. 契约与数据库设计（全栈 `externalReference`）

遵循 `AGENTS.md` 的三处同步要求：`packages/dto`、`tests/fixtures/contract`、`swift/AgentHubContract`。

### 3.1 `@agent-hub/dto` 变更

1. `packages/dto/src/enums.ts`：
   ```ts
   export const ASSET_STORAGE_MODES = ['hosted', 'externalReference'] as const;
   export type AssetStorageMode = (typeof ASSET_STORAGE_MODES)[number];
   export const assetStorageModeSchema = z.enum(ASSET_STORAGE_MODES);
   export const assetStorageModeResponseSchema = preservedStringSchema(ASSET_STORAGE_MODES);
   ```
2. `packages/dto/src/resources.ts`：
   ```ts
   const pluginIdSchema = z.string().regex(/^[a-z0-9]+(?:-[a-z0-9]+)*$/).max(100);

   export const externalReferenceSchema = z.object({
     pluginId: pluginIdSchema,
     externalId: z.string().min(1).max(256),
     externalName: z.string().min(1).max(256),
     upstreamVersion: z.string().min(1).max(128).nullable(),
     expectedDigest: sha256HexSchema.nullable(),
     locatorHints: z.record(z.string().min(1).max(64), z.string().max(256)),
   });
   export type ExternalReference = z.infer<typeof externalReferenceSchema>;

   export const externalReferenceRequestSchema = externalReferenceSchema.strict();
   ```
3. `assetSchema` 增量扩展（并加 `superRefine` 校验）：
   - 新增 `storageMode: assetStorageModeResponseSchema`（响应中始终显式返回 `'hosted'` 或 `'externalReference'`）
   - 新增 `externalReference: externalReferenceSchema.nullable()`
   - 不变量校验：
     - `storageMode === 'hosted'` 时，`externalReference` 必须为 `null`
     - `storageMode === 'externalReference'` 时，`externalReference` 必须非 `null`，`kind` 必须为 `'skill'`，`headRevisionId` 必须为 `null`
4. `packages/dto/src/index.ts`：导出 `ASSET_STORAGE_MODES`、`AssetStorageMode`、`assetStorageModeSchema`、`assetStorageModeResponseSchema`、`externalReferenceSchema`、`externalReferenceRequestSchema`、`ExternalReference`。

### 3.2 共享契约夹具与 `swift/AgentHubContract`

1. 更新既有夹具 [asset.json](../tests/fixtures/contract/asset.json) 及 [asset-page.json](../tests/fixtures/contract/asset-page.json) 补齐 `"storageMode": "hosted", "externalReference": null`。
2. 新增契约夹具：
   - `tests/fixtures/contract/asset-external-reference.json`（`expect: "accept"`）
   - `tests/fixtures/contract/asset-external-reference-with-head.json`（`expect: "reject"`）
   - `tests/fixtures/contract/asset-external-reference-non-skill.json`（`expect: "reject"`）
   - `tests/fixtures/contract/asset-hosted-with-external-ref.json`（`expect: "reject"`）
3. `swift/AgentHubContract`：
   - `Enums.swift` 新增 `public enum AssetStorageMode: String, Codable, Equatable, Sendable { case hosted, externalReference }`
   - `Resources.swift` 新增 `public struct ExternalReference: Equatable, Sendable, Codable`；在 `Asset` 中新增 `public let storageMode: PreservedValue<AssetStorageMode>` 与 `public let externalReference: ExternalReference?` 并在 `init(from:)` 中执行相同不变量校验（向后兼容旧服务端：若字段缺失时视为 `.hosted` / `nil`，字段存在时严格校验类型与不变量）。
   - 同步补充 `packages/dto/src/contract.test.ts` 与 `swift/AgentHubContract/Tests/AgentHubContractTests/FixtureTests.swift`。

### 3.3 数据库 Schema 与迁移（`apps/server`）

修改 `apps/server/src/db/schema.ts` 的 `assets` 表，并通过 `pnpm --filter @agent-hub/server migrate:generate` 生成提交至 `apps/server/drizzle/` 的 SQL 迁移：

```sql
ALTER TABLE "assets"
  ADD COLUMN "storage_mode" text NOT NULL DEFAULT 'hosted',
  ADD COLUMN "external_reference" jsonb;

ALTER TABLE "assets"
  ADD CONSTRAINT "assets_storage_mode_check"
    CHECK ("storage_mode" IN ('hosted', 'externalReference')),
  ADD CONSTRAINT "assets_external_reference_consistency_check"
    CHECK (
      ("storage_mode" = 'hosted' AND "external_reference" IS NULL)
      OR (
        "storage_mode" = 'externalReference'
        AND "external_reference" IS NOT NULL
        AND "kind" = 'skill'
        AND "head_revision_id" IS NULL
      )
    );

CREATE INDEX "assets_user_storage_mode_idx" ON "assets" ("user_id", "storage_mode");
```

### 3.4 服务端 API 变更与合规硬拦截

| 文件 | 变更内容 |
| --- | --- |
| `apps/server/src/http/schemas.ts` | `createAssetRequestSchema` 增加可选 `storageMode`（默认 `'hosted'`）与 `externalReference`（受严格一致性校验，`locatorHints` 最多 16 个键）；`updateAssetRequestSchema` 允许更新 `externalReference` 的 `upstreamVersion` / `expectedDigest` / `locatorHints` / `externalName`，但**禁止修改 `storageMode`** 及已创建资产的 `pluginId`/`externalId` |
| `apps/server/src/assets/asset.service.ts` | `createAsset` 在事务内写库并调用 `appendSync(tx, userId, { resource: 'asset', resourceId: row.id, revisionId: null, op: 'upsert' })`，确保多台 Mac 经 `/api/v1/sync` 即时感知新引用；`toAsset()` 透出 `storageMode` 与 `externalReference`；`listAssets` 可选增加 `storageMode` 筛选参数 |
| `apps/server/src/revisions/revision.service.ts` | `createRevision` 与 `commitRevision` 检查 `locked.storageMode === 'externalReference'`，直接返回 `400 EXTERNAL_REFERENCE_NO_CONTENT` |
| `apps/server/src/uploads/upload.service.ts` | `createUpload` 检查 `asset.storageMode === 'externalReference'`，直接返回 `400 EXTERNAL_REFERENCE_NO_CONTENT`，杜绝签发 S3 预签名 URL |
| `apps/server/src/deploy/deploy.service.ts` | 创建 binding / compile / deployment plan 前检查目标资产 `storageMode === 'externalReference'`，返回 `400 EXTERNAL_REFERENCE_LOCAL_INSTALL_ONLY`，防止任何服务端编译任务或下发计划 |

---

## 4. 插件清单与运行协议（`AgentHubCore`）

### 4.1 `provider.json` Schema

位于插件根目录，UTF-8 JSON，最大 256 KiB：

```json
{
  "schemaVersion": 1,
  "id": "example-skills",
  "displayName": "示例技能广场",
  "version": "1.0.0",
  "description": "从外部平台搜索、预览与获取 Skill",
  "icon": "shippingbox",
  "executable": "./adapter.mjs",
  "runtime": {
    "kind": "node",
    "minVersion": "18.0.0"
  },
  "capabilities": ["healthcheck", "search", "fetch"],
  "contentPolicy": "metadataOnly",
  "metadataSyncPolicy": {
    "allowTitle": true,
    "allowTags": true,
    "allowDescription": false,
    "allowDigest": true
  },
  "configSchema": [
    {
      "key": "cliPath",
      "label": "CLI 路径",
      "type": "binaryPath",
      "binaryName": "example-cli",
      "required": true,
      "help": "选择或自动探测稳定的可执行文件路径"
    },
    {
      "key": "env",
      "label": "环境",
      "type": "enum",
      "options": ["prod", "test", "dev"],
      "default": "prod"
    },
    {
      "key": "token",
      "label": "访问令牌（可选）",
      "type": "secret",
      "required": false
    }
  ],
  "filters": [
    { "key": "tag", "label": "标签", "type": "text" },
    { "key": "verified", "label": "仅已认证", "type": "boolean", "default": false }
  ]
}
```

校验规则（`PluginManifestValidator`）：
- `schemaVersion == 1`
- `id` 匹配 `^[a-z0-9]+(?:-[a-z0-9]+)*$`，长度 `1...100`
- `executable` 必须为合法相对路径（拒绝 `/` 开头、`..`、NUL、反斜杠），解析后必须位于插件根目录内且不是符号链接
- `capabilities` 至少包含 `search` 与 `fetch`；可选 `healthcheck`、`checkUpdates`
- `contentPolicy` 仅接受 `"metadataOnly"` | `"hostedAllowed"`
- `metadataSyncPolicy.allowDescription` 在 `contentPolicy == "metadataOnly"` 时强制生效为 `false`（即便清单写成 `true`，客户端也以严格最小化原则默认不自动上传描述）
- `configSchema` 字段 `type` 枚举：`string` | `boolean` | `enum` | `filePath` | `binaryPath` | `secret`
- `filters` 字段 `type` 枚举：`text` | `boolean` | `enum`

### 4.2 stdio JSON 协议（v1）

- **调用方式**：单次请求启动一次无状态子进程；`AgentHubCore` 向 `stdin` 写入完整 UTF-8 JSON 并关闭 `stdin`，读取 `stdout` 单条 JSON 对象。
- **信封格式**：
  - 请求：
    ```json
    {
      "protocolVersion": 1,
      "action": "search",
      "payload": { ... },
      "config": { "cliPath": "/Users/.../bin/xxx", "env": "prod" },
      "secrets": { "token": "..." }
    }
    ```
  - 成功响应：`{ "ok": true, "data": { ... } }`
  - 失败响应：`{ "ok": false, "error": { "code": "AUTH_REQUIRED", "message": "...", "retryable": false } }`

#### 各动作 Payload 契约

1. **`healthcheck`**（超时 10s）
   - `payload`: `{}`
   - `data`: `{ "status": "ok" | "auth_required" | "missing_binary" | "error", "message": "string", "cliVersion": "string?" }`
2. **`search`**（超时 20s）
   - `payload`: `{ "query": "string", "filters": { "<key>": "string | boolean" }, "page": 1, "pageSize": 20 }`
   - `data`:
     ```json
     {
       "page": 1,
       "pageSize": 20,
       "total": 42,
       "hasMore": true,
       "items": [
         {
           "externalId": "1001",
           "slug": "docker-helper",
           "name": "docker-helper",
           "title": "Docker 排查助手",
           "description": "本机预览展示，metadataOnly 模式下不上传云端",
           "author": "team-a",
           "visibility": "internal",
           "verified": true,
           "tags": ["docker"],
           "updatedAt": "2026-11-20T10:00:00Z",
           "version": "1.2.0",
           "locatorHints": { "spaceId": "12" }
         }
       ]
     }
     ```
3. **`fetch`**（超时 90s）
   - `payload`: `{ "externalId": "1001", "name": "docker-helper", "version": "1.2.0?", "locatorHints": {}, "stagingDir": "/var/folders/.../agent-hub-plugin-stage-<uuid>" }`
   - `data`:
     ```json
     {
       "skillDir": "/var/folders/.../agent-hub-plugin-stage-<uuid>/docker-helper",
       "externalId": "1001",
       "externalName": "docker-helper",
       "slug": "docker-helper",
       "title": "Docker 排查助手",
       "upstreamVersion": "1.2.0",
       "locatorHints": { "spaceId": "12" }
     }
     ```
4. **`checkUpdates`**（可选，超时 30s）
   - `payload`: `{ "items": [{ "externalId": "1001", "externalName": "docker-helper", "upstreamVersion": "1.2.0?", "locatorHints": {} }] }`
   - `data`: `{ "updates": [{ "externalId": "1001", "latestVersion": "1.3.0?", "hasUpdate": true }] }`

### 4.3 `ExecPluginRunner` 与 `StableBinaryResolver`（macOS 工程关键点）

1. **受控环境变量**：
   - 不启动交互式 shell（禁 `zsh -l -c`）。
   - 基础 `PATH` 仅包含 `/usr/bin:/bin:/usr/sbin:/sbin` + 已解析的稳定运行目录（如用户配置或探测到的 `nodePath`、`cliPath` 所在目录的去重列表）。
   - 继承必要的 `HOME`、`USER`、`LANG=en_US.UTF-8`、`TMPDIR`（以及代理环境变量 `HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY` 如本机存在），避免误继承不可控变量。
2. **稳定路径解析器（`StableBinaryResolver`）**：
   - 针对 macOS Finder 启动无 shell `PATH`、以及 `fnm` 等版本管理器在终端里暴露临时会话路径（如 `fnm_multishells/<pid>_<ts>/bin/...`，重启或换会话即失效）的问题：
   - 只读探测顺序（按稳定性排序）：
     1. `~/.local/share/fnm/aliases/default/bin/<name>`
     2. `~/.nvm/current/bin/<name>` 及 `~/.nvm/versions/node/<latest>/bin/<name>`
     3. `~/.volta/bin/<name>`
     4. `~/.asdf/shims/<name>` / `~/.local/share/mise/shims/<name>`
     5. `/opt/homebrew/bin/<name>`
     6. `/usr/local/bin/<name>`
     7. `~/.local/bin/<name>`
   - 当用户通过路径选择或输入提供 `fnm_multishells/` 路径时，UI 与 CLI 主动提示警告，并提供一键替换为稳定 alias 路径（或自动回查真实稳定目录）。
   - 当 `provider.json` 声明 `"runtime": { "kind": "node" }` 时，运行器同样通过 `StableBinaryResolver` 定位 `node`（或使用配置中的 `nodePath`），直接以 `[nodePath, executablePath]` 启动，不依赖 `#!/usr/bin/env node` 在 Finder 空 `PATH` 下碰运气。
3. **凭据与日志安全**：
   - `secrets` 只经 `stdin` 传给插件，不写命令行参数、不写磁盘。
   - 错误消息与 `stderr` 截断前执行凭据值脱敏替换（替换所有非空 `secrets` 值为 `[REDACTED]`）。
4. **资源与取消边界**：
   - `stdout` 硬上限 4 MiB，`stderr` 硬上限 256 KiB；超限立即终止进程并返回 `PLUGIN_OUTPUT_TOO_LARGE`。
   - Swift `Task` 取消或超时时发送 `SIGTERM`，宽限 2 秒未退出发送 `SIGKILL`，并清理临时 `stagingDir`。

---

## 5. 插件安装器与生命周期设计（`PluginInstaller`）

### 5.1 支持的来源解析（`PluginSourceSpec`）

| 来源类型 | 支持输入形式 | 拉取机制 |
| --- | --- | --- |
| **通用 Git URL** | `ssh://git@host/group/repo.git#path=sub/dir&ref=main`<br>`git@host:group/repo.git#path=sub/dir`<br>`https://host/group/repo.git#path=sub/dir`<br>`https://github.com/org/repo/tree/<ref>/<subdir>`<br>`https://host/group/repo/-/tree/<ref>/<subdir>`（GitLab 风格） | 调用本机 `/usr/bin/git`（`GIT_TERMINAL_PROMPT=0`）在临时目录执行浅克隆 + sparse-checkout；强制参数前加 `--` 防注入；仅允许 `https://`、`ssh://`、`git@host:path`（拒绝 `ext::` / `file://`）；记录 `resolvedRevision`（Git commit SHA）并剥离 `.git` 目录后校验文件树 |
| **HTTPS 归档 / 清单** | `https://.../plugin.tar.gz`（`.tgz`/`.zip`）<br>`https://.../provider.json`（含 `downloadUrl` + `sha256`） | 使用 `NetworkSessionFactory` ephemeral `URLSession` 下载；有 `sha256` 时强制核验；安全解包（拒绝绝对路径、`..`、符号链接、超限） |
| **本机目录** | 系统目录选择器选取的本地文件夹 | 默认**复制到托管目录**（脱敏拷贝，跳过 `.git` / `.DS_Store` / `node_modules` 中的危险软链，保留可执行位）；或用户显式勾选**开发模式链接**（记录原路径，仅本机有效） |

> 针对 GitHub 私有仓库 HTTPS 链接：若用户本机钥匙串存在 `GitHubTokenStore` 令牌，且通过 GitHub Tree API 拉取（复用现有逻辑）或 HTTPS 拉取失败时，可复用已有 GitHub 令牌（仅限 `github.com` 主机，绝不向第三方主机透传 GitHub Token）。

### 5.2 两阶段安装（Prepare → Trust Gate → Commit）

1. **`prepareInstall(source:)`**：
   - 拉取到临时隔离目录，严格校验目录结构与限额（≤ 500 文件，单文件 ≤ 2 MiB，总计 ≤ 20 MiB，无符号链接逃逸），解析并校验 `provider.json`。
   - 计算整个插件目录的确定性 `packageDigest`（SHA-256）。
   - 返回 `PreparedPluginInstall`（包含 `manifest`、来源规范、`resolvedRevision`（Git commit SHA）、`packageDigest`、是否覆盖已有插件、权限/可执行入口变更摘要）。
   - **此时未写入托管目录，也未执行插件代码。**
2. **Trust Gate（用户显式审查）**：
   - 展示完整来源、插件 `id`/`version`、可执行入口、能力集、`contentPolicy`、声明的配置项与安全提示。
   - 用户取消时立即清理临时目录，零副作用。
3. **`commitInstall(prepared:mode:)`**：
   - 获取 `Plugins/` 目录跨进程文件锁。
   - 通过原子暂存切换写入 `~/Library/Application Support/AgentHub/Plugins/<plugin-id>/`（目录 `0700`），更新 `registry.json`（`0600`）。
   - 自动对 `configSchema` 中的 `binaryPath` 字段执行一次只读 `StableBinaryResolver` 探测，给出初始建议值（仍由用户在配置页确认）。

### 5.3 更新与卸载

- **更新（`checkPluginUpdate` / `applyPluginUpdate`）**：
  - URL / Git 来源插件记录原始 `sourceSpec`、`resolvedRevision`（Git commit SHA）与 `packageDigest`。
  - 点击「检查更新」重新走 `prepareInstall` 对比 `packageDigest`；若有变更则展示差异，若 `executable` 变更或 `contentPolicy` 放宽则强制走 Trust Gate 二次确认。
- **卸载（`removePlugin`）**：
  - 删除托管目录 `<plugin-id>/`、从 `registry.json` 移除条目、删除 Keychain 中该插件的全部 `secret`。
  - **不删除**已安装到 Agent 目录的本机 Skill 文件，也**不自动删除**服务端已同步的 `externalReference` 资产（在「已安装」与「资产库」中会优雅降级显示「对应插件未安装」）。

---

## 6. 本机受管安装与台账演进（`AgentHubCore`）

### 6.1 共用底层安全落盘原语

从 [ManagedAssetInstaller.swift](../swift/AgentHubCore/Sources/AgentHubCore/ManagedAssetInstaller.swift) 抽离共享的内部引擎 `ManagedDirectoryCommitEngine`，供两条路径共同调用：

- **路径 1（既有）**：`ManagedAssetInstaller.apply(ManagedInstallationRequest)` — 校验服务端 `DeploymentPlan` + `ValidatedArtifactPayload` → 调用 `ManagedDirectoryCommitEngine`。
- **路径 2（新增）**：`LocalExternalSkillInstaller.apply(LocalExternalSkillInstallRequest)` — 校验插件 `fetch` 产物经过 `SkillPackage.readLocalDirectory` 生成的 `SkillPackageDraft` + 本机 `ManagedInstallationAuthorization` → 调用同一套 `ManagedDirectoryCommitEngine`。

两条路径把 Skill 正文写入同一中央库 `~/.agent-hub/skills/<稳定资产键>/`。键是来源身份加版本通道的摘要，不是文件内容摘要，所以同一次更新不改变目录名。Hub 材料含服务、账户和资产；外部材料含 plugin 与 externalId。跟随最新和固定版本是不同的键，同一可更新组只有一份实体。Agent 全局和项目入口（`.claude/skills/<slug>`、`.agents/skills/<slug>`，以及 Antigravity 的 `skills.json`）只放指向该实体的目录软链。`~/.agent-hub/skills/<account>/<slug>` 与 `~/.agent-hub/external/<plugin>/<slug>` 也是指向同一实体的兼容链接，不再另存一份正文。服务端计划不携带任意绝对路径或 shell。

两条路径享有完全一致的安全保证：
- 入口路径只来自 `ManagedInstallationAuthorization` 的本机映射，绝不接受任意绝对路径。
- OS 跨进程文件锁 + `AnchoredRoot` 锚定校验。暂存、原子目录替换和软链替换都走这套后端，不用裸递归删除绕过它。
- 首次安装和后台更新拒绝覆盖同名无归属目录（`unownedTarget`），也不跟随用户已有软链去写外部目标。
- 默认迁移只把台账已归属、且身份与摘要仍一致的旧真实目录移入中央库，再把该目标换成软链。多个旧副本按来源和通道分组，选用仍完整且更新时间最新的一条，时间相同则取字典序最小的记录 id，并记下 `migrationSourceID`。
- 用户在这次安装中明确选择覆盖时，CLI 的 `sources install --replace-selected` 和应用安装表单的「覆盖选定目录中已有的 Skill」只替换各选定位置上的同名真实目录。已修改或没有旧台账也可以替换成中央实体软链，正文用本次已校验的包。软链不跟随、不删除其目标，其他 Skill 不动。自动更新不带这个选择。
- 更新前核对中央实体的 `filesystemIdentity` + `fileHashes` + `fileIdentities`，遇本机手工修改立即停止（`modifiedTarget`）并保留恢复资料。固定版本与自动更新不能共用一个实体（`versionConflict`），不能为了跟随最新去改写已固定的目录。
- 中断后按 `pending` 日志恢复。中央替换完成后，既有软链不用重建就能读到新字节。
- 卸载一个 Agent 只移除该受管入口。其他入口或检出仍引用时保留实体；最后一个引用移除后，实体改名留在中央库内，不删到库外。

### 6.2 `ManagedInstallationRecord` 兼容演进

在 [ManagedInstallationTypes.swift](../swift/AgentHubCore/Sources/AgentHubCore/ManagedInstallationTypes.swift) 与 [ManagedInstallationStore.swift](../swift/AgentHubCore/Sources/AgentHubCore/ManagedInstallationStore.swift) 中平滑扩展：

```swift
public enum ManagedInstallationOrigin: Codable, Equatable, Sendable {
    case hubRevision(
        assetID: String,
        revisionID: String,
        bindingID: String?,
        planID: String,
        operationID: String,
        attemptID: String,
        ownerSetDigest: String,
        targetGroupID: String
    )
    case externalPlugin(
        pluginID: String,
        externalID: String,
        externalName: String,
        hubAssetID: String?,
        upstreamVersion: String?,
        contentDigest: String
    )
}
```

- `ManagedRecordBody` 读取 `schemaVersion` 1、2 和 3，保存时写 3。旧记录在补上中央字段之前仍然有效。schema 3 增加可选的 `centralEntityKey`、`centralEntityURL`、`entryIdentity`、`linkTarget`、`contentChannel` 和 `migrationSourceID`。`entityURL` 仍是 Agent 入口，不是中央实体。
- 外部插件安装的记录同样支持状态核验（`intact` / `modified` / `missing` / `unreadable`）、更新与安全卸载（卸载前核对中央实体和入口软链未被外部修改，只移除受管入口并清理 Antigravity `skills.json` 受管条目，不删未纳管内容）。
- **本机身份解耦**：未登录 Hub 账号时，纯本机外部插件安装使用专用本地身份 `ManagedInstallationIdentity.localOnly`（或登录态下的 `(serviceURL, accountID, deviceID)`），确保离线/未登录也能查看与管理已安装的外部 Skill。

### 6.3 外部 Skill 包校验与 `slug` 规范处理

外部平台上的 Skill 可能存在与 `agent-hub` 严格规范不完全一致的情况，统一规则如下：
1. **安全检查不可妥协**：无根 `SKILL.md`、符号链接、`..` 路径逃逸、非 UTF-8 二进制、超过文件数/体积上限 → 直接拒绝安装并在预览区列出精确错误。
2. **元数据/换行提示**：
   - 若 `SKILL.md` frontmatter 的 `name` 不符合 `^[a-z0-9]+(?:-[a-z0-9]+)*$` 或存在 CR（`\r\n`），在预览区清晰显示诊断信息。
   - **绝不静默篡改源文件内容**。若 `name` 为合法 slug 但与目录名不同，以合法 slug 校验并清晰告知最终安装目录名；若完全不合法则阻止安装并给出可读原因。

---

## 7. 多台 Mac 同步闭环与状态流转

1. **Mac A（工作机 1）安装外部 Skill**：
   - 在侧边栏「外部广场 → `<插件名>`」搜索并选中某 Skill → 触发本机插件 `fetch` → 预览区展示文件树与 `SKILL.md`。
   - 点击「安装到此 Mac…」→ 弹出安装弹窗：选择 Agent（Claude / Codex / Grok / Antigravity）、范围（全局 / 项目）、以及勾选 **「同步引用元数据到云端（不上传内容）」**（默认勾选，当已登录 Hub 时可用；附可选「非敏感备注」输入框，默认留空不填上游描述）。
   - 确认后：
     1. 先通过 `LocalExternalSkillInstaller` 完成真实落盘并写入本机安装台账；
     2. 落盘成功后（仅当用户勾选同步元数据且已登录），检查服务端是否已有同 `(pluginId, externalId)` 或同 `slug` 的 `externalReference` 资产：无则调用 `POST /api/v1/assets` 创建 `storageMode: "externalReference"` 资产（**不含任何文件内容与上游描述**），有则 `PATCH` 更新 `upstreamVersion` 与 `expectedDigest`。
     3. 若云端元数据写入失败（如临时断网），本机安装仍明确显示「已安装到此 Mac，云端元数据待同步」并提供重试，绝不谎报云端已同步。
2. **Mac B（工作机 2，已装同款插件）**：
   - 登录同一账号后经 `/api/v1/sync` 拉取到这条 `externalReference` 资产。
   - 在「资产库 → Skill」中显示「外部引用 · `<插件名>`」徽标，标注「内容由本机插件拉取，未托管在云端」。
   - 点击「预览」或「安装到此 Mac…」→ Mac B 调用**本机**对应插件 `fetch(externalId, locatorHints)` → 经 `SkillPackage` 校验，若服务端记录了 `expectedDigest` 且与本机拉取摘要一致显示「与上次同步指纹一致」，若不同提示「上游已有新版本，当前将安装最新版」→ 本机安全落盘并更新本地台账。
3. **Mac C（家用个人 Mac，未装该插件）**：
   - 在「资产库 → Skill」中看到非敏感引用占位（`slug`、`title`、`tags`、`pluginId`），无任何敏感正文或描述；详情区提示「此 Skill 来自外部插件 `<pluginId>`，当前电脑未安装该插件，请在设置 → 插件中安装后预览或安装」。
4. **上游更新检查**：
   - 应用运行期间，已开启自动更新的外部 Skill 按设置的间隔检查来源版本。版本信息不全时比对下载包指纹。应用启动后的首轮、其后每小时和手动检查也核对包内容，以识别沿用同一版本号的重新发布。
   - 在「已安装」视图中，对来源于启用中插件的 Skill 提供「检查更新」与「更新」（复用 `checkUpdates` 或 `fetch` 比对 `contentDigest`）；更新成功后同步刷新本机台账与云端 `externalReference.upstreamVersion` / `expectedDigest`。

---

## 8. 模块与文件改动清单

### 8.1 TypeScript 共享包与服务端
- `packages/dto/src/enums.ts`、`resources.ts`、`index.ts`、`contract.test.ts`
- `tests/fixtures/contract/asset.json`、`asset-page.json` + 4 个 `asset-external-reference*.json` 新夹具
- `apps/server/src/db/schema.ts` + `apps/server/drizzle/0004_external_reference.sql`（由 `migrate:generate` 生成）
- `apps/server/src/http/schemas.ts`
- `apps/server/src/assets/asset.service.ts`（+ 单测 / 集成测试）
- `apps/server/src/revisions/revision.service.ts`、`apps/server/src/uploads/upload.service.ts`、`apps/server/src/deploy/deploy.service.ts`（硬拦截守卫 + 集成测试）

### 8.2 Swift 契约、核心与 CLI
- `swift/AgentHubContract/Sources/AgentHubContract/Enums.swift`、`Resources.swift` + `FixtureTests.swift`
- `swift/AgentHubCore/Sources/AgentHubCore/Plugins/`（新子目录）：
  - `PluginManifest.swift`（清单模型与校验）
  - `PluginSourceSpec.swift`（Git URL / HTTPS / 本机目录解析与安全校验）
  - `StableBinaryResolver.swift`（fnm/nvm/volta/Homebrew 稳定路径探测与临时路径告警）
  - `PluginRegistryStore.swift`（`0700`/`0600` 持久化、跨进程锁、Keychain 密钥读写）
  - `PluginInstaller.swift`（Prepare / Trust Gate / Commit / Update / Remove）
  - `ExecPluginRunner.swift`（受控进程执行、stdin/stdout 协议、脱敏、超时取消）
  - `SkillSourceProvider.swift`（统一 `SkillSourceProvider` 协议与 `ExecSkillSourceProvider` 实现）
- `swift/AgentHubCore/Sources/AgentHubCore/ManagedDirectoryCommitEngine.swift`（从 `ManagedAssetInstaller` 抽离的共用安全写盘原语）
- `swift/AgentHubCore/Sources/AgentHubCore/LocalExternalSkillInstaller.swift`（外部插件 Skill 本地受管安装、更新与安全卸载）
- `swift/AgentHubCore/Sources/AgentHubCore/ManagedInstallationTypes.swift`、`ManagedInstallationStore.swift`（`origin` 与 schemaVersion 2 兼容）
- `swift/AgentHubCore/Sources/AgentHubCore/HubRequests.swift`、`HubAPIClient.swift`（支持创建/更新 `externalReference` 资产）
- `swift/AgentHubCLI/Sources/AgentHubCLICore/`：新增 `plugins`（`install/list/config/check/update/remove`）与 `sources`（`search/preview/install`）子命令

### 8.3 macOS 应用（遵守三层 target 与双构建同步）
- `apps/macos/Sources/AgentHubUI/`：
  - `PluginManagementModel.swift`（插件列表、URL/目录安装流、Trust Gate、配置保存、自检、更新、卸载）
  - `ExternalSourceBrowserModel.swift`（搜索、动态筛选、分页、选中项 `fetch` 预览状态机）
  - `ExternalInstallationCoordinator.swift`（本机落盘 + 可选云端 `externalReference` 元数据同步 + 更新/卸载协调）
  - `Models.swift`、`HubAPI.swift`（接入上述模型）
- `apps/macos/Sources/AgentHubAppUI/`：
  - `Screens/SettingsView.swift` + `Screens/PluginsSettingsView.swift`（新增「插件」设置面板、URL/目录安装弹窗、Trust Gate 确认页、动态表单）
  - `MainView.swift`（已启用插件非空时动态呈现侧边栏「外部来源」分区）
  - `Screens/ExternalSourceView.swift`（列表 + 动态筛选 + 复用 `SkillPackageEditorView` 预览 + 合规徽标 + 安装入口）
  - `Screens/AssetInstallationSheet.swift`（扩展外部插件安装模式与「仅同步元数据」开关及脱敏备注）
  - `Screens/AssetLibraryView.swift`、`Screens/InstalledAssetsView.swift`（`externalReference` 资产展示、本机插件拉取预览/安装、缺失插件提示、统一已安装台账）
- 同步更新 `apps/macos/Package.swift` 与 `apps/macos/AgentHub.xcodeproj/project.pbxproj`。

---

## 9. 实施顺序与验证矩阵

### 实施切片

1. **Slice 1 — 契约与服务端 `externalReference`**：DTO + 共享夹具 + Drizzle 迁移 + 服务端 CRUD/同步与硬拦截 + `AgentHubContract`。
2. **Slice 2 — `AgentHubCore` 插件运行时与安装器**：`PluginManifest`、`PluginSourceSpec`（Git/HTTPS/目录）、`StableBinaryResolver`、`PluginRegistryStore`、`PluginInstaller`、`ExecPluginRunner`、`SkillSourceProvider`。
3. **Slice 3 — 本地受管安装内核与台账**：抽离 `ManagedDirectoryCommitEngine`，实现 `LocalExternalSkillInstaller` 与 `ManagedInstallationRecord.origin`（含迁移、更新、卸载与冲突恢复测试）。
4. **Slice 4 — macOS GUI 与 CLI**：设置页插件管理、Trust Gate、侧边栏动态外部来源、预览/安装/元数据同步闭环、已安装台账展示、CLI `plugins`/`sources` 子命令。
5. **Slice 5 — 独立外部插件端到端联调**：按本协议编写零依赖外部 CLI 插件，验证「通过本地目录 / Git URL 安装 → 环境自检 → 搜索筛选 → 预览 → 本机安全落盘 → 仅元数据同步（服务端零正文/零 S3）→ 另一设备同步拉取」。

### 验证命令（按 `AGENTS.md` 基线执行）

```bash
# 1. DTO、编译器与服务端（无 S3 密钥基线）
pnpm --filter @agent-hub/dto typecheck && pnpm --filter @agent-hub/dto test
pnpm --filter @agent-hub/compiler typecheck && pnpm --filter @agent-hub/compiler test
pnpm --filter @agent-hub/dto build && pnpm --filter @agent-hub/compiler build
pnpm --filter @agent-hub/server typecheck
(cd apps/server && pnpm exec vitest run $(find src -name '*.test.ts' ! -path 'src/test/upload.integration.test.ts' | sort))

# 2. Swift 全部包与 macOS 应用测试
swift test --package-path swift/AgentHubContract
swift test --package-path swift/FileBackend
swift test --package-path swift/AgentHubCore
swift test --package-path swift/AgentHubCLI
swift test --package-path apps/macos

# 3. 发行预检（确认 Xcode 工程与 Package.swift 同步及薄入口约束）
python3 -m unittest discover -s tools/macos-release -p 'test_*.py' -v
```

### 核心验收点

- **合规硬守卫**：对 `externalReference` 资产调用 `POST /revisions` 或 `POST /uploads` 返回 `400 EXTERNAL_REFERENCE_NO_CONTENT`；数据库 `revisions` 与 S3 桶零新增；`description` 默认不自动上传。
- **插件安装安全**：Git URL 参数注入与 `ext::` 协议被拒；符号链接与路径逃逸被拒；Trust Gate 取消后零落盘；`secret` 仅存 Keychain 且在日志/报错中脱敏。
- **Finder 环境可靠性**：在最小 `PATH=/usr/bin:/bin` 环境下，通过 `StableBinaryResolver` 与配置路径正常调用外部 Node 插件，不依赖终端 shell profile，不误用临时会话路径。
- **文件保全红线**：首次安装不覆盖同名无归属目录，除非用户在这次安装中打开上述覆盖选项，且只替换那一处真实目录；本机修改已安装外部 Skill 后更新被拒绝并保留原文件；卸载不误删非受管文件；GUI 与 CLI 并发操作受同一 OS 文件锁互斥。
