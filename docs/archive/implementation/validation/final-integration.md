# macOS 复用最终工作区集成验证

日期：2026-11-24（Asia/Shanghai）。Run：`run_beaf6b836a2f`；Task：`task_2c59bba91718`。

本机自动集成检查通过：五个 Swift 包共 **405 项，404 通过、1 live 跳过、0 失败**；DTO 140、Compiler 20、Server keyless 64 项均通过。RR-04 两个 Server 专项单独执行 17 项通过，这 17 项也包含在 keyless 64 项中，不重复累计为额外覆盖。最终没有未解决的测试或静态检查失败；本结论不代表原生 GUI、macOS 14、真实 Keychain、签名发行或远端 CI 已通过。

工作区定位 HEAD 为 `4f2476d1453190049a7c732e8c59f6b25b7e923c`，仅用于定位；被测实现包含用户未提交修改，未声称已提交。本 Worker 的仓库可交付修改仅本报告和对应 JSON，验证脚本/日志位于 `/tmp`；Node build 的忽略构建输出属于检查产物。未改源码、测试、manifest、锁、CI、总台账，未执行 add/commit/reset/revert/stash/checkout。279 个受监测源码/测试/依赖/CI 文件的检查前后 SHA-256 比对无变化；原始状态与哈希快照保留在日志目录。主 Agent 在静态检查后自行修复的研究文档链接另记于下文。

**环境与隔离**

实测工具链：arm64 / macOS 15.6 (`24G84`)，Apple Swift 6.2.1，Xcode 26.1.1 (`17B100`)，Node `v22.22.1`，pnpm `10.30.3`，Docker daemon `28.4.0`。Node 命令均通过 `fnm exec --using=22.22.1` 执行。已读取 [CI 配置](../../../../.github/workflows/ci.yml) 与 [实施台账](../macos-reuse-status.md)；本轮覆盖其本地 Swift/DTO/Compiler/keyless Server 对应项，并增加要求的 Node build/typecheck 与精确 artifact 专项；没有触发远端 Actions。

日志目录（以下记为 `L`）：`/tmp/agent-hub-final-integration-4EIiNq`。每条命令的精确 argv、开始时间、耗时、退出码、日志路径和测试汇总保存在 [final-integration.json](final-integration.json) 与 `L/results.json`；完整输出为 `L/<检查名>.log`。验证脚本为 `L/run-validation.py`、`L/retry-validation.py`、`L/static-checks.py`。

所有测试子进程显式 `AGENT_HUB_LIVE=0`，使用环境白名单，不继承 PAT、PG 或 S3 凭据。Swift 最多两个包并行，每包 `--jobs 2`，各有独立 scratch/cache，使用现有 `Package.resolved` 和 `--disable-automatic-resolution`；未更新锁。Node package 检查顺序执行，与 Swift 构建并行；PG 全量在这些检查结束后执行。

仓库存在本地 dotenv 文件，验证未读取其真实内容。`NODE_OPTIONS=--require=L/block-repository-dotenv.cjs` 在 Node 启动时拦截仓库内 `.env*` 的同步读取并返回空内容，再显式设置全部测试配置；Vite、Server 与其 Node 子进程都继承此隔离。`L/dotenv-guard-selfcheck.final.log` 与 `L/dotenv-blocked.log` 留有空输入验证和拦截记录。本脚本仅模拟 CI 干净 checkout 的无本地 dotenv 状态，不修改应用配置代码或仓库文件。

**Swift 完整套件**

每包恰执行一次完整 `swift test`，没有在绿后重复整套。命令均从仓库根运行，公共前置环境为 `AGENT_HUB_LIVE=0`：

```sh
swift test --package-path swift/AgentHubContract --scratch-path /tmp/agent-hub-final-integration-4EIiNq/scratch/contract --cache-path /tmp/agent-hub-final-integration-4EIiNq/cache/contract --disable-automatic-resolution --jobs 2
swift test --package-path swift/FileBackend --scratch-path /tmp/agent-hub-final-integration-4EIiNq/scratch/filebackend --cache-path /tmp/agent-hub-final-integration-4EIiNq/cache/filebackend --disable-automatic-resolution --jobs 2
swift test --package-path swift/AgentHubCore --scratch-path /tmp/agent-hub-final-integration-4EIiNq/scratch/core --cache-path /tmp/agent-hub-final-integration-4EIiNq/cache/core --disable-automatic-resolution --jobs 2
swift test --package-path swift/AgentHubCLI --scratch-path /tmp/agent-hub-final-integration-4EIiNq/scratch/cli --cache-path /tmp/agent-hub-final-integration-4EIiNq/cache/cli --disable-automatic-resolution --jobs 2
swift test --package-path apps/macos --scratch-path /tmp/agent-hub-final-integration-4EIiNq/scratch/mac --cache-path /tmp/agent-hub-final-integration-4EIiNq/cache/mac --disable-automatic-resolution --jobs 2
```

| 包 / 日志名 | exit | 实际总数 | 通过 | skip | failure |
|---|---:|---:|---:|---:|---:|
| Contract / `swift-contract.log` | 0 | 19 | 19 | 0 | 0 |
| FileBackend / `swift-filebackend.log` | 0 | 25 | 25 | 0 | 0 |
| Core / `swift-core.log` | 0 | 148 | 148 | 0 | 0 |
| CLI / `swift-cli.log` | 0 | 23 | 23 | 0 | 0 |
| Mac / `swift-mac.log` | 0 | 190 | 189 | 1 | 0 |
| 合计 | 0 | 405 | 404 | 1 | 0 |

唯一 skip：`LiveServiceTests.testViewModelAgainst3040`，`apps/macos/Tests/AgentHubUITests/LiveServiceTests.swift:11` 按 opt-in 条件跳过。没有连接真实 live 服务；网络测试使用注入或本机测试 listener，凭据测试使用假 Security API/内存 store。日志末尾 Swift Testing 的“0 tests”是另一个空 runner，不替代上表 XCTest 计数。输出中的 deployment target `macos14.0` 不等于在 macOS 14 运行。

**Node、Server 与临时数据库**

下表命令均在仓库根执行，PG 全量一行除外；所有最终退出码均为 0。

| 精确命令 | 最终结果 / 日志名 |
|---|---|
| `fnm exec --using=22.22.1 pnpm --filter @agent-hub/dto typecheck` | exit 0；`dto-typecheck.log` |
| `fnm exec --using=22.22.1 pnpm --filter @agent-hub/dto build` | exit 0；`dto-build.log` |
| `fnm exec --using=22.22.1 pnpm --filter @agent-hub/dto test` | exit 0；3 files / 140 passed / 0 skip / 0 failed；`dto-test.log` |
| `fnm exec --using=22.22.1 pnpm --filter @agent-hub/compiler typecheck` | exit 0；`compiler-typecheck.log` |
| `fnm exec --using=22.22.1 pnpm --filter @agent-hub/compiler build` | exit 0；`compiler-build.log` |
| `fnm exec --using=22.22.1 pnpm --filter @agent-hub/compiler test` | exit 0；1 file / 20 passed / 0 skip / 0 failed；`compiler-test.log` |
| `fnm exec --using=22.22.1 pnpm --filter @agent-hub/server typecheck` | exit 0；`server-typecheck.log` |
| `fnm exec --using=22.22.1 pnpm --filter @agent-hub/server exec vitest run src/revisions/artifact.test.ts src/revisions/artifact.repository.test.ts` | 最终 exit 0；2 files / 17 passed / 0 skip / 0 failed；`server-artifact-specialties-retry.log`；首次启动失败见下文 |

没有安装或变更依赖；使用当前已安装 workspace 依赖完成上述检查，未额外执行 `pnpm install --frozen-lockfile`，因此不把“干净环境重新安装”称为本轮已验证。

Docker CLI/daemon 已可用，未启动 Docker 应用或安装服务。以 `postgres:16-alpine` 创建本轮专属临时容器，实际服务版本 `16.16`。仅映射 Docker 分配的 IPv4 loopback 端口、使用伪密码与专用测试库，没有连接已有 DB、挂载用户目录或使用外部 bucket。第一次探针未通过，清理后在新容器修正就绪检查；最终容器 `agent-hub-final-7c5b75dae04940`，地址 `127.0.0.1:32769`。创建命令：

```sh
docker run -d --name agent-hub-final-7c5b75dae04940 --publish 127.0.0.1::5432 -e POSTGRES_USER=agent_hub_test_user -e POSTGRES_PASSWORD=final-integration-test-only -e POSTGRES_DB=agent_hub_test postgres:16-alpine
docker exec agent-hub-final-7c5b75dae04940 pg_isready -h 127.0.0.1 -U agent_hub_test_user -d agent_hub_test
```

显式测试配置：`NODE_ENV=test`、`HOST=127.0.0.1`、`PORT=3040`、`LOG_LEVEL=info`；`PG_HOST=127.0.0.1`、`PG_PORT=32769`、`PG_USER=agent_hub_test_user`、`PG_PASSWORD=final-integration-test-only`、`PG_DATABASE=agent_hub_test`、`PG_SSL=false`、`PGGSSENCMODE=disable`、`PGSSLMODE=disable`；`ATTACHMENT_S3_ENDPOINT=http://127.0.0.1:9`、`ATTACHMENT_S3_REGION=ci`、`ATTACHMENT_S3_BUCKET=agent-hub-test`、两项 S3 key 均为 `ci-not-a-secret`、`ATTACHMENT_S3_FORCE_PATH_STYLE=true`；`SESSION_TTL_SECONDS=900`、`LOCAL_DEBUG=false`。专项 mock 使用同样配置，PG 端口为关闭的 `9`。

宿主 Node `pg.Client` 对临时端口成功执行 `select 1` 后才运行全量（探针精确 `node --input-type=module -e ...` argv 在 JSON 与 `postgres-query-retry.log`）。与 CI 相同，从全部 `src/**/*.test.ts` 排序选择，**明确排除** `src/test/upload.integration.test.ts`；文件清单为 `L/server-keyless-files.json`。在 `apps/server` 工作目录的精确测试命令：

```sh
fnm exec --using=22.22.1 pnpm exec vitest run src/assets/asset-logic.test.ts src/auth/token-logic.test.ts src/db/guard.test.ts src/deploy/deploy.integration.test.ts src/deploy/plan-logic.test.ts src/index.test.ts src/jobs/queue-logic.test.ts src/revisions/artifact.repository.test.ts src/revisions/artifact.test.ts src/revisions/canonical.test.ts src/revisions/content.test.ts src/storage/keys.test.ts src/test/api.integration.test.ts src/uploads/bundle.test.ts
```

结果：**exit 0，14 files / 64 passed / 0 skip / 0 failed**，见 `server-keyless-pg-retry.log`。其中 PG 集成套件实际执行迁移、鉴权/账户与部署相关测试；artifact 17 项仍是注入/SQL 构造 mock，不将其称为真实 S3 验证。未运行 upload/S3 专用集成。

最终 `docker rm --force --volumes agent-hub-final-7c5b75dae04940` exit 0，精确名字过滤的 `docker ps -a` exit 0 且无结果；首个容器 `agent-hub-final-c2959b135ce143` / `127.0.0.1:32768` 也已在原尝试结束时清理并确认不存在。只清理本轮两个专属容器及其匿名数据 volume，没有操作他人的容器或 volume。首次与重试的创建、探针、清理、存在性记录均保留，重试另有 `postgres-container-log-retry.log`。

**静态检查、依赖与门禁**

`git diff --check` 初次和最终均 exit 0，覆盖 tracked 修改；未通过 `git add` 将新文件伪装为 tracked。`python3 L/static-checks.py` 另对未跟踪文本（含新 AppUI `.swift`/`.strings`、工程 XML/JSON、文档和脚本）检查行尾空白及冲突 marker。最终扫描文件数与完整范围在 JSON；排除生成/二进制/非选定文本类型及故意保留字节的 fixtures，不能据此声称扫描了所有二进制或全部 fixture 内容。意外行尾空白 0、冲突 marker 0。

既有 6 行合法 Markdown 双空格换行被单独分类，未删除用户历史：`docs/archive/validation/design/2026-11-23/final-comparison-report.md:3,4`、`refined-comparison-report.md:3,4`、`refined-native/refined-native-report.md:3,4`。这些都是非空行末恰好两个空格，不计入意外空白。

首次新增/修改 Markdown 的本地目标检查发现 14 个失效链接，分布在 `docs/archive/research/macos-component-reuse.md:36,38`、`macos-native-ui-inventory.md:21,22,24,25,26,27,30,33,34`（26/33 各两处）和 `macos-network-library-audit.md:30`，原因是链接仍指向迁移前 `Sources/AgentHubApp`。已通过 Orca 消息 `msg_993623027759` 交主 Agent 修复；主 Agent 回报 `msg_96d16db76ed5`，同时调整场景入口链接到 AppUI。最终仅重验文档静态检查，失效目标 **0**；没有为纯文档修改重跑已绿源码套件。检查范围是本地文件目标可达性，排除 fenced 示例/inline code，不检查外网或各 Markdown renderer 的 fragment ID。初次失败列表保留在 `static-checks.initial.json`，最终明细为 `static-checks.json`。

依赖只读核对通过：CLI manifest 使用 `exact: "1.8.2"`，ArgumentParser pin 为 `6a52f3251125d74daf04fcbd5e6f08a75d074382`；Core manifest 使用 TOMLDecoder `exact: "0.4.5"`，Core/CLI/Mac/Xcode workspace 的 TOML pin 均为 `a2bbd2796fe3064e107de18cb56031052c4fa899`。生产 Swift manifests 和全部四份生产锁无 Yams；隔离 POC 不属于生产依赖。锁文件检查前后未变。

`DeploymentCore.apply` 仍无条件返回 `status="refused"` / `code="PRECONDITION_FAILED"`，未调用 `applyFixture`；Core 完整套件中的 `testProductEntryRefusesClosedGateWithoutWriting` 实际通过，包含文件指纹不变与不创建目标文件断言。本轮未调用正式 apply 或读写真实用户 Agent 配置。

**失败链与最终状态**

1. 发现阶段对不存在的 setup 文件/通配路径搜索返回 exit 2/1；没有执行测试。最初 `/tmp` dotenv 守卫的 import 被接到注释末尾，自检 exit 1 `ReferenceError: fs is not defined`；仅修 `/tmp` 后自检通过。
2. 首次 Server artifact 命令 exit 1，发生在 Vite 启动阶段、0 项测试：守卫对已存在的 dotenv 文件抛 `ENOENT`，Vite 未吞掉此异常。仅将 `/tmp` 守卫改为返回空内容，原文件不读；最终专项 17 项全部通过，原失败日志保留。
3. 首次 PG 容器内 Unix socket 的 `pg_isready` 先报告可用，宿主 TCP `select 1` 探针 exit 1，`Connection terminated unexpectedly`，0 项 Server 测试。推测碰到 postgres 镜像初始化临时服务切换；旧容器已清理。将 `/tmp` 就绪检查限定 TCP `-h 127.0.0.1` 后，新唯一容器的宿主查询、完整 keyless 64 项和清理均 exit 0。未修改业务断言以消除失败。
4. 文档 14 处真实失效链接交对应 Owner 修复，复验全部可达。6 处 Markdown hard break 保留并分类，不做批量 format。

所有中间错误保存在 `L/setup-errors.log`、对应初次 `.log`、`results.json` 和本报告，不把它们记成首次通过。最终没有源码/测试失败，无须代码 Owner 修复；仅针对失败/修改部分重试，未重复五包或其他已绿 Node 检查。

**明确未验证与 Owner 交还**

本机测试覆盖不能替代真实 Finder/Commands/Settings、面板选择、键盘/VoiceOver/深浅色、草稿关闭/退出、真实 SwiftUI 调度验收；macOS 14 实机、Intel 原生运行、真实 Keychain 授权/稳定签名跨重启仍待验。未读取或保存真实 PAT，不通过真实账户凭据证明测试。

没有重复单独 SwiftPM App build 或 Xcode 构建/Archive；Swift 完整测试自身的编译链接属于上述五包检查。发行工程由 RR-15B Owner 验证，其 [rr15b.md](rr15b.md) 记录 unsigned universal Archive 与 8 项门禁测试，不是本 Worker 新执行的结果。按该报告，Developer ID Application 数量 0、严格验签 exit 1、Gatekeeper exit 3；正式签名/export、公证/staple、升级保身份均未通过或未验，RR-16/RR-17 条件尚未满足，不能称发行通过。

远端 CI、S3 集成、部署、live、远端公证均未执行。验证报告 Owner 完成并释放；总台账由主 Agent 更新。本报告不改变 RR-09/10/11/12/13/15A 的 NATIVE_PENDING 或 RR-15B 的 EXTERNAL_PENDING。
