---
trigger: model_decision
description: "apps/server。与 apps/server/AGENTS.md 相同；那份文件已在上下文中时不要再读这一份。"
---

<!-- progressive-disclosure: generated from apps/server/AGENTS.md -->

# apps/server

## 这个目录负责什么

- Node 22 + Fastify 5 API、Drizzle/PostgreSQL 数据层、S3 预签名上传/下载编排以及独立 PG 队列 worker。

## 约束

- 领域模块放在 `src/<domain>/`，保持三层分离：薄 `*.routes.ts`（统一在 `src/app.ts` 的 `buildApp()` 注册）、负责事务与 IO 的 `*.service.ts`、无 IO 的纯逻辑 `*-logic.ts`。
- 业务错误统一抛出 `AppError`（`src/errors.ts`），由 `src/plugins/error-handler.ts` 转为契约错误体；不要在路由里拼非标准错误 JSON。
- 保留 `src/app.ts` 中 `loggerOptions` 的 query 脱敏与 `authorization` / `cookie` redact；日志不写正文、密码、令牌或短期预签名 URL。
- 所有用户资源操作必须按认证后的 `userId`（`src/auth/authenticate.ts`）做属主校验，不接受客户端提交任意 owner 字段作为权限依据。
- 后台校验、编译与清理任务通过 `src/jobs/enqueue.ts` 在同一数据库事务内入队，由 `src/worker.ts` 通过 `leaseId` 幂等执行；不要把重编译或对象校验塞进 HTTP 请求处理器。
- 表结构只改 `src/db/schema.ts`，用 `pnpm --filter @agent-hub/server migrate:generate` 生成并提交 `drizzle/` 与 `drizzle/meta/`；生产先跑独立 `migrate` 再切 API/worker，变更注意向后兼容。
- `LOCAL_DEBUG` 仅限开发环境（生产强制关闭）；测试按层区分：纯单测（`*-logic.test.ts`）不依赖 PG，集成测试（`*.integration.test.ts`、`src/index.test.ts`）在 PG 不可达时必须失败，无测试桶密钥时排除 `src/test/upload.integration.test.ts`。
