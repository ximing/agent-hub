# Skill 调用方式默认与显式修复（2026-11-25）

## 根因与实现

真实安装失败的诊断为 `CROSS_READER_SEMANTIC_GAP / invocation:userOnly`。旧 Swift Skill 导入与新建模板无条件写入 `userOnly`，即使原生 `SKILL.md` 未声明 `disable-model-invocation: true`。安装器继承了该要求；编译器逐字保留文件，没有生成原生禁用字段。不能用放宽服务端语义门禁解决这个元数据不一致。

- Core `SkillInvocationSemantics` 仅从原生布尔声明推导调用方式：缺失／false 为 `modelSelectable`，true 保留 `userOnly`，损坏元数据拒绝推断。导入与新作者草稿使用相同规则；已有版本继续保留要求，普通编辑不会静默降低。
- 普通安装仍然不写云端版本。只有完整解码的服务端 invocation 诊断、Core 可提出修正且每个源文件的 UTF-8 字节／长度／摘要完整可验证时，才开放显式“修正并安装”。无法逐字恢复的文件不会被猜测或丢弃。
- 用户明确确认后，固定审阅过的 base Head，通过 `createUpload → 内存 ustar → PUT → finalize → worker 校验／CAS 发布` 保存新版本。仅改 invocation，其余要求、扩展、每个源文件的字节与 executable 元数据保留，旧版本不改。修正源包采用 0755／0644 对应已有 executable；不额外声明 Agent 运行验收。
- 发布进度只持久化 service／account／asset／base／upload／job／revision／幂等键／摘要等非秘密标识，不保存文件正文、密码、PAT 或签名 URL。PUT 未确认时可重新 open 并上传，未 finalize 的旧 staging 不会发布；finalize 未知结果固定原 upload 与幂等键继续核实，重启重试不重复发布版本。
- 重复点击由当前操作合并；每个网络／存储 await 后检查账户 epoch、API 与取消状态；账户切换后的迟到响应不得继续 PUT、发布或本机应用。Head 变化直接提示冲突，不自动用新 Head 重新修正。选定目标的 pinned 意图只在显式成功修正后切到新版本。

## 自动化证据

```bash
swift test --package-path apps/macos --scratch-path /tmp/agent-hub-cloud-ui --filter 'SkillInvocationRepairTests|TypedAssetCreationTests|InstallationLiveTests'
```

最终客户端专项 16 项（修复 7、作者 9），0 失败；此前包含 Live 的默认运行按设计跳过 1 项。修复专项包含作者原生布尔／旧要求保留、审阅 Head CAS、未知 finalize 跨重启保持原 upload/key、未确认 PUT 重传、服务端明确 expired 后重新 open、重复点击和账户切换迟到响应、typed 诊断与可执行源包字节。日志 `/tmp/agenthub-invocation-tests.log`。Core HTTP 客户端 17 项，0 失败，新增 GET upload 的认证路径和响应身份不匹配拒绝，日志 `/tmp/agenthub-invocation-client-tests.log`。

未确认 PUT 不会直接 finalize：重新建立未发布的 open session 并传送相同内存包；旧 staging 不会自行发布。未知 finalize 结果必须重放同一 upload/key；只有 GET upload 明确返回 expired/failed 才建立新 session，不能仅凭本地时钟丢弃可能已受理的请求。正常安装只提示，不改 Head。修正动作保留审阅的 baseHead CAS，发布成功后根据真实官方 source 和完整 content 确认新 revision，再安装。

## 真实隔离链路通过

命令 `NODE_ENV=test pnpm --filter @agent-hub/server exec tsx src/test/native-installation.e2e.ts --swift` 最终通过，Swift Live **1 项、0 失败、113.482 秒**。真实 loopback HTTP、独立测试 PostgreSQL 容器、`agent-hub-test` S3 预签名上传／下载、独立 worker 与正式 Core 临时 home/project 落盘全部贯通。证据 `/tmp/agenthub-invocation-live.log`、`/tmp/agenthub-native-install-swift.log`。随机测试账户对象和临时 PostgreSQL 已由 harness 清理，不涉及真实用户资产。

验证先从没有原生禁用标记、但旧 metadata 为 userOnly 的版本开始：普通安装仅报 typed 诊断，Head 不变、本机无安装记录；显式修正保存新 revision，确认官方 sourceObjectKey 非空、baseRevisionId 为审阅旧 Head、所有 files（含 executable metadata）／扩展不变、旧 Revision 整对象仍与原值相等，再完成 Claude 正式安装。继续四目标安装、真实 AssetEditor 新 Skill 作者默认产生 v2 内容后正规上传／自动更新、pinned 保持、自动更新开关、用户修改保护、第二设备隔离及退出后本机记录可见。一次订阅故障只重试订阅，binding POST 总数仍为 5。

首次 Live 运行的作者 v2 测试直接修改 editor.body 后立即读取缓存 editor.content，绕过正常保存的同步投影，上传了旧模板，导致编译及后续更新断言失败。改为公开 replaceSkillFile 编辑 API 完成实际投影后重跑全链通过；此失败属于新增测试调用方式问题，未把它记为真实用户 v2 bug，也未弱化更新断言。

## 实机边界

生产用户原资产与凭据未由本次修复测试改动。真实 UI 点击“修正并安装”与该用户资产的发布／安装结果，需要独立实机证据；隔离随机账户与临时 home 测试不替代它。

## 后续体验修正：首次安装先确认（build 11）

用户已反馈 build 10 显式修正后安装正确；该反馈与本机只读发布／安装记录核验由主代理单独记录，本节未再次修改真实用户资产。

安装操作现先只读获取当前资产和选定不可变 revision，再检查历史 invocation 标记与原生字段是否不一致、源包是否可逐字重建；这些步骤在注册 device、保存新 intent、建立 profile／binding／subscription、编译或落盘之前完成。历史不一致且源包完整时返回 `idle`、`failure=nil`、`canRepairInvocation=true`，让界面直接询问是否保存修正版本并安装。用户未确认不发布、不修改本机资产。已有 pinned intent 仍检查其冻结版本，其他语义要求保持并继续接受正式门禁；显式 true、无法判断或无法验证源包不会主动提供降低要求的修正。服务端 typed 诊断的后置检查保留，作为服务端实时读取关系等变化的补充。

新增四项专项：前置确认不产生任何安装关系或本地工作流文件、正常 Skill／显式禁用／未知原生值继续原门禁、Head 变化时保留已存在 pinned 选择、账户切换拒绝迟到只读响应。并补充取消 generation 后旧 context 真实空设备读取不能注册／记录设备的确定性回归（不声称精确挂起 IO）。与原修复、作者、安装状态专项合计 **26 项，0 失败**，命令：

```bash
swift test --package-path apps/macos --scratch-path /tmp/agent-hub-cloud-ui --filter 'SkillInvocationRepairTests|InstallationStateTests|TypedAssetCreationTests'
```

日志 `/tmp/agenthub-invocation-preflight-tests.log`。真实隔离 Live **1 项、0 失败、69.687 秒**，证明首次点击仅待确认、没有红色安装失败、binding 数量为零；用户确认后的正规发布／安装和一次订阅失败恢复继续通过，四目标安装、作者新版本更新／pin、独立设备、用户修改保护及退出仍通过。binding POST 总数为 5，测试随机账户对象与临时 PostgreSQL 清理完成。日志 `/tmp/agenthub-invocation-preflight-live.log`、`/tmp/agenthub-native-install-swift.log`。取消 context 的后置 guard 为成功路径之外的收紧，由后续专项／完整 macOS 测试覆盖；没有仅为这条 guard 重复运行真实链路。

用户已反馈 build 10 显式修正后正确，本次 build 11 改善首次确认体验；没有再次修改该用户资产或真实凭据。实际 build 11 归档／安装与完整测试由主发行记录补充。
