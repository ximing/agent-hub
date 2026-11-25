> **历史文档，归档于 2026-11-25。** 这不是当前产品要求，也不是续作入口。当前边界见 [产品主线](../../product-core-workflow.md)、[技术方案](../../architecture.md) 和 [开发指南](../../development.md)。正文里的「不落盘」「目录尚未创建」「现在开始实现」「正式部署门禁保持关闭」是编写当时的记录，不要照做。

# macOS 成熟组件复用与基础设施收敛技术方案

计划原文保留。执行结果见 [交付汇总](../implementation/macos-reuse-result.md)。RR-16（Sparkle）与 RR-17（Helper/通知）仍未实施。下文「待实施」和「接口尚未存在」是 2026-11-23 方案编写时的状态。

日期：2026-11-23。状态：待实施技术方案。依据：[深入盘点](../research/macos-reuse-deep-audit.md)及其四份专项、[首轮组件报告](../research/macos-component-reuse.md)。配套：[实施任务与64项映射](macos-reuse-migration-plan.md)。

## 1. 目标与本次决策

采用 **原生系统底座 + 现有模块边界 + 少量专项依赖**。先统一重复的协议与传输实现，再替换通用算法和CLI语法，随后补齐凭据、交互及发行能力。保留macOS14最低系统、Swift6工具链和既有服务器权威数据架构。

本文将盘点中的建议收敛为实现决策，不把所有候选都加入依赖。所有新接口名和新增文件名是设计名称，尚未存在；接口表描述职责与输入输出，不是已通过编译的Swift声明。

| 决策 | 采用方式 |
|---|---|
| 网络 | 保留URLSession与HTTPTransport；新增独立有界读取接口；统一用途配置和取消语义 |
| 协议编码 | Contract承接唯一owner-set canonical实现；另明确产物tree摘要的UTF-16排序协议 |
| Skill编辑 | Core作为唯一编辑/解析实现；UI保留入口、诊断及草稿绑定，移除确认不再需要的回退 |
| CLI | ArgumentParser 1.8.2为首批精确版本候选，只替换语法层；兼容验证通过后成为正式依赖 |
| diff | 标准库difference配业务行模型、后台计算、规模限制和缓存；保留现有展示 |
| 状态与日志 | Observation、Swift concurrency、轻量时间/ID注入；系统OSLog；保留业务Activity和恢复journal |
| 凭据 | Security/Keychain薄封装，先实现GUI会话恢复；凭据不进入UserDefaults |
| 界面 | 保留Hub入口和主题；逐项验证原生radio/List/Picker；集中目录选择、时间与草稿处置 |
| TOML/YAML | TOMLDecoder 0.4.5、Yams 6.2.2先做语义验证，达到门槛才接入；不整文件重编码 |
| 发行 | 后续采用Xcode App target承接正式bundle与签名；发行就绪后接Sparkle 2.10.1；Helper独立阶段 |

本方案不开放正式部署门禁，不把 `applyFixture` 变成正式部署入口，不扩大四端CLI能力声明。服务器票据的新增接口属于本方案的契约补齐；服务器其他业务和部署协议仍遵循[既有架构](../../architecture.md)、[部署协议](../../deployment-protocol.md)与[兼容矩阵](../../compatibility.md)。

## 2. 模块与依赖边界

继续保留现有五个Swift Package，不增加通用基础设施大包。实现阶段按职责在现有target内新增文件：

| 所属层 | 建议新增/收敛的组件 | 允许依赖 | 调用关系与限制 |
|---|---|---|---|
| AgentHubContract | ContractCanonical、OwnerSetDigestInput、ArtifactDownloadTicket契约模型 | Foundation、CryptoKit | 规范字节与wire模型，不依赖Core、FileBackend、UI |
| AgentHubCore | BoundedHTTPTransport、NetworkSessionFactory、ArtifactDownloader、ArtifactEnvelopeDecoder、Core时间/ID注入 | Contract、Foundation、CryptoKit | 下载与验证不写目标配置；HubAPIClient继续承接路由/认证 |
| AgentHubCore | SkillPackageValidation、TOML/YAML适配器、内部fd摘要helper | 原有依赖；解析包仅在验证通过后加入 | 公开编辑入口保持，文件发布继续调用FileBackend |
| AgentHubCore | CredentialStore协议、KeychainCredentialStore | Security、Foundation | 只管理有限凭据操作，SessionModel决定登录状态 |
| FileBackend | 内部fd增量摘要helper | Darwin、CryptoKit | 独立低层，不为共享几行读循环反向依赖Core/Contract |
| AgentHubUI | DiffService、读取任务管理、Session恢复协调、DraftTransitionCoordinator | Core、Contract、Observation | 保留领域模型，避免把第三方类型暴露给业务状态 |
| AgentHubApp | Hub原生组件内部适配、DirectorySelectionService、窗口关闭适配 | UI、SwiftUI、AppKit | 负责呈现、焦点、实际窗口与目录面板，不下沉到Core |
| AgentHubCLICore | ArgumentParser命令定义、CLICompatibilityAdapter | Core、Contract、ArgumentParser | 保留CLIResult/Envelope/CLIFailure，库不退出进程或自行打印 |

应用入口继续通过构造器装配依赖。生产实现与内存fake使用相同协议；GUI和CLI共用Core能力，但不强迫二者共用展示状态、错误文字或凭据访问策略。

## 3. 协议编码与内部重复收敛

### 3.1 Owner-set唯一canonical实现

在Contract增加 `OwnerSetDigestInput`，包含ownerId、generation、resolvedRevisionId、digest、semantics五个原始字符串，以及 `ContractCanonical.ownerSetDigest(inputs)`。五字段保持public var，并提供与旧Member参数相同的public init，以满足既有可变字段和初始化调用的源兼容。它是规范编码输入，不是放宽校验的wire DTO；调用者继续完成各自模型验证。

唯一实现按当前冻结规则生成每个JSON数组行，对**完整行**按UTF-16码元排序，LF连接，小写SHA-256。不转换generation为整数，不做Unicode规范化，不去重，不使用默认JSONEncoder替代约定转义。

Contract内部OwnerSetDigest转发新facade；Core保留 `OwnerSetCanonical.Member` 的源兼容入口（可typealias到新输入）及 `hex` 转发。先不删除或废弃公开入口；DeploymentCore预检继续校验摘要。跨语言fixtures通过后才删除两份私有编码副本。

### 3.2 Skill编辑统一到Core

保留UI `SkillPackageEditing` 入口、`issues(files:slug:)`、中文诊断映射、提示顺序和失败时草稿保留。frontmatter/replace/add/remove/setExecutable直接委托Core；移除确认不再触发的 `isUnimplemented`、第二套parser和私有fallback，不按563行整文件删除。

先建立“当前实际Core路径”的行为矩阵。Core与旧UI fallback的路径、大小验证并非完全等价；若发现Core缺少必要校验，作为独立Core契约修正列出fixture和预期，不靠保留不可达fallback兜底。必要时新增 `SkillPackageValidation.validateDraft` 返回既有SkillIntakeError集合，UI只负责映射。此步骤不同时接入Yams或扩大可接受方言。

### 3.3 fd增量摘要

Core与FileBackend各自保留小型内部helper，采用64KiB缓冲，CryptoKit update/finalize，EINTR重试，读取错误抛出；调用者拥有和关闭fd。helper从当前偏移读取，不按路径重开、不关闭、不隐式rewind；生产入口需明确以offset0调用。

只读Discovery摘要在分块间检查取消；Backend事务内摘要首批仅改增量内核，保持原取消语义，不因继承UI Task取消在保全/替换后抛普通CancellationError并误报“未写入”。后续若扩展事务取消，需定义journal安全checkpoint与recoveryRequired映射，恢复任务独立于已取消UI任务。不要用 `@unchecked Sendable` 让共享fd跨并发任务。需要返回正文的读取仍保留Data，仅hash用途改为增量。保留现有身份核验；如新增前后fstat检查，单列字段与策略，不宣称相同size/mtime证明没有并发外写。

## 4. 网络、下载与错误模型

### 4.1 保留Data接口，新增有界接口

现有 `HTTPTransport.send(URLRequest) → (Data, HTTPURLResponse)` 保持兼容，继续支持HubAPIClient和现有fake。新增 `BoundedHTTPTransport.read(request, budget) → BoundedHTTPResponse`，结果含受限Data、HTTP响应和实际交付字节数。

生产有界实现使用URLSession的接收delegate，以便在响应头到达时检查HTTP、在接收块中计数，并在超限/取消/截止时明确cancel底层任务。AsyncBytes可以作为对照实现，但退出迭代不能被当作已证明底层任务释放。实现不向调用方返回无法管理生命周期的裸字节流。完成、超限和取消存在竞态，内部只允许一个终态，continuation只恢复一次并释放底层任务/缓冲。

HTTPTransport不伪装提供进度、上传或流式输出；这些需求成立时扩展专用接口。GitHubHTTPSRepositorySource继续遵守现有GitHubRepositorySource边界，内部注入有界transport，不再新增一套相同公开协议。普通Hub JSON响应的限额另按路由梳理，不把artifact限额当作全部API的通用限制。

### 4.2 用途配置与资源预算

NetworkSessionFactory区分Hub API、GitHub API、GitHub raw、artifact四种用途，复用配置实现但创建隔离实例：ephemeral、无URLCache/Cookie/自动凭据存储。Hub PAT只由HubAPIClient为中心API构造；GitHub与对象下载不继承Hub认证头。原有显式Hub服务地址策略保留；外部下载使用HTTPS，HTTP仅通过测试配置启用。

初期同origin重定向最多3次，禁止HTTPS降级；跨origin默认拒绝。GitHub API/raw按用途指定目标，存储CDN例外通过明确origin配置启用，不推测通配域名。origin按scheme/host/有效port计算，Hub自身重定向也不把PAT带到其他origin。

下列是**本方案提出的客户端默认值**，不是服务端能力上限或已测性能承诺：

| 场景 | 默认预算 | 说明 |
|---|---|---|
| GitHub单blob | 1MiB正文 | 沿现有Skill intake单文件约束，实际交付字节计数 |
| GitHub tree元数据 | 独立8MiB响应体 | 不能靠包内200文件限额约束整仓tree响应 |
| Skill intake包 | 8MiB / 200文件 | 保留当前规则，路径及UTF-8另验 |
| 首批artifact验证适配器 | envelope响应体64MiB；解码单文件1MiB、总内容8MiB、200文件 | 明确支持子集，超出返回UNSUPPORTED及本地原因，不声称覆盖所有服务器合法artifact |
| 新有界请求 | 空闲30秒、资源120秒、调用总deadline120秒 | 总耗时用ContinuousClock；这些值不自动改写所有旧Hub请求 |

Content-Length仅可提前拒绝，不能代替实际读取计数；URLSession交付的body字节与压缩传输字节不同。JSON转义可能扩大响应体，wire与解码内容预算必须分开。服务器上传限制实际为单文件16MiB、解包64MiB等（见 `apps/server/src/uploads/limits.ts`），与Skill intake不同；正式部署覆盖全量内容前需单独统一预算和解析内存方案，本方案不悄然放宽客户端支持范围。

### 4.3 取消、轮询与重试

传输层保留CancellationError、URLError.cancelled，不把它们先转成错误字符串。其他传输错误保留内部原因分类和经筛选的状态信息，到GUI/CLI边界才映射展示。GUI读取取消不弹通用未知失败，requestID/查询匹配仍防止旧结果覆盖。CLI保持现有失败信封与退出码，取消走已有网络失败通道，不能因换库直接出现默认进程退出行为。

首批自动重试默认关闭。读取GET若后续需要重试，须显式登记策略，最多2次总尝试；Retry-After、截止时间和取消共同约束等待。POST/PATCH、compile、begin、receipt不通用自动重放。重试不得重新生成幂等键或重做本地文件变更；写请求不确定结果进入查询/对账状态。

Job轮询复用可注入等待，首批保留当前12次、一秒间隔规则，明确终态、非终态与超时；改总deadline/退避策略另立行为变更。墙上时间用于票据/计划绝对到期，单调时钟用于等待与经过时长。

## 5. 产物身份与摘要契约补齐

### 5.1 当前行为及必须纠正的理解

`apps/server/src/jobs/compile-artifact.ts` 的packArtifact先计算内容摘要，再JSON.stringify envelope作为下载体：file摘要为UTF-8 text的SHA-256；tree摘要为排序后 `path + " " + sha256(text)` 各行LF连接再SHA-256。**ticket.digest不是JSON响应原字节的SHA-256。** plan-logic的operation.outputDigest引用该内容摘要。

服务器tree路径用JavaScript UTF-16排序；Core现有ContentDigest.treeHashes用Swift默认字符串排序，不能推定非ASCII路径始终一致。Contract新增 `artifactTreeDigestV1` 的规范facade，按服务器路径UTF-16顺序计算，并加入非BMP/组合字符跨语言fixture。还需覆盖 `é.txt` 与 `e\u0301.txt` 同时出现：Swift字典可能折叠规范等价String键，首批不承诺支持这种树；解码后内容摘要必须与服务端原始路径摘要一致，否则拒绝，不normalize/覆盖后继续。若未来必须支持，需原始UTF-8键表示及目标文件系统碰撞策略，另立协议与存储适配。

owner-set按“完整canonical行”排序，artifact tree按“原始路径”排序，两者不能因共用比较器而混用排序对象。现有本地manifest/baseline若使用旧tree算法，不静默重解释或重写。首批新helper只用于新artifact验证；正式接入Core目录验证前，单独设计摘要版本/旧状态迁移，无法确定算法的记录进入恢复核验。

### 5.2 按冻结artifact取票据

新增独立接口 `GET /api/v1/artifacts/{artifactId}/download`，返回必填 `{artifactId, revisionId, url, digest, expiresAt}`，响应设置 `Cache-Control: no-store`。服务端按认证userId和精确artifactId查询，检查不可变对象键；不得退回“该revision最新artifact”。沿用HTTP错误结构；新增TS/Swift DTO和共享fixtures，不改变旧revision下载接口的响应。

客户端建立 `FrozenArtifactExpectation`：planID/planDigest、operationID、artifactID、该operation ownerIds对应的冻结resolvedRevisionIDs集合、outputDigest、adapterDigest、expectedPayloadKind与planExpiry。ownerIds必须完整且唯一映射到ownerSet，重复或缺失即拒绝，不能compactMap静默缩小集合。输入必须来自完整冻结计划；不读取browser当前Head、不默认取first owner。ticket.artifactId必须相符，revisionId必须属于该冻结集合，digest必须等于operation.outputDigest。artifactId是精确对象身份，内容摘要相同不能代替adapter/profile身份绑定。

旧 `artifactURL(revisionId:)` 保留兼容调用期间不得接入正式下载；生产适配器不静默回退旧接口。新接口缺失、artifact为空或身份无法关联时拒绝，不尝试猜测其他产物。

### 5.3 验证流水线

ArtifactDownloader接收冻结上下文、完整ticket与显式ArtifactLimits，返回 `ValidatedArtifactPayload`（file/tree类型、受限文件字节、验证身份与摘要），不写Agent目标、不调用applyFixture。

验证顺序：

1. 核对计划及票据到期、artifact/revision/摘要绑定与允许的下载URL；有界接收成功后再次核对到期。
2. 使用Foundation typed decoder按明确envelope schema解码，只接受file/text或tree/files的互斥组合，拒绝未知layout、类型不符、路径/文件数/解码量超限。v1按解码后的内容模型验证，不承诺检测原始JSON字面重复键或认证唯一序列化；不因此新增JSON parser。验证和后续消费必须使用同一份不可变typed payload，不二次解析原始JSON、不直接安装raw envelope；若未来要求字面唯一性，另立versioned envelope/wireDigest契约。
3. file重算正文摘要；tree按协议facade重算摘要，与ticket和operation三方一致。未知envelope不作为raw bytes继续部署，删除现调试payloadFiles的宽松fallback只在专门迁移中进行。
4. expectedPayloadKind必须匹配：upsertManagedFile只接file，replaceManagedDirectory只接tree。输出仅供已验证操作的payload，不用统一下载逻辑模拟preset、symlink或manifest entry等其他操作语义。对这些操作保留各自校验及能力门禁；摘要相同不能代替layout匹配。

本方案交付到“可独立验证的下载服务”，不自动把它连到正式apply。将来正式部署仍按部署协议：下载验证 → 锁内重新发现/核验 → 在线begin → 首次写入前核验 → journal/FileBackend操作 → receipt。当前调试路径的begin先后不能当作该正式顺序。

首批有界内存实现不产生下载临时文件。若后续增加文件staging，使用私有独占创建与结构化租约；普通下载清理只能处理未移交的租约，进入恢复journal的材料由恢复协议管理，不能按临时文件TTL删除。

## 6. TOML与YAML适配方案

| 适配器 | 最小职责 | 通过门槛 | 不通过时处理 |
|---|---|---|---|
| TomlSyntaxValidating，首选TOMLDecoder 0.4.5 | 完整语法/目标值验证，不提供无损writer或位置CST | 输入parse；受限patch定位正确；输出parse；目标两键等于请求；非允许区字节不变 | 保留当前受限writer与正式门禁；无法安全定位的合法TOML明确拒绝，不整文件serialize |
| PresetPatchPlanner | 生成目标slot两键的精确允许编辑范围和replacement | table/dotted-key支持子集有fixture；重复/歧义拒绝；恢复按baseline两键原状态 | 不推测quoted-key/多行/inline-table等未验证形式，失败不落盘 |
| SkillHeadDecoding，候选Yams 6.2.2 | 仅head通用语法解析，外层保持delimiter、body、CR/NUL及业务检查 | 旧有效语料字段/正文一致；旧无效仍拒绝；duplicate、多文档、标量类型、tag/anchor/alias/merge、深度/字节上限均有明确定义 | 保留唯一旧Core parser；不能“双解析取较宽松成功”，也不靠扫描几个符号假装识别禁用语法 |

TOML流程是原文验证 → 支持子集精确定位 → 内存patch → 输出语义和允许区检查 → preimage/门禁检查 → FileBackend发布。补丁跨度使用原始UTF-8字节并检查边界，避免String规范化改变非托管内容。TOMLDecoder不负责生成跨度；若自有定位器无法证明范围正确，就拒绝该输入。

Yams先在测试/隔离验证中做shadow对照，不在生产请求里并行运行两个parser后接受任一成功。若公共API不能在适当阶段可靠拒绝禁用语法，或需要继续自写大半YAML lexer，结论为不采用。Yams变更与UI回退清理分开PR。

## 7. CLI语法迁移

保留 `AgentHubCLI.run(arguments:environment:session:) → CLIResult` 作为可测试入口，Envelope与CLIFailure继续唯一决定stdout/stderr、JSON和退出码。ArgumentParser只生成类型化命令/选项，使用可捕获的解析接口；不调用默认main/exit/自动打印路径。业务执行方法继续调用Core。

冻结当前七类命令及以下兼容性：单值valueFlags重复拒绝，tag可重复；json/favorite重复目前允许；支持 `--x=value`、`--x value`、`--`、现有全局选项位置、环境优先级与禁password flag。help优先级、空参退出2、JSON失败stdout单信封且stderr空、文本失败stderr、显式null和退出码2–8均有对照样本。

CLICompatibilityAdapter只保留库无法直接表达的旧语法检查、环境解析和机器接口映射；ArgumentParser typed声明作为语法事实源，兼容层只保留重复/位置/环境等少量legacy策略元数据，通过对照测试防漂移，不依赖库私有反射或新建schema生成器。新旧parser只在测试对照；生产切换后保留可回退的旧提交，不在失败时自动换解析器再执行副作用。错误文字允许改善，稳定错误code、结构、退出码和参数接受/拒绝集合保持。

## 8. 并发、diff与可观测性

### 8.1 最小依赖注入与任务生命周期

现有构造器注入增加 `now`、`makeUUID`、可取消等待；生产由Date/UUID/ContinuousClock实现，测试使用受控值。保持读取latest-wins与写操作逐项结果两种不同状态机，不引入万能Loadable或TCA。读取按kind/query/cursor/revision身份持有任务，启动新读取时取消旧任务，requestID仍校验；写操作不能因关闭页面就被标记回滚。

### 8.2 DiffService

输入为不可变的旧/新正文、两侧revision身份和文本摘要；输出为ready(TextDiff行模型)、tooLarge或canceled。计算离开MainActor，同一比较最多一个活动计算；只丢弃旧任务结果不能避免同步计算占CPU，因此在调用标准库前做规模保护，不并发堆积不可中断的difference调用。

首版拟定总UTF-8输入2MiB、每侧最多20,000行；先剥离完全相同前后缀，剩余两侧行数乘积超过2,000,000则降级为原文查看及明确提示。乘法先防溢出。此阈值是保守工程默认，需在基线机测量后调整；1万行少量修改在可裁剪时应通过，全不同大文本可降级。标准库同步计算不承诺细粒度取消或线性最坏性能。

保留换行元数据、旧/新行号、空文本、Unicode和“可重建目标文本”不变量。等价编辑路径允许与旧LCS不同，但需要明确tie-break接受规则，不直接删掉旧测试。最多缓存4组且总估算8MiB的比较结果，按文本摘要/revision pair键控；账户或服务切换清空，不持久化正文缓存。超大diff采用tooLarge状态，不退回旧二维LCS。

### 8.3 OSLog

使用api/import/deploy/recovery/ui分类；允许固定action、阶段、错误码、HTTP状态、耗时、字节数和经长度/字符验证的关联ID。不记录原始Error对象、密码/token、正文、完整路径、URL/query、签名链接或响应body。上下文先转为结构化白名单，再调用Logger；默认privacy不代替筛选。

OSLog、Activity事件和持久journal分别承担技术诊断、用户可见业务结果和恢复证据。诊断导出仍使用现有白名单schema，不自动打包技术日志。

## 9. 凭据与会话恢复

CredentialStore提供async read、带epoch/expectedVersion的save/remove，以及activateEpoch；不解释登录状态。read返回含本地credentialVersion（UUID）的StoredCredential；expectedVersion明确区分absent与equals(version)，不使用nil表示无条件覆盖，条件不符返回superseded而非认证失败。内存实现供测试，Security实现通过受控串行执行路径调用SecItem API，避免阻塞MainActor；epoch检查、版本比较与修改在同一串行操作内完成。首批保证单GUI写入者范围内的条件修改，不声称Keychain提供跨进程CAS。凭据只保存已验证PAT，不保存密码。

`CredentialKey` 包含规范化服务地址与稳定account.id；规范化保留API base path语义，不把不同服务路径合并，仅按已定义URL规则处理scheme/host/默认port等。UserDefaults仅保存非敏感的该服务lastAccountID和设置。没有选中账户元信息时进入登录，不从任意Keychain项猜账户；displayName不作为身份键。

恢复状态为readingCredential → validatingMe → ready，恢复时`/me`的account.id必须等于CredentialKey中的稳定账户ID，不匹配则停止自动恢复并要求重新选择/登录，不静默改绑。缺项进入signedOut；钥匙串锁定/拒绝进入可重试状态；离线保留凭据且不标authenticated；明确401/吊销使凭据失效并清理，403等其他失败不一概删除。恢复失败不签发新PAT。

restore/signIn/logout共用单调递增sessionEpoch；endpoint/account变化也推进epoch并使旧模型读取结果、diff缓存和待发布会话失效。每次异步操作捕获上下文，发布会话、更新账户选择、保存/删除凭据前后均检查仍为当前操作。凭据store的活动epoch切换与条件修改在同一串行队列排序，并在修改时再次核验；旧restore的迟到401不得按同key删除新登录已保存的PAT。调用前的一次UI检查不能代替该存储边界。

新登录：签发PAT → `/me`验证取得account.id → 条件保存 → 发布当前epoch会话。保存失败仍允许本次内存会话，清楚提示未持久化，不先删旧凭据。本地退出先清除当前会话和自动恢复选择、记录禁止该账户自动恢复的非敏感意图，再条件删除所读取版本的凭据；删除失败显示清理未完成，下次不自动恢复残留PAT，只有用户显式登录成功后才解除该标记。服务端吊销闭环另验，不把本机退出显示为远端已吊销。

App bundle identifier在Keychain持久化接入前固定；开发与正式服务的凭据命名域隔离，开发进程不能冒充已签名发行验证。GUI/CLI/Helper共享访问组暂不启用；当前PAT的deviceId为nil，不推定已绑定设备。进程内Hub地址仍固定，新地址重启后按新服务键恢复。

## 10. 原生交互与草稿生命周期

保持Hub组件入口，内部按radio → List → 其他Picker/Toggle顺序迁移；系统行为优先，颜色/间距在公开样式允许范围内保持，不承诺同时精确复刻全部自绘像素。每项比较键盘、焦点、VoiceOver、禁用态、浅深色和中文布局后切换。迁移时同步[控件规范](../../design/native-controls.md)，业务页面继续统一走Hub入口。四栏HSplitView保留。

DirectorySelectionService参数区分单/多选、用途、初始目录与提示，内部先继续NSOpenPanel；AccessScope封装start/stop成对释放但不延长授权到调用外。导入、扫描与路径草稿仍各自决定何时读取。跨启动访问/Helper确需持久授权时才接security-scoped bookmark，处理stale及重新授权，路径字符串不等同访问权。

共享时间解析入口保留有/无小数秒、偏移时区及无效值回显，展示使用Foundation格式化；不替换Contract日期词法校验。原生搜索字段、ContentUnavailableView和导出DTO按需小范围收敛，不为此新增库。

DraftTransitionCoordinator统一新草稿、切换资产、关闭sheet、关闭窗口四个动作：无dirty直接执行；有dirty显示保存/放弃/取消。同一共享会话只允许一个待决转场及一个草稿编辑入口；List通过selection binding的setter在提交新ID前发起处置，不能先清空草稿再在onChange补救。异步保存捕获草稿版本和目标动作，期间阻止第二个转场；只有同一版本保存完整成功才执行原动作。失败或Asset已建但Revision未保存时保留草稿；放弃必须显式重置；取消保持原选择。

窗口关闭使用macOS14可用AppKit委托：同步windowShouldClose先返回false，再异步协调保存/处置，成功后以一次性bypass重新发起关闭，避免递归提示。Cmd-Q/应用终止同样经过协调：有待处置草稿时返回terminateLater，完成后reply允许或取消，不把window关闭拦截当作覆盖应用终止。不能假定禁用sheet交互能拦截所有关闭。

首批明确一个应用内共享编辑会话。当前WindowGroup共享AppModel，因此正式壳改为单个主 `Window`（Settings及业务sheet继续按现有场景呈现），新草稿命令在该编辑会话执行；独立多窗口编辑需另建session-scoped模型，不在本次顺便实现。此产品行为取舍在对应PR说明并验证，避免多个窗口同时改变同一草稿。

## 11. 发行及后续能力

正式壳使用Xcode App target包装既有UI/Core；在Mac Package内新增轻量 `AgentHubAppUI` target及对应library product，将视图/Commands移入，以小型公共根视图/设置视图入口供两个壳调用。现有 `AgentHubUI` 保持模型职责；Xcode壳与SwiftPM executable各自只保留入口和装配，不复制视图源码，CLI/非UI仍用原Swift Package。SwiftPM入口保留开发用途；Keychain与Sparkle验收以正式bundle为准。Swift Bundler暂不作为默认发行链路。

签名、公证、版本及更新源就绪后，接Sparkle 2.10.1；资产变更继续走DeploymentCore。登录后台Helper复用SMAppService和同一Core/跨进程锁，通知使用UserNotifications；它们分别验收注册、批准状态、关闭、升级与恢复，不以开关保存成功表示后台任务成功。

上传发布后续使用专用upload接口和现有服务端create/upload/finalize/Job流程；不将预签名PUT误改成multipart需求。ZIPFoundation、Process/Subprocess、OpenAPI、Alamofire、Markdown/代码编辑器的触发条件和暂缓处置列在任务映射中，当前不为占位功能加入依赖。

## 12. 依赖、数据兼容与发布门槛

| 项目 | 版本与策略 | 加入位置 / 通过条件 |
|---|---|---|
| ArgumentParser | 精确候选1.8.2 | CLI Package；语法/机器输出对照通过后接入 |
| TOMLDecoder | 精确候选0.4.5 | 隔离验证后仅Core解析适配；不能证明patch安全则不切换 |
| Yams | 精确候选6.2.2 | 隔离验证后仅Core head解析；受限方言不通过则不切换 |
| Sparkle | 后续精确候选2.10.1 | 正式App集成；签名升级验收通过后发布 |
| 系统框架 | 随固定Xcode/Swift6.2.1基线 | 不增加包装库；macOS14实测作为下限证据 |
| 其他调研库 | 不新增 | 触发条件成立后单独ADR，不按latest直接加入 |

版本来自2026-11-23调研快照，不声称始终最新；采用前核对稳定tag、当前工具链实际选择的版本化manifest、许可证及传递依赖。实施中提交各入口实际使用的Package.resolved，不运行无范围约束的全量update。先不更改wire枚举、CLI退出码、manifest/journal schema或既有资产格式。

旧状态读取与新算法分开处理；没有迁移证据就进入恢复核验，不自动批量重写。代码回退必须保持数据可读，不能靠回退二进制猜测新状态。新票据接口采用加法式扩展，旧客户端继续使用旧接口；新正式适配器不降级身份约束。

CI先补现有Mac包测试，再按变更运行Contract/DTO互操作、Core/CLI/FileBackend测试和专项验证。live测试保持opt-in。控件需原生交互验收，网络需超限/取消/到期/重定向/幂等边界，解析需合法/非法语料，文件机制只在临时目录故障注入。测试数量、签名与部署状态以实际结果记录，不复用调研文字作为通过证据。

## 13. 交付范围与可执行前提

本次只创建方案、任务和映射，不实现接口、不安装依赖、不改CI/业务数据。首批实现可直接从配套计划的RR-00开始。

正式artifact下载的身份端点、tree摘要跨语言一致性、旧本地摘要兼容及大小支持范围是明确前置任务。App身份和视觉取舍由对应实施PR落定并提供具体可审查结果；它们不阻止内部收敛、网络底座和CI先行。任何部分完成都不能单独解除当前正式部署门禁。

官方资料与版本证据详见各[专项报告](../research/macos-reuse-deep-audit.md)。本轮额外核对了[ArgumentParser可捕获解析入口](https://github.com/apple/swift-argument-parser/blob/1.8.2/Sources/ArgumentParser/Parsable%20Types/ParsableCommand.swift)、[URLSession异步读取](https://developer.apple.com/documentation/foundation/urlsession/bytes%28for%3Adelegate%3A%29)、[Keychain服务](https://developer.apple.com/documentation/security/keychain-services)。Context7解析仍返回fetch failed，已用官方来源回退；没有声称候选在本项目编译或运行通过。
