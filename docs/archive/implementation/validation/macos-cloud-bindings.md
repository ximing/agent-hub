# macOS 云端绑定管理实施与验证

日期：2026-11-25。范围：本机资产／Agent 双视角的可选云端关联层。依据[需求](../../../macos-credentials-global-agents-requirements.md)和[方案](../../plans/macos-credentials-global-agents-plan.md)第 7 节。

## 已实现

- DTO 公共导出、共享 JSON 夹具及 Swift Contract 解码同步增加 BindingManagementItem/Page，保留未知枚举、可空订阅、tombstone 和任意精度十进制版本。补齐既有 ProjectPage 夹具和 Swift dispatch 缺口。
- 账户隔离的绑定列表，完整 targets、订阅可选补充、稳定分页、repeatable-read 快照、cursor 变化冲突、字面搜索和严格查询校验。
- POST 创建幂等；条件 DELETE；订阅事务内检查绑定 tombstone；资产 PATCH/DELETE 推进 sync，防止元数据筛选和级联删除造成分页混页。
- 原生云端绑定设置界面：启停、固定／跟随版本、逐目标移除、条件解除、加入／暂停／恢复此 Mac。显示所有目标，未知值保留；操作不写本机资产文件。
- 创建成功后订阅失败保留 binding，显式重试只处理订阅；创建不确定保留请求快照与同 key；自动观察到新的资产 Head 不产生新创建意图，最初请求解析的固定版本保存在冻结 body 中，只有显式请求选择改变才更换意图；订阅超时先读取真实结果。分页、请求替换与账户退出均阻止迟到结果发布。
- 云端错误独立呈现。仅接口级 404/405/501 提示服务端升级，设备不存在、401、500、断网不伪装成空列表或本机资产缺失。

## 自动化通过

- `pnpm --filter @agent-hub/dto typecheck`；DTO 测试 149 项。
- `pnpm --filter @agent-hub/server typecheck`。
- 安全测试 PostgreSQL 上通过 `rg --files src -g '*.test.ts' -g '!upload.integration.test.ts'` 收集并断言非空，将 19 个文件路径逐项传给 `pnpm exec vitest run`：19 文件、84 项全部通过（日志 `/tmp/agenthub-cloud-server-all.log`）。包含绑定列表、条件删除、并发幂等、未知目标／策略保留、资产筛选快照失效以及原有 API／部署回归。未运行 upload.integration.test.ts，未访问对象存储。
- Swift Contract 19 项，覆盖同一套新增 JSON 夹具。
- HubAPIClientTests 14 项，包含查询编码、长十进制 snapshot/generation 和强条件删除请求头。
- macOS BindingManagementTests 8 项与 BindingSubscribeTests 10 项，共 18 项：分页失败不丢已有页、stale 最多重读一次、迟到查询／退出隔离、旧服务降级、完整目标保留、未知值安全编辑、条件删除超时读取、创建部分失败只重试订阅、相同创建意图 key/body 不变、订阅超时已提交结果不再 POST/PUT，资产 Head 自动刷新后部分失败仍只重试订阅、创建结果未知时仍保留原 key/body/固定版本，以及显式固定版本选择才创建新意图。

2026-11-25 build 5→6 评审修正：原创建意图签名误包含自动观察的 headRevisionID，可能在 Head 刷新后重复 POST。现改为仅包含用户控制字段的私有 CreateIntent，冻结首次已解析的 body。上述 18 项云端专项与既有 ViewModelTests 23 项共 41 项全部通过，日志 `/tmp/agenthub-cloud-intent-review.log`。本修正未修改 Server，保留先前 19 文件／84 项测试结果，不据此声称已通过真实账户变更验收。

## 实际验证边界

PostgreSQL 集成测试经过真实数据库与 Fastify 注入路由；AppUI 与真实客户端代码已编译。以上不等于生产服务已升级、真实用户账户 mutation 已验收，亦不证明运行中的 Agent 已读取文件。没有为测试创建、解绑或删除真实账户云端关系；没有上传本机路径或扫描结果。整个应用的安装／实机验收由本次总实施记录单独汇总。
