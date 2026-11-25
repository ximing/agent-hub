# 2026-11-25 生产发布：Skill 安装与自动更新协议

用户在本机 build 9 交付后明确授权“好的 部署吧”。本次仅提交并发布配套服务端及必要 JSON 契约闭包；原有 GUI、Keychain、inventory、安装器等本机工作包改动完整保留在工作区，未 reset 或混入服务器镜像。

## 发布版本及构建

- 服务：`https://hub.aimo.plus`。
- 提交：[5ed9479c040bbdf09cf8f31811319d5bcd986d80](https://github.com/ximing/agent-hub/commit/5ed9479c040bbdf09cf8f31811319d5bcd986d80)。44 个文件：server 14、compiler 3、dto 6、Swift Contract 5、Core 枚举兼容 2、共享 fixtures 14。
- [CI 45566856662](https://github.com/ximing/agent-hub/actions/runs/45566856662)：DTO／compiler、server、全部 Swift 包通过；缺测试桶 secrets 的 S3 CI 按守卫跳过。本地此前独立真实测试 S3 链路结果仍单独保留。
- [镜像构建 45566856700](https://github.com/ximing/agent-hub/actions/runs/45566856700)：成功。GitHub runner 构建解决了本机 Docker Hub 连接超时；未更换基础镜像或依赖版本。
- 镜像：`ghcr.io/ximing/agent-hub-server:5ed9479`（linux/amd64）。不可变 digest：`sha256:4af4a88c56ed518cc68bbfadd4e4f10fc94deac33eb5548eb3dac3da30731959`。
- API／worker／migrate 实际镜像 ID 均为 `sha256:9fc8457a587f5afb864bedac1f8543d76b1f3469c619806fd94b4b65b802e130`，revision label 均与上述完整提交一致。

## 实际生产操作

生产目录 `/root/apps/agent-hub`，沿用现有 `docker-compose.prod.yml` 与 `.env`，端口继续为宿主机 13013／容器 3040。不修改入口反代、账户、认证参数、数据库或桶配置；`.env` 权限仍为 0600。

使用 `AGENT_HUB_IMAGE_TAG=5ed9479 docker compose -f docker-compose.prod.yml up -d --pull never` 切换固定版本。迁移任务正常退出 0；API health 为 healthy，worker running，两者 restart count 均为 0。新容器最近 200 条日志中结构化 error／fatal 计数为 0。本次没有 schema／Drizzle SQL／锁文件或依赖变更，迁移记录部署前后均为 4 条。

旧版本 revision 为 `51292624335f970b0b87f37802395236547265f1`，镜像 ID 为 `sha256:927dc06d197193ea3b4ce3d4a3f304d34c8d2f33316d1faa56cf414247854375`。生产机保留本地 tag `ghcr.io/ximing/agent-hub-server:rollback-20261125-5129262`；没有清理旧镜像、基线或恢复数据。回滚时使用该 tag 并 `--pull never`，避免拉回 stable 的新镜像。

## 生产验证已通过

| 检查 | 结果 | 实际证据边界 |
|---|---|---|
| 公网 `GET /health` | 200 | HTTPS 入口正常 |
| 公网安装 readiness | 无凭据 401，替代旧 404 | 新路由已上线，鉴权仍生效 |
| 公网绑定列表 | 无凭据 401 | 新路由已上线，未读取账户绑定 |
| 公网精确 revision compile | 无凭据 401 | 新路由存在；未创建生产编译任务 |
| 公网 OIDC status | 200 | 现有统一登录入口保留 |
| 运行中容器正式 readiness 实现 | protocolVersion 1、exactRevisionCompile true、nativeSkillEntry `native-skill-directory`，8 个产品／scope 目标全部开放 Skill | 读取实际运行镜像的正式纯函数；不等于用户登录态 HTTP 验收或实际 Agent runtime 验证 |
| 生产对象存储 | `agent-hub-prod` HeadBucket 200 | 只读检查连通与授权，不上传／下载用户资产正文 |
| 数据保全 | 下列既有记录数量和 ID 集合摘要均未变 | 同一 read-only repeatable-read 事务内比较；不读取正文或凭据 |

数据基线：users 2、assets 1、revisions 1、devices 2、bindings 4、device_subscriptions 4。部署前后没有 pending／running job；原有 failed job 1 条仍保留，未为了验收重新执行或清除。

证据在本机：`/tmp/agenthub-production-before-20261125.json`、`/tmp/agenthub-production-after-20261125.json`、`/tmp/agenthub-production-protocol-20261125.json`、`/tmp/agenthub-production-public-probes-20261125.json`、`/tmp/agenthub-production-rollout-20261125.log`。这些记录不含令牌、密码、资产正文或用户资产绝对路径。

## 仍未验收

本机客户端保持 `/Applications/AgentHub.app` **0.1.0 (9)**。接口升级后可使用同一服务地址；未要求重新注册电脑，未改动真实用户凭据或本机资产。

用户未授予界面控制权限，真实账户 GUI 安装／重试登录仍未验收，不能把本页路由／容器检查称作 GUI 安装通过。四个真实 Agent 当前版本的加载／执行、双物理 Mac、macOS 14、Developer ID／公证也没有因此获得新结论。

真实 HTTP／worker／测试 S3／生产 Core 在临时 Home 的完整安装更新测试见[客户端安装记录](macos-production-installation.md)、[服务端验证](macos-native-installation-server.md)。本次提交保留了服务端 harness；其 `--swift` 选项需要当前工作区尚未提交的客户端工作包，不能声称仅 clean checkout 本次服务端提交即可复现 Swift live 测试。服务端默认模式和 CI 不依赖该客户端工作包。
