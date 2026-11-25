# 此 Mac 旧共享分发设置冲突处理（2026-11-25）

## 实机只读诊断

build 11 向 Grok 全局安装 progressive-disclosure 时，真实 `.agents/skills/progressive-disclosure` 目标不存在；原 Claude 原生目录已有受管安装。生产只读确认四条旧 `skill` 设置（Claude、Codex、Grok、Antigravity）均启用／订阅并固定旧 userOnly revision，新 Grok native 设置跟随修正后的 modelSelectable revision。文件摘要和 adapter 相同，调用要求不同；新 Claude 的独立目录绑定没有错误混入共享 root。未读取／输出正文或凭据、未修改生产记录。证据 `/tmp/agenthub-production-grok-owner-diagnosis-20261125.json`。

## 已实现

Grok／Codex 共享目录安装出现 `TARGET_PATH_CONFLICT` 时，客户端读取当前 native workflow 和此设备的 desired state，区分旧协议分发意图与磁盘事实。错误说明是“云端设置要求不同版本或限制”，不把不存在的文件称为已安装所有权。

Core 纯规则只提出同设备、当前 localInstance、同资产／范围／项目、已知旧 `skill` 入口的候选。不同资产同名、未知或混合入口、同共享位置的其他 native 设置，以及缺失的云端元数据均不能一键解除。当前 native binding／subscription、候选 binding／subscription、项目映射均冻结审阅快照；确认前重新读取，并核对身份、generation、目标、selector 和 membership。

界面列出数量和 Agent，只有明确确认后才对这些设备订阅执行条件 PUT：移除选中的 localInstance，保留其他 membership；剩余为空才 disabled，始终不 tombstone。不 PATCH／DELETE 全局 binding，不修改其他设备订阅，不卸载或删除任何文件。之后通过原 workflow native binding 重新执行正式安装，不能以订阅变更冒充已安装。

部分成功或响应丢失时，下一次确认从 fresh desired state 跳过已完成项；不重放已成功的 PUT。重启不自动续用旧确认，重新安装复用持久化 native binding，并仅审阅服务器仍未解除的候选。账户 epoch、操作 generation、目标参数和 attempt 均受核验，迟到读取不得继续下一项变更。确认期间快照变化时，保留已成功事实并要求重新检查尚未处理的项目。

同步收紧原 `prepareRelations`：主 native 订阅已有当前 membership 时不重写；缺少时仅追加，保留其他 membership。复用 binding 必须精确匹配资产、范围、项目、单一产品、surface 与 nativeEntry，目标漂移不能被旧 workflow 误改。

确认前每轮重新核验绑定／订阅快照；现有 API 仅对 subscription generation 做原子 CAS，不声称绑定与订阅构成跨记录原子事务。之后正式计划与 begin 再检查状态，仍有冲突则不写本机文件。全程复用现有 JSON 契约，无 DTO／Contract／fixtures 形状变更，无服务端变更或重复发布。

## 自动化通过

```bash
swift test --package-path apps/macos --scratch-path /tmp/agent-hub-cloud-ui --filter InstallationSubscriptionConflictTests
```

**7 项、0 失败**，日志 `/tmp/agenthub-legacy-model-tests.log`：审阅零 mutation、确认解除四条旧设置且保留其他 membership／全局 binding、响应丢失后跳过已提交项、部分成功后重启仅处理剩余项、generation／目标／账户变化拒绝迟到、真实 native shared 设置阻塞一键、主 native 订阅 membership 保留与远端 target drift 拒绝。

Core 纯逻辑专项 12/12 通过。完整回归：Core **256 tests、4 skipped、0 failures**，macOS **267 tests、2 skipped、0 failures**，含中文 description、原生门禁、正式安装与既有凭据保护。证据 `/tmp/agenthub-legacy-subscription-core-full.log`、`/tmp/agenthub-legacy-subscription-macos-full.log`；独立代码复核未发现剩余实质阻塞。

Universal 0.1.0 (12) 已按仓库发行脚本 archive／local verify 通过，arm64／x86_64 最低 macOS 14，沿用本机信任的临时签名，不代表 Developer ID／公证或 Gatekeeper 通过。产物 `/tmp/agenthub-archive-20261125-legacy-subscription-12/AgentHub.xcarchive/Products/Applications/AgentHub.app`；证据 `/tmp/agenthub-legacy-subscription-verify-12.log`。

## 真实隔离链路通过

命令 `NODE_ENV=test pnpm --filter @agent-hub/server exec tsx src/test/native-installation.e2e.ts --swift` 完整通过，**1 项、0 失败、82.383 秒**。日志 `/tmp/agenthub-legacy-subscription-live.log`、`/tmp/agenthub-native-install-swift.log`。

测试在随机隔离账户中创建四条旧 `skill` 固定旧 userOnly revision 的 binding，同时订阅到本次 Mac 与第二设备；本次订阅另包含其他 localInstance。Grok 新 native 安装真实返回 `TARGET_PATH_CONFLICT`，审阅四条旧设置且未确认前仍全部有效。用户明确确认后，仅移除本次 localInstance，旧订阅保留其他 membership；四条全局 Binding 与第二设备的 Binding／Subscription 均逐对象相等。随后 Grok 正式安装成功，复用已创建的 native binding；它在失败后另加入的其他 membership 也完整保留，证明 prepareRelations 没有裁剪。

原有源包修正、真实作者新版本上传、四端正式安装／自动更新／pinned／策略开关、用户本机修改保护、另一独立安装身份与退出后本机清单仍全链通过。harness binding POST 总数为 9，即原有 5 次加测试明确创建的旧 binding 4 次；resolver 没有新建 binding。测试使用独立 PostgreSQL、`agent-hub-test` S3、真实 HTTP／worker 和临时 home／project，结束已清理随机测试账户对象与临时数据库。

本记录不把隔离账户及临时目录通过替代真实用户界面验收，未改动真实用户的旧绑定、订阅、凭据或本机资产。配套 build 12 归档／安装和完整回归由主发行记录补充。

## 本机替换状态

用户回复“已退出”后，已将 `/Applications/AgentHub.app` 从 **0.1.0 (11)** 替换为 **0.1.0 (12)** 并启动。实际二进制与通过 local verify 的 Universal archive 一致；进程持续运行，已知安装、workflow、修正发布状态文件在替换前后摘要一致。证据 `/tmp/agenthub-install-legacy-subscription-12.json`。首次正常退出曾返回 macOS“用户已取消”（-128），未强制结束或替换运行中的应用包；用户正常退出后阻塞解除。

仅替换旧应用包，没有备份旧包或删除 AppSupport、设备身份、已有 Claude 文件、baseline、清单及恢复资料。没有为交付而操作用户真实凭据，也没有代用户确认解除真实旧订阅。生产服务继续为 deec3c9，本轮无服务端或 JSON 契约变化。

本机 build 12 安装／启动已通过；用户尚未确认新版中的旧设置解除和真实 Grok 目录安装结果。隔离完整链路通过不能替代该实机验收。用户未授予辅助功能权限，不再申请或声称界面自动点击通过；真实 Agent 加载／执行、双物理 Mac、macOS 14、Developer ID／公证仍未验收。
