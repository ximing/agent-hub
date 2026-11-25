---
trigger: glob
globs: "packages/dto/src/**/*.ts, swift/AgentHubContract/Sources/**/*.swift, tests/fixtures/contract/**/*.json"
description: "跨语言 JSON 契约同步约束。修改 DTO、Swift Contract 或契约夹具时应用。"
---

# 跨语言契约同步

- 新增或修改契约结构时，同步更新 `packages/dto/src/`（含 `index.ts` 导出与 `registry.ts` 注册）、`tests/fixtures/contract/` 与 `swift/AgentHubContract/Sources/AgentHubContract/`（含 `Dispatch.swift` 的 `ContractDecoder`）。
- 响应枚举使用 `preservedEnum` / Swift `.unknown(raw)` 保留未知值，不强转成已知枚举；请求枚举保持严格校验（`requestEnum`）。
- 为每个新增或变更的契约同时补充 `accept` 与 `reject` 夹具（覆盖空值、类型错误或多余字段边界）。
- 服务端计划契约不得允许任意本机绝对路径或 shell 字段。
- 改完后至少执行 `pnpm --filter @agent-hub/dto typecheck`、`pnpm --filter @agent-hub/dto test`、`pnpm --filter @agent-hub/dto build` 与 `swift test --package-path swift/AgentHubContract`。
