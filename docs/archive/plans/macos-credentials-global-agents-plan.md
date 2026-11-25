> **历史文档，归档于 2026-11-25。** 这不是当前产品要求，也不是续作入口。当前边界见 [产品主线](../../product-core-workflow.md)、[技术方案](../../architecture.md) 和 [开发指南](../../development.md)。正文里的「不落盘」「目录尚未创建」「现在开始实现」「正式部署门禁保持关闭」是编写当时的记录，不要照做。

# macOS 登录凭据与本机资产、Agent 双视角管理技术方案

> 阶段边界更新（2026-11-25）：用户已确认“按照新目标来”。本方案的只读 inventory 与凭据修复继续适用；正式安装／自动更新的范围、界面和授权以 [产品主线](../../product-core-workflow.md) 及根 AGENTS.md 的新条款为准。以下“不得开启正式写盘”描述此前只读阶段，不能再作为拒绝实现新目标的理由；inventory 本身仍只有只读权限，新安装必须经过独立、明确目标的正式授权和校验。


日期：2026-11-25。状态：已实施，分层验证及实际限制见[实施及安装记录](../implementation/validation/macos-credentials-global-agents.md)。对应[需求与验收编号](../../macos-credentials-global-agents-requirements.md)。本版以用户明确的资产／Agent 双视角为主线，替换原绑定列表主导的设计。保留文件名以兼容链接；遵守 [AGENTS.md](../../../AGENTS.md)、[部署协议](../../deployment-protocol.md)及现有产品写入门禁。

## 1. 当前实现与设计纠正

| 位置 | 已有能力／缺口 |
|---|---|
| [Discovery.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/Discovery.swift) | AgentDiscovery 按 LogicalRoot 枚举文件节点；没有资产包、安装实例和 Agent 读取关系模型；遇到真实 Home／Agent 目录会被守卫拒绝 |
| [Support.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/Support.swift) | RealAgentGuard 被发现与部署路径共用，不能为查看资产整体移除或放宽它 |
| [ImportView.swift](../../../apps/macos/Sources/AgentHubAppUI/Screens/ImportView.swift) | 现有扫描将选中目录同时作为 projectRoot/homeRoot，主要用于受限发现／导入，不是当前电脑完整清单 |
| [LocalStateStore.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/LocalStateStore.swift) | InstallManifest 提供受管历史与 owner，不覆盖手工安装或其他工具安装；不能单独决定当前存在或可见性 |
| [LocalInstallationStore.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/LocalInstallationStore.swift) | 记录服务／账户对应的设备 ID，不是资产安装目录数据库，不应因名字相近混用 |
| [AssetLibraryView.swift](../../../apps/macos/Sources/AgentHubAppUI/Screens/AssetLibraryView.swift) | 当前资源库以服务器 Asset 为主，不能直接改标题冒充本机资产；绑定列表仍是占位 |
| [deploy.routes.ts](../../../apps/server/src/deploy/deploy.routes.ts)、[deploy.service.ts](../../../apps/server/src/deploy/deploy.service.ts) | 有 binding 单条 CRUD 和设备订阅，缺账户列表；desired-state 只覆盖有该设备订阅记录的关系 |
| [CredentialStore.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/CredentialStore.swift)、[KeychainCredentialStore.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/KeychainCredentialStore.swift) | 已有 epoch/version 条件写入；当前强制 Data Protection，失败丢失部分 OSStatus 上下文 |
| [GUISessionConfiguration.swift](../../../apps/macos/Sources/AgentHubAppUI/GUISessionConfiguration.swift) | 当前仅按 bundle ID 选择真实 store，不证明签名能力 |
| [DeploymentCore.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/DeploymentCore.swift) | 正式 apply 保持拒绝；实验／fixture 路径不能作为新管理页的隐式写入通道 |

本机 build 4 为临时签名且无 entitlement；凭据失败尚未采集原始 OSStatus，权限不匹配仍是待验证原因。凭据修复继续采用第 3 节方案。

**核心数据流改为“本机文件与配置 → 本机资产清单及 Agent 读取关系 → 两个视图 → 可选云端关联”。** 不再以 Binding 列表生成本机资产，不能因为没有远端 assetId 或 owner 清单而漏掉本地资产。

## 2. 结构与边界

```mermaid
flowchart LR
  Roots[已授权的全局目录及项目] --> Scan[Core 只读发现与原生类型识别]
  Profiles[本机 Agent 配置与上下文] --> Scan
  Scan --> Inventory[LocalInventorySnapshot]
  Manifest[受管清单与所有权证据] --> Enrich[本地来源与管理关联]
  Inventory --> Enrich
  Enrich --> Assets[本机资产视角]
  Enrich --> Agents[Agent 视角]
  Cloud[云端资产和绑定 API] -. 可选补充 .-> Enrich
  Session[SessionModel] --> Credentials[系统 Keychain]
```

决策：

1. 新增 Core 只读 inventory facade，复用安全读文件、摘要和已确认解析器，不复用含真实目录拒绝策略的部署入口去扫本机，也不把现有 RealAgentGuard 改成全局开关。
2. 资产和 Agent 视角共享一个本机扫描快照，通过不同索引投影；快照和本地身份不依赖服务器。
3. 本机读取在未登录时可用。认证只控制云端资产库、关联和 mutation；断网不会清空本机清单。
4. 只保留必要的范围授权、profile、项目路径和 UI 偏好；本机扫描结果在内存重建，不复制云端业务库或资产正文到缓存。
5. Binding API 仍需补，但只为云端关联管理服务。云端 target 不等于实际 Agent reader；没有本机证据的意图不生成安装实例。
6. 凭据和安装发现是独立工作包。任何关系管理或只读扫描都不得开启正式写盘门禁。

## 3. 凭据存储与会话

### 3.1 后端选择与实现

保留 CredentialStore 的公开条件写入语义。在 Core 中新增 `KeychainBackend`（拟名），将 query builder 分为 `fileBased` 与 `dataProtection`，在 App composition 中显式注入。当前打包的 Debug 和 Release 都选择 fileBased，仍使用各自 namespace；未打包 SwiftPM 和测试默认 memoryOnly。

| 项目 | fileBased 路径 | 保留的 dataProtection 路径 |
|---|---|---|
| API | SecItemCopyMatching/Add/Update/Delete | 同左 |
| 类别与身份 | generic password；沿用 namespace + normalized service + account ID | 同左，后端属于身份的一部分 |
| 查询属性 | 明确不启用 Data Protection、不设置同步/access-group 属性 | `kSecUseDataProtectionKeychain=true`，同步关闭 |
| 可访问性 | 遵循 macOS 用户钥匙串锁定和 ACL；不套用 iOS 的 Accessible 属性 | 保留现有 ThisDeviceOnly 策略 |
| 访问授权 | 系统默认应用访问控制，不设置允许所有应用、不关闭系统授权交互 | 需要真实授权的签名 entitlement，不能伪造 Team ID |
| 执行队列 | 现有串行队列，MainActor 外完成 Security 调用 | 同左 |

fileBased 使用当前用户上下文的默认钥匙串；不创建新钥匙串、不复制其数据库、不修改系统搜索列表。若搜索列表中出现多个同身份项，返回歧义诊断，不能批量更新或删除；实现应在单条读取后使用受支持的项引用精确修改，并验证引用的作用域。

实机核实补充（2026-11-25）：macOS 密码项不能组合 `kSecMatchLimitAll` 与 `kSecReturnData`，会返回 `errSecParam (-50)`。系统 shim 先仅枚举 attributes 与 persistent references，拒绝多匹配；唯一匹配再按该 reference 单独读取 data，修改／删除继续使用精确 reference，并核验返回 service/account。[Apple 查询说明](https://developer.apple.com/documentation/security/searching-for-keychain-items)。此错误来自新 shim 的专用测试项验证，不能当作旧 build 4 失败的 OSStatus。

Apple 建议新应用优先 Data Protection，但它依赖签名授权；本项目明确支持未公证、本地未正式签名桌面发行，因此本期采用 fileBased 作为显式产品决策。其 API shim 和升级授权行为需实机验证，不能沿用 Data Protection 的安全属性承诺。[Apple TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)

Developer ID 签名版也先沿用相同桌面后端。未来改用 Data Protection 必须单独迁移，不能因为安装包碰巧有签名而自动切换存储位置。

### 3.2 保留错误上下文

增加内部 `CredentialFailureDetail`（拟名）：`backend`、`operation`（read/add/update/delete）、`category`、`osStatus?`。invalidIdentity/corruptItem 可没有 OSStatus；Security 错误保留原始整数。

- `errSecInteractionNotAllowed` 与 `errSecNotAvailable` 保留各自状态，不一概声称用户锁屏。
- `errSecAuthFailed`、`errSecUserCanceled`、`errSecMissingEntitlement` 分开呈现。`-34018` 是权限类诊断，不提示单纯重登即可修好。[Apple 排查说明](https://developer.apple.com/forums/thread/114456)
- 已有数据损坏不转换成“未找到”；版本不匹配的 superseded 继续独立于认证错误。
- PresentedFailure 对外继续兼容 `CREDENTIAL_NOT_SAVED`，但 message/action 由类别生成。详细信息放到账户设置，避免污染设备注册卡片。
- Diagnostics 只接受上述白名单字段及应用构建号。禁止记录 token、密码、JSONEncoder 输出、SecItem query、原始服务 URL 或账户键。

### 3.3 显式重试保存

SessionModel 保存一个仅在内存中的 pending persistence intent，包含已验证凭据、CredentialKey、epoch 及已知 expectedVersion；不通过 Observable 属性公开 token，不写到草稿或日志。

流程：

1. 登录及 `/me` 成功后设置 pending intent；条件保存成功即清空并标记 persisted。
2. 保存失败保持会话 ready，标记 notPersisted，保留本 epoch 的 intent。
3. 用户点“重试保存”后，合并同账户重复点击。复核 epoch；必要时重新调用 `/me` 验证同一 PAT，不能签发新 PAT。
4. 若已有 expectedVersion，沿用它，不能重读新版本后盲覆盖；原读取未成功、没有 expectedVersion 时，先读取并建立条件。如果发生 superseded，停止重试并提示显式恢复／登录。
5. store 内再次校验 epoch/version，成功后清除提示。每个 await 后复核身份；退出、服务／账户切换清除 pending intent。

恢复读取、登录保存、退出清理继续复用现有 epoch 单写者保证；不声称实现了 GUI、CLI、Helper 跨进程 CAS。

### 3.4 旧项与升级

- 保留原 service/account 命名与偏好结构，新增非敏感的后端版本标记。账户身份继续取稳定 account.id。
- 新版优先读取已选定 fileBased 后端。Data Protection 旧项不会被当作其同一条记录，也不会跨后端比较同一个版本号。
- 本期不做无提示的自动跨后端搬迁。只有旧 Data Protection 项、而新后端缺项时，提示一次显式登录；新 PAT 验证后按 absent 条件写入新后端，旧项原样保留。
- 用户需要清理旧项时，单独提供明确的诊断／清理流程，必须有旧后端读取权限和精确版本；本期正常升级、退出不猜测或删除不可读项。
- logout 先写入禁用自动恢复偏好，再条件删除当前后端项。即使删除失败或遗留旧后端项，下次启动也不得绕过禁用标记恢复。
- 签名变化后可能出现系统访问授权；不通过重设 ACL、读出密码到文件或重建设备规避它。

现有 [SavedLoginPassword.swift](../../../apps/macos/Sources/AgentHubAppUI/SavedLoginPassword.swift) 属于独立的“记住密码”功能，本期不将它与设备 PAT 合并，不扩大密码存储范围。

## 4. 本机数据模型与双向索引

以下类型拟放在 AgentHubCore，均为本地模型，不新增“上报本机所有资产”API。

### 4.1 模型

| 类型 | 主要字段和职责 |
|---|---|
| `LocalAgentProfile` | localProfileID、product、配置根、可确认版本、root 来源、用户配置状态；同产品不同 home 是不同实例 |
| `InventoryScope` | 全局或已添加项目上下文、rootID、授权范围、profileID；不要求在线 Project/Device ID |
| `LocalAsset` | localAssetID、kind、名称／说明、instanceIDs、可选可信 cloudAssetIdentity；是资产视图的聚合结果 |
| `InstalledAssetInstance` | instanceID、实体根或配置文件＋slot、scope、物理身份、元数据、存在／解析状态、可选内容摘要与可信 revision |
| `AssetExposure` | exposureID、profileID、context、instanceID?、入口路径／配置槽、解析目标、读取规则来源、可见性；无法解析目标时 instanceID 可空 |
| `InventoryIssue` | root／入口、错误类别、是否导致覆盖不完整；不得将错误归零成缺项 |
| `RootScanResult` | rootID、scanGeneration、startedAt/finishedAt、complete/partial/denied/canceled/limitReached、已观察实例及问题 |
| `LocalInventorySnapshot` | profileCatalogVersion、各 RootScanResult、assets、instances、exposures、双向索引、createdAt；可标明部分根来自上次扫描 |
| `CloudAssociation` | service/account/asset/revision/binding IDs、证据类型、关联状态；作为可清除 overlay，不参与本地身份生成 |

`exposure.visibility` 至少区分 `discoverable`、`disabled`、`shadowed`、`unresolved`、`unknown`；disabled/shadowed 必须有具体 profile、项目上下文及读取规则依据。runtimeVerification 独立，默认未验证。

### 4.2 身份、聚合与去重

1. `instanceID` 为本地 rootID + 实际相对路径 + 原生槽位的稳定定位身份，用于刷新后选择定位；不使用 slug 或文件摘要作主键。路径保持实际大小写／Unicode 表示，不能用字符串规范化合并真实不同项。
2. 独立保存本轮的实体身份（文件系统标识、device/inode 等）和对象类型，不能把 inode 当永久 ID。路径上的对象被替换时，保留位置选择但失效旧实体身份、摘要、所有权和运行验证证据。
3. 已授权范围内解析出的多个链接／manifest 入口确指同一实体，可归到同一实例并保留所有 exposure。不同 profile、项目或范围的曝光边不能被去重删除。
4. 独立复制的包即使摘要相同仍是不同实例。可信清单证明属于同一云端资产时可在 LocalAsset 下聚合多位置／版本；非受管同名包分别展示，只提供相似候选，不自动关联云端或取得所有权。
5. 一个 Skill 目录是一项资产；references/scripts 是其文件，不是多项资产。原生命令／Rule 按相应原生单元识别；TOML preset 按配置槽区分，不能把整个 config.toml 当成一项 Prompt。
6. 入口断链、目标越界或不可读时保留 exposure 和异常信息，不创建一个“已安装”实体。

计数由同一快照产生：资产数按 LocalAsset 聚合；安装位置数按存在的 instance；Agent 数量按选定 context 下可发现的唯一 instance/slot，候选／不可读／停用／遮蔽入口另计。部分扫描时展示“本轮确认 N 项，另有 M 项待重新确认”，不能把过期记录计入本轮已确认数量或展示完整总数。Agent 跨项目汇总不推导单次运行的有效集。

### 4.3 投影与身份边界

建立 `assetToInstances`、`instanceToExposures`、`profileContextToExposures` 索引。资产页先读 asset，再展开所有位置和 reader；Agent 页先定位 profile/context，再取 exposure 和实体。两方向跳转传本地 ID 与 context，不传“最近绑定 ID”。

本机实体是当前 macOS 用户的可读事实，不等于当前 Hub 账户资产。受管来源只有验证清单的服务／账户／设备及 owner 关系后才能加上；ownerIds 不默认等同 bindingID。用户退出或换账户时删除云端 overlay 和旧 mutation，但保留授权的本机扫描结果；与旧账户有关的名称、版本、身份、绑定详情必须清除。

## 5. 真实目录的授权只读发现

### 5.1 独立 facade 与共享读原语

拟新增 `LocalAssetInventoryReader`、`ReadOnlyInventoryAuthorization` 和按产品／原生类型划分的 discovery adapter，放在 Core。GUI 只选择范围并消费结果，不写第二套发现逻辑。

现有 AgentDiscovery 调用 RealAgentGuard，不能直接用于真实默认目录；新 reader 接受受限的只读授权对象，只提供列举、lstat、readlink、打开普通文件读取等能力，不持有 DeploymentContext、FileBackend 写事务或 apply 接口。可抽取共用的只读节点读取原语；旧 AgentDiscovery、RootIdentity、DeploymentCore 的守卫和行为保持原样。用测试证明打开只读 inventory 不会连带放开真实部署。

不能仅把传入 homeRoot 换成某个临时别名或软链接来绕过 RealAgentGuard。新 reader 是明确设计的只读产品能力，授权范围与测试边界独立于部署。

### 5.2 profile、root 与扫描范围

2026-11-25 用户纠正后的启动行为：先读取自有精确安装记录并直接展示，再自动只读核验已知 Agent 资产目录／必要配置与已有本机项目映射；首次使用无需目录选择或候选勾选。新增 InventoryStartupCatalog 统一生成自动读取范围，GUI 不自行递归找目录。自定义 home／项目可显式添加，外部链接目标仍需独立授权。此前 build 6 的前置范围向导不再作为产品入口。Finder 启动不能假定继承 shell 环境；profile 保存配置根来源，不读取执行 shell profile，不自动启动 Agent 获取版本。无法从安全元信息确认版本则标未知。

默认只检查产品已知的资产目录和解释发现所必需的配置文件，不能遍历整个 `.codex`／`.claude` 配置树、会话记录或整个 Home。一个授权根只供指定 adapter 使用，不意味着里面所有文件都被识别为资产。项目范围来自用户已添加的项目，不能递归检索磁盘上的所有仓库。

现有 LogicalRoot 是部署输出枚举，**不是完整的本机输入来源目录**。只读 adapter 必须另外覆盖已知原生目录、自定义配置、共享目录和 manifest／preset 入口，不要求把所有读取来源加到可写 LogicalRoot 中。具体版本规则以现有兼容证据和新增只读测试确认为准，不复制一份 Node 编译器到客户端。

### 5.3 原生分类与读取者推导

扫描目录／必要配置 → 识别原生包、文件或配置槽 → 读取最少元数据 → 解析入口与实体 → 按 profile 和 context 生成 exposure。未知版本可展示物理候选，但不能默认标为 Agent 可发现。

- Skill 先按 native source 识别包及 SKILL.md；复用 Core parser 获取信息。原文件超出当前受限 YAML 方言时保留包和解析诊断，不把它从清单消失，也不修改文件使其通过发布校验。
- Command、Rule、preset 只能按原生入口和已确认元数据识别；启动指令、执行策略和普通 Markdown 不变成条件 Rule。
- 脚本只作为包文件信息，不执行；配置只解析所需字段，不记录或上传可能含凭据的原始内容。
- 读取者从本机 profile、兼容开关、manifest、搜索深度和项目上下文推导；服务器 `effectiveReaders` 或 Binding.targets 不能单独构成本机事实。
- 项目与全局同名候选全部保留。只有已验证的对应版本加载优先级才能标 shadowed；未知时显示冲突／优先级未确认，不自行选胜者。

### 5.4 软链接、共享目录和权限

分别记录入口的 lstat 身份、原始 linkTarget 与授权范围内解析的实体身份。对链接每一跳检查循环、最大跳数和授权边界；目标不在已授权 roots 时不继续读取，显示目标待授权。不能以“read only”为由自动跟随链接进入其他私有目录。

使用锚定目录和不跟随链接的文件打开原语，打开后验证对象类型／身份；读取前后变化返回“扫描期间发生变化”，不生成一致性证明。只读取普通文件，跳过 socket/FIFO/device。读取失败返回 issue，不能沿用现有 node 打开失败返回 nil 的行为来推断文件缺失。

授权被撤销或目录失效时该 root 标记不完整；已观察到的其他 root 仍可展示。profile/root 内发生重叠时可以共享实体读取，但 exposure、范围和错误各自保留。

### 5.5 预算、刷新与缓存

拟定默认预算：每 root 最多 10,000 个候选节点；单个元数据／配置文件最多 1 MiB；每轮读取元数据最多 32 MiB，root 扫描有 10 秒预算并可取消。达到限制返回 partial/limitReached 和已发现条目，不能显示为扫描完成。摘要按需计算，另有字节／时间预算，不对每个包默认读取所有文件。

默认进入本机页面时先展示已有本机安装记录，并检查标准资产目录、必要配置、已有映射项目及用户已添加范围；显式关闭的发现入口尊重持久设置，不再弹出前置目录向导。手动刷新复用同一协调器，切换视角不再扫描。profile 或授权改变时撤销旧 scanGeneration；迟到结果不进入新配置快照。工作在线程池／Task 中运行，避免阻塞 UI。build 8 排查修正：启动精确状态读取与授权准备同样放后台，构造函数不得进行文件 I/O；快照双向索引在后台一次构造，与快照一起发布，进度重绘复用筛选投影。设备身份／同步游标通过后台串行仓库操作，相同游标不重写文件；旧“记住密码”Security 调用也不在主线程等待。

只有完整成功扫描的 root 才能替换其此前存在集合并判定删除；partial/canceled 根保留旧项但标记过期和未重新确认。多个 root 的扫描不是文件系统原子快照，必须保留每个 root 的时间与覆盖状态，不能宣称同一时刻全盘一致。

持久化仅包含发现范围及明确排除、必要 bookmark、profile 和项目定位、UI 偏好；不保存资产正文，也不建立本地云端资产数据库。重启重新扫描；本机路径只用于本机 UI，日志按既有脱敏规范处理，不传给服务端。

## 6. Swift 模型与界面

### 6.1 模型生命周期

新增 `LocalInventoryModel` 持有 reader、不可变快照、选择、筛选和刷新状态；`LocalAssetsViewModel`、`AgentAssetsViewModel` 只做同快照投影。生命周期在本机应用层，不随 SessionModel 的重建销毁授权范围和事实清单。

新增 `CloudAssociationModel`／`BindingListModel` 及 mutation 协调器，保持账户作用域；复用 ReadTaskSlot，并检查 sessionEpoch、查询 revision、requestID。账户切换即时清空云端 overlay；本机模型绝不能借保留快照发布旧账户结果。

云端读取在本机快照之后异步进行；失败只影响关联区。进入未登录态仍能显示本机根、profile、文件元数据；授权选择与用户退出云端账户无关。现有 Editor、云端资源库继续受认证控制，不能为本机页面开放整个应用的远端写权限。

### 6.2 页面与导航

MainView／路由增加明确的“本机资产”和“Agents”入口，现有资源库标为“云端资产库”，保留项目管理。Agent 页面选择 profile 后进入资产列表，范围筛选在页内完成，不再把“全局绑定列表”当主页面。需要调整当前登录门控，使本机两入口在 signedOut 时可用。

本机资产列表主列为名称／类型、位置、关联 Agent、来源及状态。Agent 资产列表主列为名称／类型、读取入口、实体位置／来源范围和可见性。共享包显示共享标识；单路径就直接可见，多路径可展开；不将路径藏到诊断页。

选择资产时保存 `localAssetID + instanceID?`；从 Agent 跳转带 exposureID/profile/context，返回时保持筛选和定位。资料缺失或刷新删除目标时显示“该位置已不存在／尚未重新确认”，不跳到同名的另一项。

拟新增 `LocalAssetsView`、`AgentsView`、`AgentAssetsView`、`InstalledAssetDetailView`；共享位置行、来源徽标和云端关联组件。复制路径、Finder 定位使用明确选中的入口或实体，不执行资产内容。云端资产详情的 bindingsTab 复用关联组件，不复用本机清单数据源。

### 6.3 本机证据与操作

读取 InstallManifest 仅用于添加历史管理证据、历史 revision 和缺失记录；没有清单不妨碍列出发现的文件。实施核实：当前 InstallRecord 只有 logicalRoot／relativePath／revisionId／contentDigest／generation／ownerIds 等，没有 service／account／device／assetId，也没有可认证的 owner→binding 映射。因此旧清单只能显示“存在历史管理记录，归属未验证”，不能据此标记当前账户受管或建立 CloudAssociation；可信映射需要另行验证的服务、账户、设备和资产证据。损坏清单只影响管理证据，不能让整个本机列表失败。

已有本机记录在主列表显示，不要求用户再手动选择清单文件；缺失／待核验历史与已确认实体明确区分。安装记录读取不能用 installations.json 设备身份或云端绑定代替；现有 debug-sandbox 的测试清单也不纳入真实安装记录。

默认操作为刷新、查看元数据／文件清单、复制路径、Finder 定位、跳到关联 Agent／资产以及查看可信云端关联。只有明确进入“云端绑定设置”才出现关系启停、版本策略和解绑，并说明不改变本机文件。

未落盘意图单独在云端关联区域展示，可注明“本机尚未发现；扫描范围完整性见详情”；不完整范围不直接判定未安装。不同实例有不同本地版本时逐项显示，不以一个云端 resolvedRevisionId 覆盖所有实例。

不新增安装／卸载／本地启停按钮；不调用 apply、applyIfOpen、applyFixture 或删除路径。未来文件操作必须以安装实例、入口和共享读取关系设计，不能直接把 DELETE binding 映射成文件卸载。

## 7. 云端关联与绑定管理接口

本节延续原计划中的绑定管理能力，作为可选关联层。它解决“云端绑定有哪些、如何修改”，不负责“本机有什么”。没有登录、新接口尚未上线、网络失败时，第 4～6 节仍可独立工作。

本机到云端的权威映射来自已验证所有权；同名／同摘要只是候选，不自动产生 CloudAssociation。本期不向服务器上传本机全量文件、绝对路径或扫描结果。下列接口已实施，自动化与隔离测试 PostgreSQL 验证通过；本轮未发布生产服务端。

### 7.1 `GET /api/v1/bindings`

PAT 认证，属主只能来自认证 principal。查询参数全部由 DTO 校验：

| 参数 | 规则 |
|---|---|
| `scope` | 可选 `user/project`；关联区域按全局／项目筛选；云端资产详情可省略 |
| `assetId`、`projectId` | 可选资源 ID；projectId 与 user 冲突返回 400；资源不得跨账户 |
| `product` | 可选四种已知 Agent；按 targets 中任一产品匹配，不裁剪响应目标数组 |
| `assetKind` | 可选已知类型；按云端关联类型筛选，不限制本机清单类型 |
| `q` | 可选，trim 后最长 200 字符；标题／slug 子串搜索，参数化查询，LIKE 通配符按字面处理 |
| `enabled` | 可选精确 `true/false`，省略表示包含启用和停用 |
| `includeDeleted` | 默认 false；true 同时返回 tombstone，不能把 disabled 当成 deleted |
| `deviceId` | 可选；验证属于当前账户，用于附带此设备订阅，不作为绑定过滤条件 |
| `cursor`、`limit` | 沿用十进制 offset 字符串，默认 0/50，limit 1…100，复用 pageWindow 的安全整数限制 |
| `snapshotCursor` | 后续页必填，首屏省略；十进制 sync cursor，具体规则见下节 |

拟新增类型：`BindingListQuery`、`BindingManagementItem`、`BindingManagementPage`。

```text
BindingManagementPage {
  items: BindingManagementItem[]
  nextCursor: DecimalString | null
  total: nonnegative safe integer
  deviceId: Id | null
  snapshotCursor: DecimalString
}

BindingManagementItem {
  binding: Binding                    // 复用当前响应，完整 targets
  tombstonedAt: IsoDateTime | null
  resolvedRevisionId: Id | null
  asset: Asset | null                  // 现有资产元数据，不包含正文／内容包
  subscription: DeviceSubscription | null
}
```

`deviceId=null` 时 subscription 不适用；有 deviceId 且 subscription=null 才表示此设备没有订阅记录。请求设备无权限返回 404，不能降级成“未加入”。已有订阅即使停用或 tombstone 也返回。云端 asset 缺失保留关联行并只读提示；不得返回别的账户的资产。当前外键通常阻止孤儿记录，但响应不能通过丢行隐瞒异常。

Binding 原 DTO 暂不新增字段，避免旧接口无故改形；管理所需的新字段全部在 wrapper 中。三个契约位置同步新增：dto schema 和 `src/index.ts` 导出、`tests/fixtures/contract`、Swift Contract Codable。Swift response enum 保留未知值。

### 7.2 分页与一致性

查询按 `createdAt ASC, id ASC` 稳定排序，绑定为分页单位，不能对展开后的 targets 做 limit。同一 repeatable-read 只读事务内读取该用户 sync cursor、COUNT、绑定页、关联资产和指定设备订阅，所有关联带 userId 校验。

实施核实：原有 asset 元数据 PATCH／DELETE 未追加 sync event，标题／slug 变化会影响绑定筛选而不推进 cursor；本期把这两项变更和 asset sync event 纳入同一事务，补齐分页变化检测的前提。

第一页返回 snapshotCursor；后续页在同一事务快照中比较当前用户 cursor。不同则返回 `409 CONFLICT`，details.reason 为 `BINDING_LIST_STALE`，不返回混合页。它是“检测变化后重读”，不是长期保留数据库快照。其他账户变化不影响本列表；同账户无关资源变更可能导致保守刷新，接受这一取舍。

云端关联筛选变化或 mutation 成功后丢弃旧分页 cursor，从第一页重新读取；加载更多失败不累计 total。snapshot 过期最多自动重新读取一次 GET，持续变化时提示手动刷新，避免循环。这里的只读重试不适用于 mutation。

### 7.3 服务端实现位置和索引

`deploy.routes.ts` 保持薄 route；新增列表 service 和纯查询校验／投影函数，复杂读取可拆为 `binding-list.service.ts`、`binding-list-logic.ts`。不把 UI label 或本机绝对路径加入响应。

复用现有 bindings、assets、deviceSubscriptions、syncCounters 表，无历史绑定重建。按查询计划评估 `(user_id, scope, created_at, id)` 索引；targets 的 JSONB 查询先用参数化匹配，只有真实查询计划证明需要时增加 GIN。若改 schema，只改 `db/schema.ts`，通过 `pnpm --filter @agent-hub/server migrate:generate` 生成迁移，不手写锁文件或业务建表。

### 7.4 复用操作

| 用户动作 | API 与前置条件 |
|---|---|
| 启用／停用 | PATCH binding，body 含最新 baseGeneration 与 enabled；相同值前端不发无效 PATCH |
| 固定／跟随最新 | PATCH revisionSelector；固定版本先验证属于该资产；重新读取 resolvedRevisionId |
| 移除部分目标 | PATCH 完整剩余 targets 与 baseGeneration；保留其原有 surface/nativeEntry，不能只提交当前产品过滤后的数组 |
| 解除整条／移除最后目标 | DELETE binding，增加下述条件头支持 |
| 加入此 Mac | PUT subscription，已有项使用其 generation，新项用 `"0"`；user 范围沿用 `[thisDeviceID]` 的 localInstanceIds 约定 |
| 暂停／恢复此 Mac | PUT subscription，保留 localInstanceIds，切换 enabled，`tombstone=false` |

暂停使用 enabled=false，不使用不可逆的 subscription tombstone。现有已 tombstone 订阅不允许自动复活，界面明确显示“订阅已终止”，禁用恢复并保留诊断；重建该关系的策略不在本期自动执行。绑定已 tombstone 时不可新增／启用订阅；在 putSubscription 内补充同事务绑定状态核验，避免当前接口允许此组合。

### 7.5 条件删除

当前 DELETE 未带 generation。新增可选 `If-Match: "<generation>"` 强条件头；新版 GUI 必须发送。格式错误返回 400；行锁内比较，值过期返回现有 `409 CONFLICT`（details.generation）。此处明确沿用现有 generation 冲突协议，不把它声称为通用 HTTP ETag 缓存机制。

未带头的旧客户端维持原语义，以兼容旧 CLI；文档注明旧调用不具备条件删除保证。新版先按 ID 读取最新状态，再展示目标影响范围；最终仍靠服务端行锁和 generation 防止确认后竞争。远端已解除时读取列表确认 tombstone 后报告状态，不盲重删。

### 7.6 创建幂等与重复记录

当前 GUI 虽传 Idempotency-Key，但绑定创建 route 没有消费它。扩展 POST bindings，读取可选该头并使用现有 idempotencyKeys 表，operation 单独命名为 `binding.create`。key 校验、canonical 请求摘要及并发唯一约束沿用已有模式。

同用户同 key 同请求重放返回首次确认的 Binding；不同请求返回 `409 IDEMPOTENCY_REPLAY`。创建 binding、appendSync、保存幂等结果在同一事务提交；并发唯一冲突回滚整笔事务后读取重放结果。无 key 的旧客户端保持兼容。

GUI 为一次逻辑创建保存同一个 key 和请求快照，失败重试不能重新生成 key。改请求则开始新意图。重启后不自动重放不确定创建，先查账户列表。创建成功后即记录 bindingID，再单独订阅；订阅失败不删除绑定、不再次 POST。

幂等只解决同一次请求重试，不是业务唯一约束。创建前查已有关系可减少误点，但跨客户端仍可能形成不同 ID 的同目标绑定。本期展示全部历史／并发重复项并提示管理，不新增会强制合并旧数据的唯一约束。

### 7.7 失败、超时与未知值

Binding PATCH、subscription PUT 沿用 generation，并将服务端响应作为结果。订阅 PUT 超时先通过管理列表读取真实订阅：若目标状态已存在则接受，不无条件以新 generation 重写；若不一致交由用户重试。DELETE 超时同理查看 tombstone。

多目标操作前展示所有目标；若含未知目标，不执行目标数组或版本的整体编辑，避免把保留的未知响应值发回严格请求 DTO。整条 enabled=false 和条件 DELETE 不需重编码未知字段，可单独提供。产品支持信息与部署门禁独立，不能通过关系管理使不支持类型可安装。

## 8. 发布、兼容与回退

1. 本机 discovery／两个视角可在旧服务端或无服务端下交付；不用等绑定 API 才能展示实际资产。新关联接口不支持时仅该区域显示“服务端需要升级”；500、超时、401 不误判为版本问题。
2. 云端管理按 DTO／共享 fixtures → service／可选迁移 → Swift client 的顺序上线。既有绑定与订阅不重建、不自动合并，历史 enabled/tombstone/version/targets 保留。
3. 本机 profile／授权目录是新增少量配置；不移动或修改用户资产、不把扫描结果变成受管清单。缺少归属证据的旧 manifest 不自动升级为可信当前账户所有权。
4. 凭据沿用第 3.4 节显式重登迁移；应用替换不碰用户目录、服务器记录或不可读旧凭据。不要求备份旧应用包，亦不因此删除已有部署 baseline／恢复日志。
5. 回退 GUI 不撤销云端关系变更、不删除新授权元数据；旧版可能需重新登录。回退 server 后本机视图继续可用，关联能力明确降级，不用空列表掩盖失败。

## 9. 验证与实施顺序

### 9.1 验证矩阵

| 层次 | 场景 | 需求验收 |
|---|---|---|
| Credential Core/UI | 错误分类、后端查询、epoch/version、重试不签 PAT、logout、升级重登、真实 Keychain 重启 | A-C01～A-C05 |
| Core 只读发现 | 真实目录授权语义用临时 roots 模拟；metadata、包聚合、原生 slot、普通文件边界、超限、取消、不运行脚本 | A-A01、A-A02、A-D02～A-D04 |
| Core identity/exposure | 共享实体、多链接、独立副本、同名不同版本、自定义 home、项目继承／覆盖证据、循环／越界链接 | A-A02、A-A03、A-P01～A-P03、A-D03 |
| 清单关联 | 无清单、其他账户清单、损坏／过期清单、实际文件缺失；同名／摘要不能自动纳管 | A-A01、A-A04、A-S01 |
| 双视角 UI/model | 同快照计数、双向定位、路径可见、部分扫描状态、刷新删除、未登录／断网、退出清除云端 overlay | A-P03、A-D01、A-D02 |
| DTO/Swift Contract | 管理页 null 订阅、未知枚举、tombstone、大 generation、分页及错误夹具三方一致 | A-B01、A-B03 |
| Server PostgreSQL | 属主、snapshot、条件删除、创建幂等、绑定 tombstone 的订阅前置条件 | A-B01～A-B03 |
| 云端关系 UI | 历史多 Agent 绑定、部分失败只重试订阅、并发／超时、不影响本机文件与计数 | A-B01～A-B03 |
| 原生实机 | 两个实际构建 A→B 升级、Keychain 重启、真实授权目录只读盘点、无 Hub 记录资产、键盘／读屏、Finder 定位 | A-C01、A-C04、A-A01、A-A03、A-P01、A-D01 |
| 既有门禁回归 | 新只读授权不能传入部署；AgentDiscovery/RealAgentGuard 旧测试保持；中文 Skill 导入保存编译保持 | A-D03、A-D04、A-S02 |

最小端到端样本：一个有可信 Hub 清单的 Skill、一个手工安装的 Skill、一个其他工具安装的 Skill；一个实体有两个 Agent 入口、一个同名独立副本、一份项目覆盖候选、一个断链，以及一个只有云端绑定而无本机文件的资产。先不登录完成盘点和双向导航，再登录确认只增加云端关联，不改变本机存在数量。

Server 测试遵守仓库测试库与桶隔离；无桶密钥时显式列文件并排除 upload.integration.test.ts。Swift 针对 Core/UI/Contract 跑有意义的专项，涉及 CLI 公共 API 再覆盖 CLI；发行脚本改变时跑其 Python 单测。真实 Keychain 用专用测试项，只清理本次精确项，不枚举导出用户凭据。最低 macOS 14 未实测时记未通过，不能以开发机结果替代。

### 9.2 工作包与完成门槛

| 工作包 | 产物 | 依赖与通过条件 |
|---|---|---|
| W1 凭据修复 | 后端选择、原始错误、显式重试、设置页、真实存取重启证据 | 独立推进；A-C01～A-C05 |
| W2 本机发现基础 | 只读授权、profile/root catalog、资产实例、原生 adapters、共享入口和扫描覆盖状态 | 不依赖云端 API；真实受限目录可读，旧部署守卫保持 |
| W3 双视角管理 | 同一 inventory 的资产和 Agent 索引、主列表路径、详情、筛选、双向导航、未登录访问 | W2；非受管资产能完整展示，不只显示绑定或清单 |
| W4 云端关联与关系操作 | DTO/列表 API/分页、幂等和条件变更、所有权 overlay、已有绑定管理 | W2/W3 以外的补充；云端失效不阻塞本机；不修改物理文件 |
| W5 整体验收与安装包 | 双构建升级、真实钥匙串、真实目录盘点、只读边界和多 Agent 样本报告 | W1～W4；两视角回答用户的两个问题，所有计数有本机证据 |

本轮已实施运行代码、完成临时目录自动化及真实有限本机只读发现，未部署生产 API。实际本机扫描属于 Core 系统实测，不能替代正式应用内双视角导航验收；用户本次未授予界面控制权限，相关门槛保持待验。完整分层证据见[实施及安装记录](../implementation/validation/macos-credentials-global-agents.md)。
