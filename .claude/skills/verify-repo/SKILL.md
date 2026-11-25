---
name: verify-repo
description: "按 CI 与本地环境约束运行 TypeScript 共享包、服务端（区分无 S3 与含 S3）、Swift 包、macOS 应用、发行脚本单测和 Docker 镜像验证。在提交前验证改动、跑全量检查或复现 CI 时使用。"
---

<!-- progressive-disclosure: claude-skill-mirror of .agents/skills/verify-repo/SKILL.md -->
# 仓库验证检查单

按改动范围运行对应分组，命令与 `.github/workflows/ci.yml` 及各包 `package.json` 保持一致。

## 1. 环境核对

- Node 版本：`22.22.1`（`.node-version`），包管理器：`pnpm@10.30.3`。安装依赖用 `pnpm install --frozen-lockfile`。
- Swift / Xcode：macOS 14+、Swift 6、Xcode `26.1.1`（`.xcode-version`）。

## 2. TypeScript 共享包（无需 PostgreSQL）

```bash
pnpm --filter @agent-hub/dto typecheck
pnpm --filter @agent-hub/dto test
pnpm --filter @agent-hub/compiler typecheck
pnpm --filter @agent-hub/compiler test
```

## 3. 服务端（需先构建共享包并连接 PostgreSQL）

`NODE_ENV=test` 只读 `apps/server/.env.test`，不回落到 `apps/server/.env`。

```bash
pnpm --filter @agent-hub/dto build
pnpm --filter @agent-hub/compiler build
pnpm --filter @agent-hub/server typecheck
# 无测试桶密钥时排除 S3 上传集成测试：
(cd apps/server && pnpm exec vitest run $(find src -name '*.test.ts' ! -path 'src/test/upload.integration.test.ts' | sort))
```

仅当配置了 `agent-hub-test` 桶密钥且端点不含 `inwit` 时，再单独运行：

```bash
(cd apps/server && pnpm exec vitest run src/test/upload.integration.test.ts)
```

## 4. Swift 包与 macOS 应用

```bash
swift test --package-path swift/AgentHubContract
swift test --package-path swift/FileBackend
swift test --package-path swift/AgentHubCore
swift test --package-path swift/AgentHubCLI
swift test --package-path apps/macos
```

## 5. 发行脚本与本地容器镜像（按需）

```bash
python3 -m unittest discover -s tools/macos-release -p 'test_*.py' -v
docker build -f apps/server/Dockerfile -t agent-hub-server:local .
```
