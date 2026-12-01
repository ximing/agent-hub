# 开发指南

**简体中文** | [English](development.en.md) · [返回 README](../README.md)

本文档面向开发者，涵盖 Agent Hub 的系统架构、仓库结构、环境要求、本地调试、自动化测试以及服务端与 macOS 打包发布流程。

---

## 系统架构

```mermaid
flowchart LR
    UI["SwiftUI macOS 应用"] --> API["Fastify 5 API"]
    AG["目标 AI Agent"] --> SK["agent-hub 管理 Skill"]
    SK --> CLI["agent-hub Swift CLI"]
    CLI --> API
    API --> DB[("PostgreSQL 16")]
    API -->|"同事务入队"| JOBS[("PG Jobs 队列")]
    JOBS --> WORKER["独立 Node Worker"]
    WORKER --> CP["@agent-hub/compiler"]
    CP --> S3[("私有 S3 对象存储")]
    UI --> CORE["AgentHubCore / FileBackend"]
    CLI --> CORE
    CORE -->|"计划校验与回执"| API
    CORE -->|"短期签名 URL 下载"| S3
    CORE --> FILES["目标 CLI 原生目录"]
    CORE --> STATE["最小清单 / 基线 / 恢复日志"]
```

---

## 仓库结构

```text
agent-hub/
├── apps/
│   ├── macos/                  # SwiftUI 原生 macOS 应用（SwiftPM + Xcode 工程）
│   └── server/                 # Node 22 + Fastify 5 + Drizzle/PG + S3 服务端与 Worker
├── packages/
│   ├── dto/                    # @agent-hub/dto：Zod 契约与共享 TypeScript 类型
│   └── compiler/               # @agent-hub/compiler：能力门禁与确定性目标编译器
├── swift/
│   ├── AgentHubContract/       # Swift Codable 契约模型（与 TS DTO 共享测试语料）
│   ├── FileBackend/            # 锚定目录句柄、原子保全、哈希与恢复原语
│   ├── AgentHubCore/           # API 客户端、Keychain 凭据、Skill 解析、部署核心与本地状态
│   └── AgentHubCLI/            # `agent-hub` 命令行工具（ArgumentParser）
├── skills/
│   └── agent-hub/SKILL.md      # 供 Agent 调用 `agent-hub` CLI 的管理 Skill
├── tools/
│   └── macos-release/          # Xcode Archive / 签名 / 导出 / 公证 / 校验脚本
├── tests/fixtures/             # TS/Swift 跨语言契约样例与 CLI 探针模板
├── assets/branding/            # 应用图标与品牌资源
├── docs/                       # PRD、架构设计、兼容矩阵、部署协议、验收与调研文档
└── docker-compose.prod.yml     # 生产环境 Compose（migrate / server / worker）
```

---

## 环境要求

| 组件 | 要求 |
| --- | --- |
| **Node.js** | `22.22.1`（见 [`.node-version`](../.node-version)，引擎约束 `>=22 <23`） |
| **pnpm** | `10.30.3` |
| **数据库与存储** | PostgreSQL 16+、S3 兼容私有对象存储 |
| **macOS 客户端与 Swift 包** | macOS 14.0+、Swift 6 / Xcode `26.1.1`（见 [`.xcode-version`](../.xcode-version)） |
| **发行脚本（可选）** | Python 3.9+（仅依赖标准库） |

---

## 本地开发

### 1. 启动本地服务端

本地 API 默认读取 `apps/server/.env`（`NODE_ENV=development` 时优先读取 `apps/server/.env.development`，不读取仓库根 `.env`）。开发与测试环境请勿指向生产数据库或生产对象存储桶。

```bash
# 安装依赖（确保使用 Node 22.22.1，例如通过 fnm / nvm）
pnpm install --frozen-lockfile

# 复制并填写本地环境变量
cp apps/server/.env.example apps/server/.env

# 构建被 server 引用的共享包
pnpm --filter @agent-hub/dto build
pnpm --filter @agent-hub/compiler build

# 执行数据库迁移
pnpm --filter @agent-hub/server migrate

# 初始化个人账户（需在 .env 中设置 INIT_ACCOUNT_DISPLAY_NAME 与至少 8 位 INIT_ACCOUNT_PASSWORD）
pnpm --filter @agent-hub/server init-account

# 启动 API 服务（默认监听 127.0.0.1:3040）
pnpm --filter @agent-hub/server dev
```

在另一个终端启动后台 Worker：

```bash
pnpm --filter @agent-hub/server worker
```

### 2. 运行 macOS 应用

```bash
# 默认连接 http://127.0.0.1:3040，可通过 AGENT_HUB_BASE_URL 覆盖
AGENT_HUB_BASE_URL=http://127.0.0.1:3040 swift run --package-path apps/macos
```

也可以在 Xcode 中打开 `apps/macos/AgentHub.xcodeproj`，选择 `AgentHubMac` scheme 运行（Debug bundle ID 为 `com.ximing.agenthub.dev` / `AgentHubDev.app`，Release 为 `com.ximing.agenthub` / `AgentHub.app`）。

### 3. 运行 Swift CLI

```bash
swift run --package-path swift/AgentHubCLI agent-hub --help
```

命令、兼容行为和退出码见 [CLI](cli.md)。

---

## 测试与验证

### TypeScript（DTO / Compiler / Server）

```bash
# DTO 与 Compiler
pnpm --filter @agent-hub/dto typecheck && pnpm --filter @agent-hub/dto test
pnpm --filter @agent-hub/compiler typecheck && pnpm --filter @agent-hub/compiler test

# Server（NODE_ENV=test 时读取 apps/server/.env.test，且必须有可连接的 PostgreSQL）
pnpm --filter @agent-hub/dto build && pnpm --filter @agent-hub/compiler build
pnpm --filter @agent-hub/server typecheck
pnpm --filter @agent-hub/server test
```

> [!NOTE]
> `apps/server/src/test/upload.integration.test.ts` 会访问 `agent-hub-test` 对象存储桶。未配置测试桶密钥时，请排除该文件运行（参见 [`.github/workflows/ci.yml`](../.github/workflows/ci.yml)）。

### Swift 包与 macOS 应用

```bash
swift test --package-path swift/AgentHubContract
swift test --package-path swift/FileBackend
swift test --package-path swift/AgentHubCore
swift test --package-path swift/AgentHubCLI
swift test --package-path apps/macos
```

### macOS 发行脚本单元测试

```bash
python3 -m unittest discover -s tools/macos-release -p 'test_*.py' -v
```

---

## 容器镜像与生产发布

推送到 `main` 分支或 `v*.*.*` 标签时，[`.github/workflows/docker-build.yml`](../.github/workflows/docker-build.yml) 会自动构建 `linux/amd64` 镜像并推至 `ghcr.io/ximing/agent-hub-server`（默认分支带 `stable` 标签）。

本地验证 Dockerfile 构建：

```bash
docker build -f apps/server/Dockerfile -t agent-hub-server:local .
```

生产 Compose（[`docker-compose.prod.yml`](../docker-compose.prod.yml)）不内置数据库或对象存储，三个服务共用同一镜像 tag / digest：

| 服务 | 容器内命令 | 说明 |
| --- | --- | --- |
| `agent-hub-migrate` | `node dist/db/migrate.js` | 启动前执行 SQL 迁移，成功后退出 |
| `agent-hub-server` | `node dist/index.js` | 容器内 `3040`，宿主机发布 `13013:3040` |
| `agent-hub-worker` | `node dist/worker.js` | 独立 PG 队列 Worker |

完整运维说明见 [运行指南](running.md)。

---

## macOS 打包、签名与公证

使用 [`tools/macos-release/release.py`](../tools/macos-release/release.py) 进行工程预检、未签名本地 Archive、Developer ID 签名导出以及公证校验（所有 `--output` 必须为仓库外且尚不存在的绝对路径）：

```bash
# 1. 工程预检
tools/macos-release/release.py preflight --output /tmp/agenthub-preflight-001

# 2. 未签名 Universal Archive（arm64 + x86_64，状态 USER_TRUST_READY）
tools/macos-release/release.py archive --unsigned --version 0.1.0 --build 1 \
  --architectures universal --output /tmp/agenthub-archive-001

# 3. 本地校验
tools/macos-release/release.py verify --stage local \
  --app /tmp/agenthub-archive-001/AgentHub.xcarchive/Products/Applications/AgentHub.app \
  --output /tmp/agenthub-inspect-001
```

需要正式 Developer ID 签名、导出、Apple 公证（`notary-submit` / `staple`）及 `distribution` 阶段校验时，请参考 [macOS 发行文档](../tools/macos-release/README.md)。

---

## 相关技术文档

| 文档 | 内容 |
| --- | --- |
| [architecture.md](architecture.md) | 总体架构、数据模型、S3 上传/下载流程与 API 契约 |
| [deployment-protocol.md](deployment-protocol.md) | 共享目标聚合、计划校验、基线恢复与文件竞争协议 |
| [compatibility.md](compatibility.md) | 四款 CLI 的原生能力复核 |
| [归档：实现台账](archive/plans/implementation-status.md) | 历史契约词汇与 T00–T12 台账，不是当前限制 |
| [归档：macOS 复用交付](archive/implementation/macos-reuse-result.md) | 组件复用工程的交付记录 |
| [归档：验收计划](archive/plans/acceptance.md) | 2026-11-22 用例定义 |
| [running.md](running.md) | 本地 API、生产 Compose 与 macOS 运行细节 |

### Skill frontmatter 的两端一致性

Swift Core 的 `SkillFrontmatterParser` 与 compiler 的
`parseSkillFrontmatterDocument` 共同遵循
`tests/fixtures/skill-frontmatter/intake-parity.json`。修改任一端必须运行两端夹具测试及 compiler 的原文保留测试。

安装只解释 `name`、`description`、`disable-model-invocation`：
前两项为字符串，调用开关为 YAML 布尔值。顶层重复键、非法缩进、
控制字符和核心字段类型错误仍拒绝。扩展字段（例如 metadata、tag、
related-skills）沿用客户端的 opaque 保留规则，不解码、不据此授予能力，
也不声称验证其完整 YAML 语法；原始 SKILL.md 字节不变。
注释和空行可出现在字段之间。Command 与 Rule 继续使用独立的严格解析入口，
不能以 Skill 扩展规则放宽其能力门禁。
