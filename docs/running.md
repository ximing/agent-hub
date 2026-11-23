# 运行

本文说明本地 API、生产 Compose 和 macOS 开发进程怎么启动。当前没有签名证书，没有公证，也没有可分发的 DMG。`swift run` 出来的进程不是已签名应用，不能把它说成已签名或已公证。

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

API 容器监听 3040，并映射到主机 3040。不要改成 3020 或 13006。迁移任务退出成功后才启动 API 和 worker。镜像工作目录是 `/app/apps/server`，里面有 dto、compiler、server 的构建产物和 `drizzle` 迁移 SQL，没有 macOS 应用。

本文件不在用户的生产机器上执行 pull 或 up，CI 也不推镜像。镜像尚未发布时，下面的构建只在当前构建机验证 Dockerfile：

```bash
docker build -f apps/server/Dockerfile -t agent-hub-server:local .
```

本地镜像同样用换 command 的方式跑迁移、API 和 worker。没有填好的根 `.env` 时不要对生产依赖执行 `docker compose up`。

## macOS 开发运行

最低系统是 macOS 14。开发运行命令是：

```bash
swift run --package-path apps/macos
```

默认 API 是 `http://127.0.0.1:3040`，可用 `AGENT_HUB_BASE_URL` 覆盖。这只启动未签名的开发进程。没有 Developer ID，没有 Hardened Runtime 公证，没有登录项 helper 发行包，也没有公证过的 DMG。不要把这次开发运行记成签名或公证已通过。
