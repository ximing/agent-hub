# 云端资产、正式安装与自动更新：实施记录

2026-11-25。依据用户确认“按照新目标来”和[产品主线](../../../product-core-workflow.md)。本页取代 build 4–8 只读阶段关于“没有正式安装入口”的现状描述，不覆盖其真实钥匙串及只读盘点证据。

## 已实现

- 默认进入服务端资产库，主导航收敛为资产库、已安装、设置。项目／设备／Profile／绑定／计划表单不再作为日常操作步骤；Skill 详情直接提供“安装”。
- 安装只选择 Agent、全局或项目及是否自动更新。全局使用已确认的原生位置；新项目选择一次目录并记住。电脑身份、必要服务端关系由应用维护；路径留在本机。
- 新 `ManagedAssetInstaller` 和强类型 `DeploymentCore.apply(request:)` 使用经过 frozen plan、精确 artifact ticket 和摘要校验的原生 Skill 载荷；不经过 fixture/debug 写盘入口。旧无载荷 CLI `deploy apply` 继续拒绝写入。
- 本机记录带服务／账户／设备／安装身份、目标、版本、文件摘要及文件身份。真实文件及记录提交后才显示安装完成；缺失、用户修改、权限故障分别显示。未登录可读本机记录和本机两个盘点视角。
- 运行中的应用定期检查服务端版本，按每份安装的开关更新或固定版本；网络／编译失败保留原文件。退出应用期间不运行更新任务，下次打开补检查。
- WorkflowIntent 记录可靠阶段：创建绑定后订阅失败只补订阅；落盘后回执失败只补回执；会话切换撤销尚未提交的写入授权。已经开始的原子提交仍归属原账户，不能发布到新账户状态。
- Claude 原生目录、Codex/Grok 共享入口及 Antigravity 项目／全局 manifest 适配分别处理。共享入口披露潜在其他读取者；不因为名称或摘要相同接管已有目标，也不伪造第二实体。
- Command、Rule 等仍遵守已验证的原生类型门禁，未开放的安装明确说明原因；云端内容管理继续保留。

## 安全与恢复

正式安装授权独立于只读 inventory。服务器不能提供任意绝对路径；目录组件不跟随用户软链接。首次拒绝接管已有同名目录；更新验证本服务／账户／设备／安装归属、目录和文件身份、完整文件集合及摘要。锁、stage、条件提交、原对象保全和恢复日志继续生效；不删除已有 baseline 或用户资产。

自动化使用临时 home／项目目录和隔离测试账户，不在真实用户目录种样本，不操作真实用户凭据。真实对象存储仅使用 `agent-hub-test`，精确清理本次随机测试用户前缀；worker 在独立临时测试数据库运行，不能消费共享测试库的其他工作。

## 自动化证据

最终稳定版本的验证结果如下，全部 0 失败；显式 live 条件跳过与实际 opt-in 结果分别记录。

| 验证层 | 结果 | 证据 |
|---|---|---|
| AgentHubCore 全包 | 236 项：232 通过、4 个显式 live 默认跳过 | `/tmp/agent-hub-managed-core-all.log` |
| 正式安装生产路径专项 | 15/15，通过且无跳过；包括四产品 × 全局／项目 8 个子样本 | 同上；不调用 fixture/debug 入口 |
| 新安装记录与盘点衔接 | 2/2；重启发现项目、同名独立副本、同快照、来源按路径及 inode 关联、暂存不计数、记录无文件不计数、损坏记录不阻塞 | `/tmp/agenthub-managed-inventory-test.log` |
| macOS 全包 | 248 项：246 通过、2 个显式 live 默认跳过 | `/tmp/agenthub-new-workflow-app-test.log` |
| Swift Contract／CLI／FileBackend | 20/20、25/25、25/25 | `/tmp/agenthub-new-goal-*-test.log` |
| DTO／compiler | 155/155、48/48；中文 description 回归保留 | 服务端记录见下方 |
| server | 明确列出 20 文件，93/93；排除 `upload.integration.test.ts` | [服务端专项记录](macos-native-installation-server.md) |
| 发行工具 | 9/9 | `python3 -m unittest discover -s tools/macos-release -p 'test_*.py' -v` |

独立 opt-in 真实链路 **1/1 通过，71.457 秒**：真实 loopback HTTP、临时独立 PostgreSQL、真正 `agent-hub-test` S3 预签名上传／下载、独立正式 worker、生产 InstallationModel 和 Core installer 在临时 home／项目落盘。覆盖 Claude／Grok／Antigravity 全局（含 manifest）、Codex 项目、同一全局范围的独立原生副本分别固定／跟随版本、实际更新开关 PATCH 与持久本机开关、v2/v3 更新、用户修改保全、第二设备身份、退出保留记录与文件、内存及 durable receiptPending 全部清零。首次订阅 503 仅重试 PUT，5 个目标总计 5 次 Binding POST，无重复创建。

这是真实 HTTP／存储／文件系统验证，目标是临时 home 和项目，不能写成用户真实 Agent 默认目录已安装或运行通过。日志：`/tmp/agenthub-native-install-e2e.log`、`/tmp/agenthub-native-install-swift.log`；测试对象、隔离账户、临时数据库容器已精确清理。复现：

```bash
NODE_ENV=test pnpm --filter @agent-hub/server exec tsx src/test/native-installation.e2e.ts --swift
```

两项实际集成问题已修复并回归：Swift 随机 UUID 大写与 PostgreSQL uuid／uuid[] 规范小写造成项目 owner 查找失败；旧共享布局把 Claude／AGY 独立副本绑定错误纳入共享目录 owner。新 `native-skill-directory` 标签按原生物理位置分组，旧标签继续保留旧语义。

细分证据：[客户端正式安装](macos-production-installation.md)、[服务端与真实链路](macos-native-installation-server.md)。

## 实际应用与待验条件

- 用户本次不授予辅助功能／屏幕录制权限，因此真实界面点击、键盘与读屏验收保持未完成；不再次请求权限，不用模拟界面结果替代。
- 当前配置的实际服务 `https://hub.aimo.plus` 对新增 readiness 端点匿名 GET 返回 404 / NOT_FOUND。尚未发布本次服务端变更，不能把测试服务成功写成线上安装通过。客户端在任何安装关系变更前检查 readiness，并明确提示升级服务端。
- 本地服务端镜像构建暂被 Docker Hub `auth.docker.io` 匿名 token 请求超时阻止；没有更换浮动或不明来源基础镜像。源码 typecheck／服务集成验证与容器发布是不同证据。
- 两个隔离设备身份和临时 home 的验证不等于两台物理 Mac；macOS 14、四个真实 Agent 当前版本运行／重载验收、Developer ID 签名及公证仍需各自完成。

## 本机发行与启动

- 从实际安装的 **0.1.0 (8)** 递增为 **0.1.0 (9)**，通过仓库 `release.py archive --unsigned --architectures universal` 与独立 `verify --stage local`；归档含 arm64／x86_64。状态为 `USER_TRUST_READY`，不是 Developer ID 签名、公证或 Gatekeeper 分发验收。
- 归档：`/tmp/agenthub-archive-20261125-core-workflow-9/AgentHub.xcarchive`；校验：`/tmp/agenthub-inspect-20261125-core-workflow-9`。
- 正常请求退出旧应用、确认进程消失后，只替换 **`/Applications/AgentHub.app`**；按用户指示未备份旧应用包。未删除应用数据、设备身份、本机映射、任何用户资产、baseline、清单或恢复日志。
- 安装后正常 `open` 启动，进程存活；installed executable 与 archive SHA-256 一致。核对的自有状态文件前后摘要全部相同，证据 `/tmp/agenthub-install-core-workflow-9.json`。只读确认新导航迁移键为 1、默认技术检查器关闭、真实 bundle build 为 9，证明启动配置执行，不能替代界面点击验收。
- 5 秒实机 `sample` 的主线程 462 次均处于 AppKit 事件循环等待；无主线程扫描、存储或 Security 阻塞帧。证据 `/tmp/agenthub-build9-idle-sample.txt`。本次未复现用户描述的间歇卡死，不将这一窗口的空闲采样宣称为全部卡死已解决。

当前交付状态：**本机代码、自动化、真实隔离服务／文件链路、归档与安装启动已完成；生产服务发布和真实 GUI／Agent 运行验收未完成。**



## 后续生产发布（2026-11-25）

用户在上述本机交付后明确授权发布。配套 API／worker 已发布 **5ed9479**；CI 和镜像构建通过，生产服务 healthy、对象存储只读检查通过、既有数据基线不变。上文 readiness 404 和本机镜像网络阻断描述的是发布前状态，已经由此次生产发布解除。完整证据和仍未验收的条件见[生产发布记录](production-installation-release-2026-11-25.md)。
