# 正式原生 Skill 安装：服务端、契约与真实链路

日期：2026-11-25。产品依据：根 AGENTS.md 与 `docs/product-core-workflow.md` 中用户确认的正式安装／更新目标。本记录区分协议实现、自动化、隔离真实服务链路和生产部署。

## 已实现的协议

- PAT `GET /api/v1/installation-readiness`：`protocolVersion=1`、`adapterVersion`、`exactRevisionCompile`、`nativeSkillEntry`、`nativeSkillTargets`。每个目标包含 product、scope、logicalRoot、deploymentEnabled、profileVersion。响应为 no-store；profileVersion 是服务器编译器已验证的证据版本，不证明当前电脑的 Agent 程序或运行时版本。客户端安装前核验；旧服务端 404 时停止并提示升级，不能先创建绑定／订阅再声称可以安装。
- `POST /api/v1/assets/:id/revisions/:revisionId/compile` 编译明确指定的版本，验证当前账户和 asset/revision 归属，复用 Job 响应；不把固定旧版本换成当前 Head。原 `POST /assets/:id/compile` 保留。
- 新增 `claudeUserSkills`、`claudeProjectSkills`、`antigravityUserSkills` 三种逻辑根，服务器生成 `replaceManagedDirectory`。原 Claude link 与 Antigravity manifest 逻辑根及操作语义保留；未把旧槽位偷偷改成直接目录。
- Codex／Grok 全局和项目、Antigravity 项目继续用 `agentsUserSkills`／`agentsProjectSkills`。Antigravity 全局的真实读取证据依赖 skills.json 父目录引用；正式 Core 安装器负责目录包和受保护 manifest 处理，不能只写目录便宣称默认可读取。
- 原生 Skill 仍经过既有四产品编译器能力门禁和跨读取者语义校验；没有打开 Command、Rule 或 Prompt。客户端 profile 可以如实提交本机 version=unknown、runtimeVerified=false，不能伪造本机 Agent 运行结果。
- DTO 公共入口、共享 JSON fixtures、Swift Contract 已同步。新增 readiness 响应保留未知 product/scope/root 字符串；调用方必须明确核准目标，不能将未知值当成支持。
- 服务器继续只接收 logicalRoot／相对路径、opaque IDs 和摘要；本机绝对路径与 shell 不进入计划。无需数据库 schema／迁移变更，复用现有关系、任务与计划表。
- readiness v1 明确声明 `nativeSkillEntry="native-skill-directory"`。新标签只按产品／范围映射实际 native root，使 Claude 独立副本、AGY 全局独立目录不再成为 Grok／Codex 共享组 owner；旧标签保留原 shared/link/manifest 语义。真实 PG 新增同资产／设备三个位置固定不同 revision 且互不冲突、旧共享 owner 冲突仍拒绝的回归。

## 实际 artifact wire format

真实 worker 对 Skill 返回 UTF-8 JSON envelope：

```json
{"layout":"tree","files":{"SKILL.md":"...","references/note.txt":"..."}}
```

Skill 输出含 slug/包内路径，打包时剥离 slug/前缀；包内文件是同一安装包，不拆成多个资产。该 wire format 是文本资源映射。内容 digest 为：按路径排序，逐行 `path + " " + sha256(UTF8 text)`，以换行连接后再 SHA-256；不是 JSON envelope 的 wire hash。`GET /api/v1/artifacts/:artifactId/download` 返回冻结 artifactId/revisionId/digest/url/expiresAt，客户端不改用 revision latest 下载。

## 自动化结果

- DTO：155/155；compiler：48/48，包含原中文 description 回归。
- Swift Contract：20/20，包含三种 native root 的已知枚举和 legacy 根区分。
- HubAPIClient：16/16，包含精确旧版本 compile path、readiness 认证和未知目标保留。
- server typecheck 通过。
- server artifact／计划／原生 readiness 专项：37/37；原生真实 PG 专项 9/9，覆盖 PAT/no-store、旧 revision 不换 Head、属主／asset 约束以及六种产品／范围的 native plan + HTTP begin。
- 最终完整 server 回归显式枚举 20 个 `*.test.ts`，排除 `upload.integration.test.ts`，93/93 通过。真实存储使用专用 harness，不让普通无存储密钥测试意外访问桶。

首次完整真实客户端链路发现实际跨语言问题：Swift 的大写 UUID 经 PostgreSQL uuid 列转小写，以及 PostgreSQL uuid[] 订阅数组也返回小写，与原始大写计划请求比较不等，使项目计划找不到 owner。已在 planDigest 前规范化请求 UUID，规范化订阅请求 localInstanceIds，并在 owner 比较时按 UUID 大小写等价处理；不放宽 user/device/project 归属。客户端同步修正生成和已持久 intent。真实 PG 回归专门使用大写项目 localInstanceId，核实订阅返回小写并仍可生成及 begin 一致计划。

## 已通过的真实服务链路

`apps/server/src/test/native-installation.e2e.ts` 是显式执行的隔离 harness，不被生产 server 或普通 Vitest 引入。生产 TypeScript 构建明确排除 `*.e2e.ts`，harness 不进入运行镜像的 dist。它使用：

- 本机临时 PostgreSQL 容器，镜像固定为已安装 postgres:16-alpine 的实际 image ID；仅绑定 loopback 随机端口，库／用户严格为 agent_hub_test／agent_hub_test_user。
- 已通过 HeadBucket 的真实 `agent-hub-test` 测试桶；不是生产桶，也不是伪造 S3 transport。凭据只从已忽略的测试环境加载，不打印。
- 随机测试账户、内存随机密码；密码／PAT 不写参数或文件。Swift 子进程只接收所需测试凭据环境变量，不继承服务端 PG／S3 secrets。
- 真正 Fastify loopback HTTP → 预签名 PUT 上传 Skill tar → 独立的正式 worker 进程验证发布／编译 → 精确 artifact ticket → 真正 S3 GET → 重算内容 digest。

上述服务链路已经通过。日志 `/tmp/agenthub-native-server-e2e.log`。最终 `--swift` 也已通过，1 个完整 Live XCTest、0 失败，运行 71.457 秒，包含：

- Claude、Grok、Antigravity 全局和 Codex 项目四份正式安装，实际写入临时 Home／项目；Antigravity manifest 文件实际存在。
- 创建 binding 成功后，harness 对该随机账户首次 subscription PUT 注入一次 503；重试复用同一 binding ID，创建请求总数仍为四个目标加第二设备，共 5 次。
- 同资产不同 native 位置允许不同策略：真实关闭 Grok 自动更新、云端固定其当前版本、本机持久化关闭；发布 v2 后其他位置更新而该位置留旧；再真实启用跟随最新并更新。
- Codex 项目固定原 revision，不随 v2/v3 Head 推进；重建 model 后从正式 Core 记录及文件重新确认安装数量。
- 在临时 Claude 目录制造用户外部修改，发布 v3 后保留这些 bytes，不覆盖；其他未修改的自动更新目标正常推进。
- 第二个独立 device、独立临时 Home、同一测试账户／资产再次安装，不影响第一设备的修改和固定版本。
- 正式 receipt 真实 HTTP 上报成功，durable 与内存 receiptPending 均清除；退出后文件和记录保留，但管理权限关闭。

最终日志 `/tmp/agenthub-native-install-e2e.log`、`/tmp/agenthub-native-install-swift.log`。harness 输出精确清理完成；随后 `docker ps -a --filter name=agenthub-install-e2e-` 没有残留容器。未使用 fixture/debug 文件写入入口，Swift 测试调用正式 InstallationModel → Core installer，HTTP、worker、S3 和落盘都是实际资源。此结果仍不表示真实用户凭据登录或 Agent 执行 Skill 资源已验证，也不表示生产服务已发布。

harness 只删除本轮随机测试 user 的 `accounts/<id>/` 与 `staging/<id>/` 对象，并删除该账户、停止自身 worker／HTTP 服务、销毁自身临时 PG 容器；不 TRUNCATE 共享测试库，不碰真实账户／关系／用户 Agent 目录。

复现命令：

```bash
# 需要安全测试桶真实密钥；没有时不要运行。
NODE_ENV=test pnpm --filter @agent-hub/server exec tsx src/test/native-installation.e2e.ts
# 同时调用正式 Swift 安装器，目标只在临时 Home／项目。
NODE_ENV=test pnpm --filter @agent-hub/server exec tsx src/test/native-installation.e2e.ts --swift
```

`--swift` 仅在 harness 的随机测试账户上注入一次 subscription PUT 503，验证创建成功后重试订阅时复用 binding ID；不把故障注入加入生产 API。

## 生产发布状态及兼容

本轮未发布生产服务端。实际安装应用配置的服务 `https://hub.aimo.plus`，父 agent 的匿名只读检查得到 readiness 404，故尚未具备本协议；隔离 HTTP 测试不能作为生产服务已更新的证据。

生产发布需要包含本轮 DTO/compiler/server 构建的同一镜像；现有迁移／API／worker 三服务仍使用仓库 Compose 流程。没有新增数据库迁移，不重建既有绑定／订阅或凭据。旧客户端原 API 保留；新客户端在 readiness 不支持时保留本机浏览与既有文件，显式提示升级服务端。

父 agent 尝试标准 `docker build -f apps/server/Dockerfile ...` 时，固定 `node:22.22.1-bookworm-slim` 基础镜像的 Docker Hub 匿名 token 请求网络超时，镜像构建尚未通过；不把本机 TypeScript 构建／测试替代镜像验证，也不在未授权时部署生产。


## 后续生产发布（2026-11-25）

用户随后授权“好的 部署吧”，配套代码已提交并发布为 `5ed9479`。API／worker 同镜像，生产健康／协议／只读对象存储检查通过，既有记录摘要和迁移数量不变。此前“未发布／readiness 404”属于本页测试完成时的历史状态，现已由[生产发布记录](production-installation-release-2026-11-25.md)更新；它仍不等于真实用户 GUI 安装验收。
