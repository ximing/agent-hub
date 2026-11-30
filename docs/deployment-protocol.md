# 部署协议与评审修正

状态：开发契约。协议在服务端与 Swift 中已有对应实现。用户已于 2026-11-25 确认开放正式安装与自动更新，正式入口已按新目标实现并通过真实隔离服务／文件链路验证，生产服务已于 2026-11-25 发布 5ed9479，见[生产验证记录](archive/implementation/validation/production-installation-release-2026-11-25.md)；下述归属、计划和文件保全约束继续生效。四端运行验收未完成。本文细化 [技术方案](architecture.md)，对应 [评审报告](archive/reviews/2026-11-22-architecture-review.md) R1–R6；文档修正记录不是测试通过。

## 1. 按物理目标聚合期望状态（R1）

服务器负责 revision、Binding/Subscription 的权威意图；Swift 负责实际路径映射、别名和文件身份。首次规划由 Swift 提交发现摘要与不含绝对路径的 `targetGroupId`，服务端校验属主后返回完整 owner 快照；Swift 再验证路径分组，没有本机发现证据不能生成可执行计划。

`PhysicalTarget` 标识本机授权根下的安装位置，而不是一次安装产生的 inode。记录 `targetGroupId/rootId/relativePath/kind`、当前 inode/volume 身份、`owners[]`、observed digest 和 desired digest。同一路径别名需归并；不同设备不归为同一物理目标。软链接入口以其目录项身份记录，实体包另记录，不能 canonicalize 后把链接所有权与实体所有权合并。现有硬链接等无法解释的别名停止自动接管。

每次规划：

1. 取该目标所有有效 owner（Binding + DeviceSubscription + localInstance），包括尚未安装但将共用该路径的 owner，不只查询当前待更新绑定。
2. 在同一服务端快照解析全部 revisionSelector，冻结具体 revision、artifact digest、required semantics、adapter/profile 版本。编译未完成则返回 pendingCompilation，不修改旧包。
3. 所有 owner 的 **desired** 产物及必需语义一致时，生成一次物理操作和整个 owner 集合的更新；不能拿另一 owner 的旧 **observed** digest 当作期望冲突。
4. 固定 revision 与跟随最新得出不同内容/必需语义时，返回 `TARGET_PATH_CONFLICT`，保持当前文件和 owner 记录；不能多数表决或后写胜出。
5. 物理操作成功后在一次本地清单提交中推进所有 owner。receipt 同时带 groupId、ownerSetDigest、planId、operationId 与实际输出摘要。服务端按冻结版本记录 observed 状态，不把迟到 receipt 当作当前 desired 已满足。

`ownerSetDigest` 对排序后的 owner ID、generation、resolved revision/digest/semantics 计算，不能只对 owner ID 计算。无文件字节变化但 owner 变化也是需授权和日志的元数据操作。撤销最后一个 owner 才可能删除实体包；用户修改则保留并报 conflict。

## 2. 计划有效性与开始执行契约（R2）

所有影响部署的对象带单调 `generation`，API 使用字符串传输。Binding 目标/策略、订阅启停或实例集合、项目路径映射、profile/home/版本、共享策略或批准能力范围变化都递增；follow-latest 解析结果变化也递增对应 desired generation。删除保留 tombstone/version，防止旧对象 ID 被误认有效。

计划必须冻结：

- 设备和 localInstance ID；Binding、Subscription、DeviceProject、AgentProfile generations。
- resolved revisions、artifact/adapter digest、capability snapshot、ownerSetDigest、targetGroupId。
- `localMappingGeneration`、`rootIdentityDigest`、discovery/配置摘要、expectedExistingState（明确 absent/file/directory/symlink、身份、摘要及必要 mode）。
- `planDigest`、plan expiry 和 operation IDs。路径只传逻辑引用；服务器不提供可直接执行的任意本机路径。

下载/校验后，Swift 在 Hub 跨进程锁内重新发现并验证本地映射、profile、根身份和文件状态，再调用 `POST /api/v1/deployment-plans/{id}/begin`。请求带完整 planDigest、冻结 generations 和本地快照摘要；服务端在事务内检查认证、订阅、当前 desired、owner 集合、计划未过期/未被取代，幂等返回短期 `attemptId` 与开始凭据。任一变化返回 `STALE_PLAN`（HTTP 409），不得自动修改旧计划继续执行。

服务端 begin 的接受时点是本次事务的授权边界。Swift 首次写入前必须核对开始凭据有效且本地版本未变；超时重新 begin。首次写入后断网只能按已持久化 journal 完成该次有界事务或保全冲突现场，不开始新的计划。begin 后服务器发生新修改不承诺能瞬间中断本机操作：旧 attempt 的 receipt 作为历史观察，新 desired 保持待执行并再次收敛。未开始写入的过期/旧 attempt 不能用于恢复新部署。

本机 root/home 重新映射与 apply 使用相同锁，不能在本地事务中途换路径。外部移动/替换目录按第 6 节处理。崩溃后根据持久化 attempt/journal 分辨未开始与已开始，不因有旧 plan 就重新获得写入授权。没有在线 begin，不进行新的磁盘变更。

## 3. 所有权基线与事务备份（R3）

本地保留两种不同数据：

| 状态 | 内容 | 生命周期 |
|---|---|---|
| OwnershipBaseline | 首次纳管前存在性、原键值/入口、精确范围、必要来源/元数据、baselineId/digest、创建者与 owners | 从显式纳管到最后 owner 撤销且恢复结果持久化；不受 24 小时 TTL 或清缓存影响 |
| TransactionPreimage | 本次操作开始前的内容、身份、阶段与恢复信息 | 进行中/冲突时必须保留；正常结束后才按短期备份策略清理 |

后续更新不得覆盖 baseline。Codex preset 保存最初 input/label 各键存在性和值，仅恢复拥有的键；不恢复整份 config.toml。一个 preset 的两个键作为一组规划与记录，其他键不变。工具创建的键 baseline 为 absent；显式纳管已有键必须保存原值。未授权接管则拒绝，同名相同内容也不自动取得删除权。

Antigravity manifest 记录受管 entry 的身份和首次状态；不能按数组下标认领。匹配使用规范化路径和 entry 内容摘要，重复/歧义时停止；只添加独立 entry，不修改用户既有 exclude/include_only 来消除冲突。已有匹配 entry 默认 external/read-only，除非显式纳管。

baseline 使用私有本地状态持久化，作为最小安装状态的一部分，不上传用户整个配置。缺失/损坏时进入 recovery-required，禁止猜测恢复。最后撤销时先验证当前受管值符合 observed 状态，恢复成功并提交 journal/清单后才释放 baseline。失败或有外部修改时持续保留，不按 TTL 回收。

## 4. 共享布局与解绑状态（R4）

旧分发协议采用 [共享 Skill 布局](archive/research/shared-skills.md)。该布局已被现行安装取代：受管正文只在 `~/.agent-hub/skills/<稳定资产键>/`，键是来源身份和 follow／pin 通道的摘要，不是文件内容摘要。第 9 节的原生目录是指向该实体的入口软链，不是各自一份实体。既有 entry 标签继续保留共享、链接和 manifest 的读取语义。2026-11-25 的正式安装使用第 9 节的逻辑目录标签，不将独立副本默认为共享目录 owner。客户端专用、语义不兼容或未经验证的布局不能静默共享。

同一实体包可有多个管理 owner，但不是每个客户端都有独立可删除入口。状态分开表示：

- `managementState`：bound / unbound / conflict。
- `discoveryState`：expectedVisible / expectedNotVisible / unknown，并附实际来源。
- `runtimeState`：notVerified / pendingReload / verified；只有运行证据才使用 verified。

Codex、Grok、项目 Antigravity 直接扫描实体包。撤销其中一个绑定，只撤销管理关系；仍有其他 owner 时实体包保留，结果为“已解绑，仍通过共享目录可见”。Claude 链接或全局 Antigravity entry 可单独移除，但仍检查其他发现来源，不能据此承诺客户端彻底不可见。需要严格不可见而布局无法实现时返回 `TARGET_ISOLATION_UNSUPPORTED`，不关闭兼容开关。

删除顺序为：先撤销工具拥有且未漂移的独立入口，再清理无 owner 的实体包。创建顺序相反；中断时允许部分完成并可恢复。当前已加载的会话不保证即时卸载。界面和 CLI receipt 同时报告管理关系变化、剩余文件和预计可见性。

## 5. 所有有效读取者的 Skill 语义（R5）

Skill 增加 `requiredSemantics` 与 `optionalExtensions`，不把所有厂商字段生硬当成共同标准。最少包含要求的调用策略（如 userOnly、允许模型选择等）；需要特定工具授权、子 Agent 或动态预处理语义时也必须显式标为 required。厂商原始字段保留来源；导入时已知行为字段必须解析，未知疑似行为字段标 unresolved，不能静默剥离。

编译器为已知 reader/profile 输出表达结果 `preserved / unsupported / unknown / nativeDefault` 与证据；Swift 根据本机发现集合补查额外读取者，包括未勾选但会自动扫描该路径的客户端。共享成功需要每个已知有效读取者保持所有 requiredSemantics，并且产物可以共用。仅内容摘要相同不够。

例如只在 `agents/openai.yaml` 声明禁用自主调用，不能因此视为 Grok/Antigravity 上同样禁用。表达失败或必需语义未知返回 `CROSS_READER_SEMANTIC_GAP`，未识别且不可证明默认行为的读取者不能默认为安全兼容。通用 Skill 只含标准字段且未要求额外行为时可使用各端已验证默认值，界面说明默认差异。

用户若要改调用要求，应显式修改资产/绑定语义并重新规划，不能在失败弹窗里“接受降级”绕过。新增客户端安装或配置变更要触发重新发现、generation 变化与能力复查；本产品不保证控制未来安装的未知程序，也不能撤回其他进程已读的内容。

Skill 导入的调用要求来自原生字段或用户显式设置，不能继承 Command 的 `userOnly` 默认。普通 `SKILL.md` 未声明 `disable-model-invocation: true` 时，不应仅因它是用户导入而生成 `userOnly`。编译器保留原始 Skill 文件，不会根据 `requiredSemantics` 自动补写禁用模型调用字段。独立 Claude 原生目录也要检查必需语义；目前受限调用缺少运行验证，返回 `CROSS_READER_SEMANTIC_GAP`，诊断为 `unknown` 且不伪造证据。历史误填的语义不自动重写，须由用户显式修改并生成新修订后重新规划。

## 6. 文件写入与外部竞争边界（R6）

Hub 锁仅约束本产品进程。原子 rename 不等于带哈希条件的 compare-and-swap；禁止用一次预检查加普通覆盖宣称不会丢失用户更新。

Swift 文件后端须通过隔离 POC 选择经验证的本机原语，实现以下契约；不能在未验证平台/文件系统降级到盲目覆盖：

1. 从授权根获得目录身份和受控访问句柄，按组件验证类型与链接；实际文件操作锚定已验证目录，不重新按可被替换的任意绝对路径解析。工具生成的 Skill 链接单独白名单处理，不能放宽包内外链规则。
2. 写入前持久化目标身份、预期状态、stage 和恢复位置。新建目标必须具有“已存在则失败”的语义，不能覆盖并发新建文件。
3. 替换/删除既有目标时必须保全被移走的实际旧对象，并在提交前核对其身份/摘要与预期；保留的必须是实际被替换对象，不能只有更早的拷贝。可评估系统交换/保留旧目标的操作，具体 API 选择由 POC 固定。
4. 预期不符或根/父目录身份变化即转 conflict，保留实际旧对象和新产物，不做会覆盖第三次修改的盲目回滚；恢复前也要重新校验当前目标。删除先进入受管恢复区，核验和提交成功前不得直接 unlink 丢弃内容。
5. 文件、Skill 目录、软链接目录项、TOML/JSON 局部修改均使用同一竞争检测后端；配置局部编辑从已验证的最新基底生成，不覆写无关用户修改。拒绝无法安全解释的别名/并发状态。

保证范围：对部署前已发现的修改停止覆盖；对事务中捕获的竞争保留双方版本并报告 conflict。对不遵守协调、长期持有旧 inode 并在事务结束后继续写入的进程，不能保证自动合并或永久保留其未来写入。检测到活动写入/文件不稳定时停止更新，提示关闭写入者后重试；普通成功事务备份 TTL 不能套用于已发现的冲突现场。根移动无法做到跨进程瞬时禁止时保全现场并报告授权路径已变化，不把句柄锚定误称为路径字符串永远不变。

POC 必须注入“最终检查后修改”“父目录换链/移动”“同名并发创建”“删除时修改”“旧句柄持续写入”“交换后进程崩溃”。若不能满足上述可验证范围，相关自动写入能力保持禁用并报告限制，不能伪造通过。

## 7. 错误、状态与实施次序

新增稳定错误：`STALE_PLAN`、`TARGET_PATH_CONFLICT`、`CROSS_READER_SEMANTIC_GAP`、`TARGET_ISOLATION_UNSUPPORTED`、`EXTERNAL_WRITE_CONFLICT`、`ROOT_IDENTITY_CHANGED`、`RECOVERY_REQUIRED`。CLI 统一包装并保留服务端/本地详细 code，不能仅输出“失败”。

先冻结 DTO/状态机和本机文件 POC，再实现按组规划、begin、baseline、入口操作与收据，最后接 GUI/helper。运行验收见 [acceptance 第 10 节](archive/plans/acceptance.md#10-评审修正回归-r1r6)，任务依赖见 [开发任务](archive/plans/development-tasks.md)。

## 8. 云端绑定管理与本机清单（2026-11-25）

`GET /api/v1/bindings` 是当前账户的分发意图列表，不是本机安装清单。PAT 认证后可按 scope、assetId、projectId、product、assetKind、q、enabled、includeDeleted 筛选；可选 deviceId 必须属于当前账户。product 只筛选绑定，不裁剪返回的完整 targets。响应 `BindingManagementPage` 包含 items、total、nextCursor、deviceId、snapshotCursor；每项保留 binding、tombstonedAt、resolvedRevisionId、可空 asset 与可空 subscription。未请求设备时订阅不适用，请求设备且 subscription=null 才代表未订阅。

列表按 createdAt/id 升序，以 binding 为分页单位，在同一个 repeatable-read 只读事务读取计数、数据及账户 sync cursor。后续页必须携带 snapshotCursor；当前账户 cursor 变化返回 `409 CONFLICT`，details.reason=`BINDING_LIST_STALE`。客户端最多自动重读一次首页，不累计混合快照。资产元数据修改和资产删除也在同事务推进 asset sync 事件，保证标题筛选或级联删除能使旧绑定列表快照失效。

创建绑定现在消费可选 `Idempotency-Key`：同用户、`binding.create`、同 key 与 canonical 请求摘要重放首次响应；不同请求返回 `409 IDEMPOTENCY_REPLAY`。绑定、sync 和幂等结果一起提交。无 key 的旧客户端保持兼容。创建成功但订阅失败时保留 binding ID，显式重试只处理订阅，不重新创建绑定；创建结果不确定时保留原请求与原 key，应用重启不自动重放。

`DELETE /api/v1/bindings/:id` 新增可选 `If-Match: "<generation>"` 强条件头，新版 GUI 必须发送。仅接受一个带引号的十进制 generation，不接受弱标签或通配符；行锁内不匹配返回现有 `409 CONFLICT` 与最新 generation。旧客户端不带头仍保留原语义，不能据此声称其具备条件删除保证。解除绑定只写云端 tombstone，不删除本机文件。

订阅保存与绑定 tombstone 检查现在处于同事务且锁定绑定。已解除绑定不能新增或启用订阅；已终止订阅不能自动复活。暂停使用 enabled=false，保留 localInstanceIds。PUT/DELETE 超时后先 GET 确认状态，不自动重放 mutation；未知产品、范围或策略保留原始响应值，仅允许无需重编码未知目标的停用及条件解除。

本机授权范围、资产正文、绝对路径和扫描快照不由以上接口上传。本机资产／Agent 两个视角保持独立，无登录、断网及旧服务端均可读取本机快照。上述关系接口本身不写本机文件；正式安装由用户确认的新产品目标及客户端受控写入流程负责，编译器原生能力门禁继续生效。实现与自动化证据见 [云端绑定管理验证](archive/implementation/validation/macos-cloud-bindings.md)，生产服务升级与真实账户操作需单独记录。


## 9. 正式原生 Skill 安装协议 v1（2026-11-25）

用户选择资产、Agent 及全局／项目后，客户端先用 PAT 读取 `GET /api/v1/installation-readiness`（no-store）。响应必须同时满足 `protocolVersion=1`、`exactRevisionCompile=true`、`nativeSkillEntry="native-skill-directory"`，并在 `nativeSkillTargets` 中明确列出选择的 product/scope/logicalRoot 且 deploymentEnabled=true；之后才创建该安装的关系或编译任务。旧服务端 404、未知标签或目标未开放时停止并提示升级，保留本机文件与清单；本机只读两视角继续可用。

`nativeSkillTargets[].profileVersion` 是服务器编译器静态运行证据版本，不证明本机安装了该版本或运行已验证。客户端本机版本未知时如实提交 unknown/runtimeVerified=false。编译器仍只放行现有已验证的四种原生 Skill；Command／Rule／Prompt 门保持关闭。

新绑定的 `targets[].nativeEntry` 使用明确保留的逻辑标签 **`native-skill-directory`**，它不是路径。服务器仅按该标签的 product/scope 将 owner 投影到下表对应的物理组：

| 产品／范围 | logicalRoot | 本机授权布局 |
|---|---|---|
| Claude 全局 | claudeUserSkills | 已授权 Claude 配置根的 skills/slug |
| Claude 项目 | claudeProjectSkills | 已选项目的 .claude/skills/slug |
| Codex、Grok 全局 | agentsUserSkills | 已授权 Home 的 .agents/skills/slug |
| Codex、Grok、Antigravity 项目 | agentsProjectSkills | 已选项目的 .agents/skills/slug |
| Antigravity 全局 | antigravityUserSkills | 已授权配置根的 skills/slug，并安全维护同一配置根的 skills.json 父目录引用 |

上述新逻辑根的 payload 操作为 replaceManagedDirectory。这些路径是入口，实体仍在 `~/.agent-hub/skills/<稳定资产键>/`。同一来源、同一 follow 或同一 pin 通道的多个入口共用一份中央实体，更新一次后这些入口读到同一份新字节；卸载只移除被选中的入口。Antigravity 全局不能只写目录便声称会默认扫描；Core 正式授权和事务必须同时保护其 manifest 引用及既有无关内容。

Claude 原生入口与 Antigravity 全局 manifest 的绑定，**不作为 Codex／Grok 的共享目录 owner**。固定版本与跟随最新使用不同的中央目录，不能把两种要求写进同一实体，也不改写另一通道。真实共用同一通道的 owner 仍需统一内容和 requiredSemantics；不允许借标签绕过跨读取者门禁。

其他旧 nativeEntry 值完整保留第 4 节的 shared/link/manifest 关系语义，旧 binding 不被静默改标或合并。新客户端只复用相同明确标签、产品、范围及设备实例的关系。标签仅表示分发意图，不能证明本机所有权；同名或同摘要的外部文件仍不接管。原 claude*SkillLink／antigravityUserSkillsManifest 根继续表示旧入口操作，不作为目录包下载的替代根。

固定版本通过 `POST /api/v1/assets/:id/revisions/:revisionId/compile` 编译确切 revision，复用 Job 契约，验证账户及 asset/revision 归属；不默默换成 Head。正式 worker 产物 ready 后，客户端生成冻结 plan、按 artifactId 取下载票据、校验文本 tree envelope 内容摘要，再 begin。正式 Core 在本机 typed authorization 下复核身份、路径、初始状态、begin 有效期、文件保全和锁，提交后保存安装事实及可靠 receipt。服务器只收到逻辑根、相对路径、opaque IDs、generation 和摘要，不接收本机绝对路径或 shell。

UUID 请求在计算 planDigest 前统一大小写表示；PostgreSQL uuid／uuid[] 返回的小写必须与 Swift 生成 ID 按 UUID 身份匹配，不能把大小写差异误当成不同本机项目实例。此规范化只用于已验证的 UUID 字段，不规范化真实路径大小写、Unicode 或文件身份。

本节只描述协议实现与兼容约束；隔离真实服务和文件落盘证据见 [服务端与真实链路记录](archive/implementation/validation/macos-native-installation-server.md)。生产服务是否已经升级单独记录，不能从本地构建或测试结果推断。
