# 运行

本文说明本地 API、生产 Compose 和 macOS 应用怎么启动。应用没有 Developer ID，也没有公证。交给用户时，引导对方在 Finder 或「系统设置 → 隐私与安全性」里打开这一份应用。不要把这次运行说成已签名或已公证。

## 本地 API

本地 API 只读 `apps/server/.env`。`NODE_ENV=development` 时，进程先读 `apps/server/.env.development`，再读 `apps/server/.env`；已在环境里的变量不会被文件覆盖。仓库根 `.env` 不给本地 API 用。

变量名见 `apps/server/.env.example`。开发和测试只能使用库 `agent_hub_test`、用户 `agent_hub_test_user` 和桶 `agent-hub-test`。不要把生产库或 Inwit 的库、桶写进这个文件，也不要提交 `.env`。

本机默认 Node 可能不是项目版本。安装和启动用 `.node-version` 里的 Node 22.22.1：

```bash
fnm exec --using=22.22.1 -- pnpm install --frozen-lockfile
cp apps/server/.env.example apps/server/.env
fnm exec --using=22.22.1 -- pnpm --filter @agent-hub/server migrate
fnm exec --using=22.22.1 -- pnpm --filter @agent-hub/server dev
```

默认监听 `127.0.0.1:3040`。首次账户用 `INIT_ACCOUNT_DISPLAY_NAME` 和至少 8 位的 `INIT_ACCOUNT_PASSWORD`，再执行 `pnpm --filter @agent-hub/server init-account`。worker 是单独进程：`pnpm --filter @agent-hub/server worker`。

`NODE_ENV=test` 时只读 `apps/server/.env.test`，不读仓库根 `.env.test`，也不回退到 `apps/server/.env`。服务端测试没有跳过数据库的路径；库不可达时集成测试失败，整次 `vitest` 失败。上传集成测试在 `apps/server/src/test/upload.integration.test.ts`，会访问 `agent-hub-test`。没有该桶的密钥时不要跑这个文件。

## 生产 Compose

生产配置用仓库根 `.env`，由 `docker-compose.prod.yml` 的 `env_file` 注入。从 `.env.production.example` 复制后再填值。变量名见该文件，也与 `apps/server/.env.example` 同一组。生产必须使用库 `agent_hub_prod` 和桶 `agent-hub-prod`，不能指向 `agent_hub_test` 或 `agent-hub-test`。

Compose 里只有三个服务，不内置 Postgres、MinIO 或其他存储。数据库和对象存储都在外部。三个服务使用同一 GHCR 镜像和同一个 tag 或 digest：

| 服务 | 命令 |
|---|---|
| `agent-hub-migrate` | `node dist/db/migrate.js` |
| `agent-hub-server` | `node dist/index.js` |
| `agent-hub-worker` | `node dist/worker.js` |

API 容器监听 3040。生产主机把它发布在 13013，这是已经转到应用机的公网端口；容器内端口仍是 3040。不要改成 3020 或 13006。迁移任务退出成功后才启动 API 和 worker。镜像工作目录是 `/app/apps/server`，里面有 dto、compiler、server 的构建产物和 `drizzle` 迁移 SQL，没有 macOS 应用。

推送到 `main` 时，GitHub Actions 构建 `linux/amd64` 镜像并推到 `ghcr.io/ximing/agent-hub-server`，默认分支同时打上 `stable`。生产机只拉取这个镜像，不在服务器上用源码构建。下面的命令只在本机检查 Dockerfile，不代替发布：

```bash
docker build -f apps/server/Dockerfile -t agent-hub-server:local .
```

本地镜像同样用换 command 的方式跑迁移、API 和 worker。没有填好的根 `.env` 时不要对生产依赖执行 `docker compose up`。

## macOS 开发运行

最低系统是 macOS 14。开发运行命令是：

```bash
swift run --package-path apps/macos
```

默认 API 是 `http://127.0.0.1:3040`，可用 `AGENT_HUB_BASE_URL` 覆盖。`swift run` 和 `archive --unsigned` 都是未公证应用。macOS 拦截时，按住 Control 点应用并选择「打开」，或在「系统设置 → 隐私与安全性」里点「仍要打开」。不要把这次运行记成已签名或已公证。
