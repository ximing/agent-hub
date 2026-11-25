# 2026-11-25 Skill 安装调用方式修复

## 实际问题及定位

用户在本机 0.1.0 (9) 中将 progressive-disclosure 安装到 Claude 全局目录，收到 `CROSS_READER_SEMANTIC_GAP`。生产只读诊断确认其旧 revision 的 `requiredSemantics.invocation` 为 `userOnly`，但根 SKILL.md 没有 `disable-model-invocation: true` 声明。检查仅返回类型、调用要求和声明是否存在，没有输出正文、令牌或修改生产记录。

根因是 Swift Skill 导入和新建默认值复用了 Command 的 `userOnly`，将普通 Skill 额外标成只允许手动调用。服务端对此要求缺少可验证的表达，拒绝安装是保守边界；不能通过放宽所有读取者、伪造证据或静默修改旧版本解决。

## 已实现

- Core 的 `SkillInvocationSemantics` 按原生 SKILL.md 声明生成要求：缺省或 false 为 `modelSelectable`，显式 true 保留 `userOnly`。损坏／重复元数据拒绝推断。新建和导入共用这一规则，Command 默认值不变。
- 旧版本只产生修正建议，不自动写回。安装失败后可选择“修正并安装…”，明确确认会允许模型选用、保存新版本，以及跟随最新版本的安装将收到修正。
- 修正通过正式 source upload、真实 worker 和 base Head 条件发布不可变新版本；只改变调用要求，保留原文件内容、清单、其他要求及扩展。源包编码保留脚本 executable 元数据。无法无损重建的源包拒绝处理。
- 上传中断可重新上传；finalize 结果不确定时沿用同一次发布继续核实，避免重复版本。仅服务端明确返回 expired／failed 才重建上传会话，validating／published 继续核实原发布。Head 已变化则不覆盖；账户切换撤销迟到操作。新版本确认后才进入正式编译、计划、安装、记录及回执。
- 源包归档及校验在后台准备；返回后复核账户和安装尝试，防止大包阻塞界面或迟到提案出现于其他安装。
- 界面显示中文原因和明确操作。服务端将未验证要求报告为 `unknown`，不再声称已有不支持证据；显式 `userOnly` 仍拒绝，安装能力门禁没有放宽。
- 不自动修正用户真实资产，不修改凭据、设备身份、已有安装或其他电脑的固定版本。

## 自动化通过

| 验证 | 结果及范围 |
|---|---|
| AgentHubCore 全套 | 244 tests，4 skipped，0 failures；含声明推断、旧版本建议、正文和其他要求保留、Ustar 模式、上传 state 请求身份、中文 description 及正式安装安全回归 |
| macOS 全套 | 255 tests，2 skipped，0 failures；含作者默认值、显式修正、上传／发布重试、Head 冲突及账户切换 |
| 服务端 PostgreSQL 与计划逻辑 | 26 tests，0 failures；普通 Claude Skill 的 plan + begin 成功，显式 userOnly 409 且不插入 plan／attempt |
| 发行脚本 | 9 tests，全部通过 |
| 服务端 CI／镜像 | deec3c9 的 CI 45572330332 和镜像构建 45572330320 均成功 |

本机日志：`/tmp/agenthub-invocation-core-full-final.log`、`/tmp/agenthub-invocation-macos-full-final.log`、`/tmp/agenthub-native-invocation-regression.log`、`/tmp/agenthub-invocation-release-tests.log`。全套默认跳过的真实链路由隔离 harness 单独执行，结果见下文，不能计作默认测试已经运行。

真实隔离 HTTP／PostgreSQL／测试 S3／独立 worker／正式 Core 临时 Home 落盘链路 **1 项，0 失败，113.482 秒**：旧 userOnly 版本只报诊断且 Head 不变；显式修正后新版本的 source／base／文件及扩展被核实、旧 revision 整对象不变；随后四目标安装、实际作者默认值发布、自动更新、固定版本、用户修改保护、第二设备身份、退出后本机查看通过。一次订阅故障仅重试订阅，绑定 POST 总数仍为 5。此前新增 Live 测试绕过编辑器投影的调用方式问题已纠正后重跑，没有弱化更新断言。详细过程和日志见[客户端专项记录](macos-skill-invocation-repair.md)。

## 交付及真实验收

生产服务已按既有部署授权发布 [deec3c9d262b75c06bfad382e7698881b0838743](https://github.com/ximing/agent-hub/commit/deec3c9d262b75c06bfad382e7698881b0838743)。三服务镜像 ID 均为 `sha256:94258342ef2edc4b24a8d5e27d170aaf595d0f30d28e146b2756c3a06ddc5308`，GHCR digest 为 `sha256:feb973232add4ce6748fd8d378b4699ac817e0f77daef8acb4360d8a9f0a5bc9`。API healthy、worker running、restart count 均为 0，迁移 exit 0；五项公网探针、readiness 和只读 S3 HeadBucket 通过。

本次独立新采基线为 users 2、assets 1、revisions 1、devices 2、bindings 5、subscriptions 5、migrations 4；部署前后完整摘要一致。用户安装尝试新增的绑定／订阅是正常业务数据，不沿用上一轮的 4 条基线。`.env` 和 Compose 校验和未变，旧 `5ed9479` 镜像保留为 `rollback-invocation-20261125-5ed9479`。证据为 `/tmp/agenthub-production-invocation-*-20261125.*`。

Universal 0.1.0 (10) 已按仓库发行脚本 archive／local verify 通过，arm64／x86_64 的最低系统均为 macOS 14，中文资源存在。产物为 `/tmp/agenthub-archive-20261125-invocation-10-final/AgentHub.xcarchive/Products/Applications/AgentHub.app`，检查记录 `/tmp/agenthub-invocation-verify-10.log`。发行方式继续为本机信任，未获得 Developer ID 或 Apple 公证。

本机已将 `/Applications/AgentHub.app` 从 0.1.0 (9) 替换为 **0.1.0 (10)** 并启动。首次正常退出请求返回“用户已取消”（-128），未强制结束；用户随后回复“已退出”，确认进程退出后继续替换。仅替换应用包，不备份旧包、不删除 AppSupport、baseline、恢复日志或用户资产。已知安装／workflow 状态文件替换前后摘要一致，实际二进制与已验证 archive 一致，进程持续运行。证据 `/tmp/agenthub-install-invocation-10.json`。

用户随后提供 build 10 实际截图，已显示中文 invocation 诊断、调用方式不一致说明及“修正并安装…”主操作。这证明修正入口已在真实应用显示；尚无确认发布或真实用户目录安装成功的证据。本次不代用户操作真实生产资产执行修正，不修改凭据。用户未授予辅助功能权限，界面自动点击验收仍未完成；临时 Home 落盘不等于真实用户目录／真实 Agent 加载通过。

## 后续用户确认与交互改进

用户重启后再次询问时，已核对实际安装为 build 10 且二进制与验证产物一致；随后用户明确反馈“修正后正确了”。本机只读检查也看到一次已确认新 revision 的发布状态，以及正式安装记录文件。此处记为用户反馈的实机修正成功，不声称自动化已操作真实用户目录或验证 Agent 运行。

旧版错误元数据保存在服务端，重启或重新安装客户端不会改写历史 revision；显式修正是一次性纠正旧记录。build 10 先失败后提供纠正入口的交互不完整，因此继续将检查前移。

## build 11 前置检查

已实现只读选择当前实际待安装 revision（包括既有 pinned 意图），在任何设备注册、安装关系、编译或发布前核对原生调用标记和源包字节。可无损纠正时以 `failure == nil` 的待确认状态返回，安装弹窗直接显示确认，不再先触发红色语义错误；取消不发布、不落盘。正常／已修正、原生显式 true、未知要求继续原有门禁，不静默降低要求；后置 typed 诊断仍作补充。

独立复核还发现已有设备身份读取返回后未检查操作 generation 的取消窗口，已在该流程每次 await 后补 Task 取消及 generation 校验，避免取消后继续注册设备。此变更不触及真实用户凭据或既有设备身份。

最终专项 **26/26** 通过；macOS 全套 **260 tests、2 skipped、0 failures**，日志 `/tmp/agenthub-invocation-preflight-tests.log`、`/tmp/agenthub-invocation-preflight-macos-final.log`。新真实隔离链路 **1/1 通过，69.687 秒**，确认首次待确认时无 failure、无绑定创建，明确确认后才发布及正式安装；后续订阅局部失败重试、更新／固定版本、第二身份及文件保护继续通过。日志 `/tmp/agenthub-invocation-preflight-live.log`。取消回归以真实空设备身份 store 和捕获的旧 generation 确认不会注册或记录身份，不使用 FIFO 或新增测试注入 API。

Universal **0.1.0 (11)** 已重新 archive、local verify，并从 0.1.0 (10) 正常退出后替换 `/Applications/AgentHub.app`、启动成功。实际二进制与最终验证 archive 一致，既有安装、workflow、修正发布等状态文件摘要均未变；没有备份旧包、删除已安装资产、设备身份或恢复数据。最终产物为 `/tmp/agenthub-archive-20261125-invocation-11-final/AgentHub.xcarchive/Products/Applications/AgentHub.app`；证据 `/tmp/agenthub-invocation-verify-11.log`、`/tmp/agenthub-install-invocation-11.json`。发行继续为本机信任，未新增签名／公证结论。

用户已确认 build 10 的一次修正后安装正常；build 11 的前置提示有自动化和隔离真实链路证据，尚未由界面自动点击验收。未执行真实 Agent 或资产脚本；没有把该次反馈扩写成四 Agent runtime、双物理 Mac 或 macOS 14 验收通过。服务端继续为 deec3c9，本轮无服务端变更或重复发布。

本轮独立真实 HTTP／测试 PG／S3／worker／正式 Core Live **1 项，0 失败，69.687 秒**，先确认旧记录只读待确认且 binding POST 为 0，再确认发布、安装、自动更新与固定版本；订阅故障仍只重试订阅，最终 binding POST 为 5。证据 `/tmp/agenthub-invocation-preflight-live.log`、`/tmp/agenthub-native-install-swift.log`。最终全套测试与安装结果待完成后补记，不能用 build 10 的安装证据替代。
