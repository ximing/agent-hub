# 仓库约定

改这个仓库时遵守下面的短约束。长说明在 `docs/development.md` 和 `docs/architecture.md`，不要把那两份文档再抄进指令文件。这些句子在仓库根就要成立，不要下沉到子目录后再从本文件删掉。

## 基线

- Node 用 `.node-version` 里的 `22.22.1`。根 `package.json` 的 `engines` 是 `>=22 <23`，`packageManager` 是 `pnpm@10.30.3`。
- Swift 包和 macOS 应用最低 macOS 14，Swift 6。Xcode 版本以 `.xcode-version` 为准，当前是 `26.1.1`。
- 安装依赖用 `pnpm install --frozen-lockfile`。CI 也是这条命令（`.github/workflows/ci.yml`）。改依赖走 pnpm，不要手改 `pnpm-lock.yaml`。
- 开发、测试、生产的数据库和对象存储必须分开。守卫在 `apps/server/src/db/guard.ts`：开发与测试只能用数据库 `agent_hub_test`、用户 `agent_hub_test_user`、桶 `agent-hub-test`；生产只能用数据库 `agent_hub_prod`、桶 `agent-hub-prod`。主机、用户、库名或桶名含 `inwit` 会被拒绝。

## 构建与测试

命令来自各包 `package.json` 的 `scripts`、`docs/development.md` 和 `.github/workflows/ci.yml`。没有仓库级 Makefile。

共享包的测试直接跑 TypeScript 源码。服务端在跑之前要先构建它引用的包：

```bash
pnpm --filter @agent-hub/dto typecheck
pnpm --filter @agent-hub/dto test
pnpm --filter @agent-hub/compiler typecheck
pnpm --filter @agent-hub/compiler test
pnpm --filter @agent-hub/dto build
pnpm --filter @agent-hub/compiler build
pnpm --filter @agent-hub/server typecheck
# 无测试桶密钥时按 CI 排除 S3 上传集成测试：
(cd apps/server && pnpm exec vitest run $(find src -name '*.test.ts' ! -path 'src/test/upload.integration.test.ts' | sort))
```

`@agent-hub/server` 的 `package.json` 脚本 `pnpm --filter @agent-hub/server test` 运行全量 `vitest run`，会包含 `apps/server/src/test/upload.integration.test.ts`。没有测试桶密钥时不要跑这个脚本，也不要跑不带文件列表的 `pnpm exec vitest run`。CI 的无密钥 job 在 `apps/server` 里排除该文件后再执行 `pnpm exec vitest run`（`.github/workflows/ci.yml`）；带密钥的 job 只跑 `pnpm exec vitest run src/test/upload.integration.test.ts`，桶必须是 `agent-hub-test`，端点不能包含 `inwit`。服务端测试需要可连接的 PostgreSQL。`NODE_ENV=test` 时只读 `apps/server/.env.test`，不回落到 `apps/server/.env`（`apps/server/src/config.ts`）。

Swift 包各自是独立的 SwiftPM 工程，不在 pnpm 里：

```bash
swift test --package-path swift/AgentHubContract
swift test --package-path swift/FileBackend
swift test --package-path swift/AgentHubCore
swift test --package-path swift/AgentHubCLI
swift test --package-path apps/macos
```

发行脚本的单元测试：

```bash
python3 -m unittest discover -s tools/macos-release -p 'test_*.py' -v
```

本地镜像：`docker build -f apps/server/Dockerfile -t agent-hub-server:local .`。

服务端进程分开跑，脚本在 `apps/server/package.json`：`dev`（`tsx src/index.ts`，默认 `127.0.0.1:3040`）、`worker`、`migrate`（`tsx src/db/migrate.ts`）、`init-account`。非 test 时先读 `apps/server/.env.<NODE_ENV>`，再读 `apps/server/.env`，不读仓库根 `.env`。生产 Compose 三个服务共用同一镜像，命令分别是 `node dist/db/migrate.js`、`node dist/index.js`、`node dist/worker.js`（`docker-compose.prod.yml`）。

macOS 应用：`swift run --package-path apps/macos`，或打开 `apps/macos/AgentHub.xcodeproj` 的 `AgentHubMac` scheme。CLI：`swift run --package-path swift/AgentHubCLI agent-hub --help`。

## 包边界与公共 API

`pnpm-workspace.yaml` 收录 `apps/*` 和 `packages/*`。实际的 Node 包只有三个。`apps/macos` 没有 `package.json`，不走 pnpm。

- `@agent-hub/dto`（`packages/dto`）是 JSON 契约。公共入口只有 `package.json` 的 `exports["."]`：类型是 `packages/dto/src/index.ts`，运行时是 `dist/index.js`。新的请求、响应和枚举从 `src/index.ts` 再导出。包外不要深路径引用 `src` 里的文件。
- `@agent-hub/compiler`（`packages/compiler`）是能力门禁和确定性编译。公共入口同样只有 `exports["."]`（`packages/compiler/src/index.ts`）。它可以依赖 dto，不能依赖 server，也不要放 HTTP、数据库或 S3。
- `@agent-hub/server`（`apps/server`）是 Fastify API、Drizzle 和独立 worker，可以依赖 dto 与 compiler。按领域放薄 route、service 和纯 `*-logic.ts`，例如 `apps/server/src/assets/asset.routes.ts`、`asset.service.ts`、`asset-logic.ts`。表结构只改 `apps/server/src/db/schema.ts`，用 `pnpm --filter @agent-hub/server migrate:generate` 生成并提交 `apps/server/drizzle/` 里的 SQL。执行迁移用 `migrate`，不要在业务代码里直接推表。
- TypeScript 是 ESM。`tsconfig.base.json` 使用 `NodeNext`，相对导入带 `.js` 后缀。打开的严格项包括 `noUncheckedIndexedAccess`、`exactOptionalPropertyTypes` 和 `verbatimModuleSyntax`。
- Swift 依赖方向：`swift/FileBackend` 不依赖其他 Agent Hub 包；`swift/AgentHubContract` 只放与 JSON 契约对应的 Codable；`swift/AgentHubCore` 依赖 Contract 和 FileBackend；`swift/AgentHubCLI` 依赖 Core 和 Contract；`apps/macos` 只依赖 Core。发现、计划校验和落盘放在 Core。GUI 与 CLI 共用它，不要在 App target 里再写一套。
- 改 JSON 形状时三处一起改：dto 的 schema 和 `src/index.ts` 导出、`tests/fixtures/contract`、`swift/AgentHubContract` 的解码。Zod 不会生成 Swift。`packages/dto/src/contract.test.ts` 和 `swift/AgentHubContract/Tests/AgentHubContractTests/FixtureTests.swift` 读的是同一批夹具。

## 不能做的事

- 编译器只转换同一种原生类型。不要用 Skill 冒充 Command，不要把按路径触发的 Rule 写成 `AGENTS.md`、`CLAUDE.md`、`GEMINI.md` 或其他常驻启动指令。`unsupported` 和 `unknown` 不生成替代文件。`packages/compiler/src/gate.ts` 的 `deploymentEnabled` 对 Claude、Codex、Grok、Antigravity 只放行原生且运行时已验证的 skill。已追加的客户端只放行 skill 目录安装，`runtimeVerified` 保持 false，原因写明没有跑过该客户端。命令、提示词、规则保持关闭。不要为了凑齐四端把命令或规则的门改宽。
- 产品入口按用户 2026-11-25 确认的新目标开放正式安装与自动更新：由用户选择资产、Agent 及全局／项目范围，通过 AgentHubCore 的正式能力完成下载校验、落盘、安装记录和更新。路径只从本机选择或已记住的映射解析；默认首次不接管既有同名文件，后续仅更新具有本账户／设备／安装归属且未被外部修改的目标。例外是用户在 CLI `sources install --replace-selected` 或安装表单「覆盖选定目录中已有的 Skill」中明确选择、并由入口传入 `replaceSelectedDirectory` 的一次安装：可以覆盖每个选定位置的同名真实 Skill 目录，包括已修改或没有旧台账的目录，并把它换成中央实体软链。该策略不跟随软链，不作用于其他 Skill，也不用于后台自动更新。省略时保持 `preserveUnmanaged`。文件保全、锁、恢复日志和原生能力门禁继续生效；不得通过 debug／fixture 入口旁路实现产品安装，也不得把意图、下载或计划成功显示为已安装。
- 服务器计划不能携带任意绝对路径或任意 shell。未授权时，不要因为同名或哈希相同就删除用户文件。
- 不要把令牌、密码或 PAT 写进仓库、`skills/agent-hub/SKILL.md` 或命令示例。`.gitignore` 忽略 `.env` 和 `.env.*`，只保留 `*.example`。
- 生产依赖不要用浮动的 latest。Swift 包里已经钉死的版本保持 exact，例如 ArgumentParser `1.8.2`、TOMLDecoder `0.4.5`。客户端不要再携带一份 Node 编译器。
- `skills/agent-hub/SKILL.md` 是发给用户的管理技能，不是本仓库的编码技能，并且带有 Claude 专用字段。不要把它移到 `.agents/skills/`，不要改它的 frontmatter，不要为它生成 Claude 副本。
- `tests/fixtures/**/SKILL.md` 和 `packages/compiler/fixtures/**/SKILL.md` 是测试夹具。不要把它们当成项目技能搬走或改写。`tools/reuse-poc/` 是对照实验，不是运行时依赖。
- 不要新增 `CLAUDE.md`、`GEMINI.md`、`AGENTS.override.md`、`.claude/AGENTS.md`、`.agents/AGENTS.md`，也不要新增 `Agents.md`、`AGENT.md`、`Claude.md` 这类别名。子目录 `AGENTS.md` 只写相对本文件的增量；没有增量就不要建。

## 局部规则

这些目录另有增量约定。Codex 在仓库根启动时不会自动加载它们：

- `apps/server/AGENTS.md`
- `apps/macos/AGENTS.md`
- `swift/AgentHubCore/AGENTS.md`
