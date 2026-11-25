---
name: db-migration
description: "修改 apps/server/src/db/schema.ts 并通过 Drizzle 生成、提交、执行和验证 PostgreSQL 迁移。在新增或修改数据库表、字段、索引或排查迁移问题时使用。"
---

<!-- progressive-disclosure: claude-skill-mirror of .agents/skills/db-migration/SKILL.md -->
# 服务端数据库迁移

## 1. 修改 Schema

1. 只修改 `apps/server/src/db/schema.ts`，不要在业务代码里直接推表。
2. 生产部署顺序是独立 `agent-hub-migrate` 先退出成功再启动 API 与 worker，尽量保持迁移向后兼容。

## 2. 生成并检查迁移 SQL

```bash
pnpm --filter @agent-hub/server migrate:generate
```

检查 `apps/server/drizzle/` 新生成的 `.sql` 以及 `apps/server/drizzle/meta/`，确认索引、约束和默认值符合预期，并将它们一并提交。

## 3. 检查环境守卫

确认 `apps/server/.env`（开发）或 `apps/server/.env.test`（测试）符合 `apps/server/src/db/guard.ts`：

- 开发与测试只能使用库 `agent_hub_test`、用户 `agent_hub_test_user`、桶 `agent-hub-test`。
- 主机、用户、库名、桶名不得包含 `inwit`，开发/测试不得指向 `agent_hub_prod`。

## 4. 构建共享包、执行迁移并验证

```bash
pnpm --filter @agent-hub/dto build
pnpm --filter @agent-hub/compiler build
pnpm --filter @agent-hub/server migrate
pnpm --filter @agent-hub/server typecheck
(cd apps/server && pnpm exec vitest run $(find src -name '*.test.ts' ! -path 'src/test/upload.integration.test.ts' | sort))
```

若本机默认 Node 不是 `22.22.1`，用 `.node-version` 对应版本执行（例如 `fnm exec --using=22.22.1 -- ...`）。
