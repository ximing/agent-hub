# 2026-11-25 发布：8f0690c 服务与本机 0.1.0 (13)

运行中的服务镜像和本机应用都来自 `8f0690c627c89ca15871a21787e464841cc6fe65`。本记录是该提交之后的说明，不改变已部署的镜像或已安装的应用。

## 代码提交

推送到 `origin/main`，范围 `deec3c9..8f0690c`：

| 提交 | 说明 |
| --- | --- |
| `2b893912320915c7fa162b84dd54c6bb8fbfad56` | 正式安装已验证的原生 Skill，以及凭据、本机清单、调用语义修复和测试 |
| `5439eff9f1095d996809b90aded9d523a765e5d2` | 归档历史文档，并使现行文档与安装器一致 |
| `8f0690c627c89ca15871a21787e464841cc6fe65` | 增加渐进式仓库指令。这是镜像和本机 Archive 对应的树 |

没有 schema 或 `apps/server/drizzle` SQL 变更。编译器 `deploymentEnabled` 的行为没有放宽。

## 检查

沿用未再变化的源码检查：`/tmp/agent-hub-node-verify.log`、`/tmp/agent-hub-server-vitest.log`（排除 `upload.integration.test.ts` 后 20 个文件、96 项通过）、`/tmp/agent-hub-swift-verify.log`。本轮补跑：

| 检查 | 结果 |
| --- | --- |
| Swift Contract | 20 项，0 失败 |
| FileBackend | 25 项，0 失败 |
| `tools/macos-release` 单测 | 9 项通过 |
| `release.py preflight` | `LOCAL_PREFLIGHT_ONLY`，Developer ID Application 身份 0 |
| `release.py archive --unsigned` | `USER_TRUST_READY`，输出 `/tmp/agenthub-archive-20261125-13` |
| `release.py verify --stage local` | 通过。`distributable=false`，`notarized=false`，`developer_id=false`，签名种类 `adhoc`，Gatekeeper exit 3，原因 `no usable signature` |

跳过：无测试桶密钥，不跑 `upload.integration.test.ts`。Core 跳过真实 Keychain 两项和真实目录清单两项。macOS 跳过未启用 harness 的真实 HTTP／S3 安装测试，以及需要 `AGENT_HUB_LIVE=1` 的 3040 视图测试。没有上传 Apple，没有做真实账户的界面安装。

## 镜像与生产

- [CI 45594226311](https://github.com/ximing/agent-hub/actions/runs/45594226311) 成功。
- [镜像构建 45594226091](https://github.com/ximing/agent-hub/actions/runs/45594226091) 成功。
- 标签 `ghcr.io/ximing/agent-hub-server:8f0690c`。digest `sha256:d11de2e2c25ab8e0da0c311219701b04242a37692d91899130823feaf476f3e2`。镜像 ID `sha256:6a6785f8efa71b2621eed6e77c1468be9c97a2826997a6e86bb106ef734a6fba`。label `org.opencontainers.image.revision` 为完整提交 `8f0690c627c89ca15871a21787e464841cc6fe65`。
- 同一构建还给 `main`、`stable`、`latest` 打了标签。生产切换使用固定短 SHA，并加 `--pull never`，没有用浮动标签。

切换前运行版本是 `deec3c9d262b75c06bfad382e7698881b0838743`，镜像 ID `sha256:94258342ef2edc4b24a8d5e27d170aaf595d0f30d28e146b2756c3a06ddc5308`。生产机保留本地回滚标签 `ghcr.io/ximing/agent-hub-server:rollback-20261125-deec3c9`。没有删除旧镜像，没有改 `.env`、账户、反代、数据库或桶。

目录 `/root/apps/agent-hub`。顺序是停止旧 worker、单独运行 migrate 并得到退出码 0（日志为 migrations applied），再启动 API 与 worker。三个容器的 revision 都是上述完整提交。API health 为 healthy，worker 为 running，migrate 退出码 0，API 与 worker 的 restart count 都是 0，启动时间 `2026-11-25T10:30:24Z`。

运行配置守卫：`NODE_ENV=production`，数据库 `agent_hub_prod`，桶 `agent-hub-prod`，数据库用户不是测试用户，主机、用户、库名和桶名都不含 `inwit`。只读计数在切换前后相同：users 2、assets 1、revisions 2、devices 2、bindings 6、device_subscriptions 6、jobs failed 1 与 succeeded 11、drizzle migrations 4。没有写用户业务数据，也没有重跑对象存储读写。

公网 `https://hub.aimo.plus` 与宿主机 `13013`：

| 请求 | 结果 |
| --- | --- |
| `GET /health` | 200 `{"ok":true}` |
| `GET /health/ready` | 200 `{"ok":true}` |
| `GET /api/v1/installation-readiness` 无凭据 | 401 |
| `GET /api/v1/bindings` 无凭据 | 401 |
| `POST` 空 UUID 的 revision compile 无凭据 | 401 |
| `GET /api/v1/auth/oidc/status` | 200 `{"enabled":true}` |

## 本机应用

替换前是 `/Applications/AgentHub.app` 0.1.0 (12)，进程正常退出。完整备份在 `/tmp/agenthub-app-backup-20261125-build12/AgentHub.app`，二进制 sha256 `75c8aba50eee86627915d33e33968263673a761a2053d7bfa1068c82b6b79759`。没有删除 Application Support、Keychain、安装记录或 Agent 资产，也没有清除 quarantine。

安装后 bundle ID `com.ximing.agenthub`，版本 0.1.0，build 13。二进制 sha256 `df580422ab2b9dd4ecabedd5a06127ac40f3d390f0a02370f4120d57f33481c6`，与 Archive 产物一致。`codesign` 显示 adhoc、linker-signed，TeamIdentifier 未设置，资源未封装。进程 pid 93315 的可执行文件就是 `/Applications/AgentHub.app/Contents/MacOS/AgentHub`，启动后保持同一 pid，检查时已运行约 49 秒。它没有 Developer ID，也没有公证。
