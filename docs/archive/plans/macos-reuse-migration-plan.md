> **历史文档，归档于 2026-11-25。** 这不是当前产品要求，也不是续作入口。当前边界见 [产品主线](../../product-core-workflow.md)、[技术方案](../../architecture.md) 和 [开发指南](../../development.md)。正文里的「不落盘」「目录尚未创建」「现在开始实现」「正式部署门禁保持关闭」是编写当时的记录，不要照做。

# macOS 组件复用实施计划与盘点处置映射

计划原文保留。执行结果见 [交付汇总](../implementation/macos-reuse-result.md)，过程见 [实施台账](../implementation/macos-reuse-status.md)。RR-16（Sparkle）与 RR-17（Helper/通知）仍未实施。下文「所有 RR 任务均为未开始」是方案编写时的状态。

日期：2026-11-23。状态：计划，所有RR任务均为未开始。主方案：[架构、接口与选型](macos-reuse-architecture.md)。来源：[64项深入盘点](../research/macos-reuse-deep-audit.md)。

## 1. 实施规则与交付批次

RR编号独立于历史T00–T12，避免把本次方案当作历史已完成工作的延续状态。表中是实现任务，不是已派发或已完成记录；后续实施需由主Agent维护真实状态、证据和阻塞。

| 批次 | 交付边界 | 包含内容 | 完成不表示 |
|---|---|---|---|
| M1：内部收敛与传输底座 | 现有协议/行为可回归；统一Core能力、网络、日志与CLI基础 | RR-00至RR-08；RR-04只交付独立产物验证服务及新票据契约 | 正式apply开放、四端可部署或完整上传发布已完成 |
| M2：交互与凭据 | diff、原生控件、统一公共交互、草稿和GUI恢复 | RR-09至RR-13；RR-15A可提前提供App身份与最小壳 | 所有像素一致、独立多窗口编辑、CLI/Helper共享凭据已支持 |
| M3：专项选型结论 | TOML/YAML适配有明确采用或拒绝证据 | RR-14T与RR-14Y | 必须引入两库；POC失败应记录保留现方案 |
| M4：发行与后台 | 正式bundle/签名公证、更新、Helper/通知分别通过 | RR-15B、RR-16、RR-17 | 发行链路通过即可替代业务部署能力认证 |

M1/M2可在文件所有权不冲突时并行，RR-15A不必等M3。M3、M4各有准入门槛；没有达到前置条件就保持待实施/条件未满足，不标完成。

成本按单名熟悉Swift/macOS的工程师估算，含局部实现和验证；共享基础及回归有重叠，不直接累加为总工期。证书、目标系统测试环境和外部等待另计。

## 2. 工作包、依赖与文件边界

缩写：App=`apps/macos/Sources/AgentHubApp`；UI=`apps/macos/Sources/AgentHubUI`；Core/Contract/CLI/Backend分别为 `swift/AgentHubCore`、`swift/AgentHubContract`、`swift/AgentHubCLI`、`swift/FileBackend` 下对应Sources目录。新增文件名为建议，实施时按现有target落地。

| ID / Owner职责 | 内容与主要文件边界 | 前置 | 估算 / 交付证据 |
|---|---|---|---|
| RR-00 集成负责人 | 保存当前CLI/协议/Skill行为样本；固定Swift/Xcode；在`.github/workflows/ci.yml`补现有Mac包测试；定义测试/live隔离 | 无 | 0.5–1人日；五个Swift包有明确CI入口，live不连真实服务，基线失败单独记录 |
| RR-01 协议负责人 | Contract新增canonical facade和tree协议算法；Core/OwnerSetCanonical转发，保留旧公开入口；补TS/Swift共享fixtures | RR-00 | 1–2人日；owner-set逐字节一致、非ASCII tree跨语言一致；不迁移既有本地摘要 |
| RR-02 Core编辑负责人 | Core/SkillPackage、UI/SkillPackageEditing与相关模型测试；区分Core契约修正与死回退清理 | RR-00 | 1–3人日；UI只委托权威Core、诊断与失败草稿保留；无字符串探测回退 |
| RR-03 网络负责人 | Core/HTTPTransport、BoundedHTTPTransport、NetworkSessionFactory、SkillPackage的GitHub source；UI/HubAPI接缝与取消映射 | RR-00 | 2–4人日；超限实际cancel、用途隔离、无shared正式下载、GitHub tree独立预算，现有fake可用 |
| RR-04 产物契约负责人 | Server按artifactId下载票据路由/service、packages/dto、Swift ticket与ArtifactDownloader/EnvelopeDecoder；UI移除仅URL适配的正式使用 | RR-01、RR-03 | 4–7人日；冻结artifact/revision/digest关联、file/tree语义验证、支持子集预算、端到端fixture；不接正式apply |
| RR-05 模型负责人 | UI/Models、AssetEditorModel、ProjectModel、ActivityModel、PromptUseModel；读取任务句柄与时间/ID/等待注入 | RR-00、RR-03的取消契约 | 2–4人日；读取取消和旧结果不覆盖、轮询受控测试，写操作不误报回滚 |
| RR-06 文件负责人 | Core/Discovery/Support、Backend/AnchoredRoot/POSIX的hash-only路径 | RR-00 | 1–2人日；64KiB增量、fd偏移/所有权、只读取消/EINTR、摘要一致；Backend保持事务取消语义，保全后取消不得误报未写入，恢复材料保留 |
| RR-07 CLI负责人 | CLI Package、Parse/Help/Run及命令定义/compatibility adapter；Envelope/CLIFailure保留 | RR-00 | 2–4人日；ArgumentParser1.8.2固定版本验证，七命令与参数/输出对照通过 |
| RR-08 可观测性负责人 | Core/UI/CLI日志边界、OSLog适配和诊断DTO按需收敛；与网络/模型负责人统一字段 | RR-00；消费RR-03上下文 | 1–2人日；白名单日志、request/attempt关联，Activity与journal独立，导出不扩散敏感字段 |
| RR-09 UI算法负责人 | UI/TextDiff、DiffService，App/RevisionHistoryView计算位置 | RR-00、RR-05的任务/注入边界 | 2–4人日；换行/等价差异契约、后台计算、前后缀裁剪/规模降级、缓存/过期结果 |
| RR-10 控件负责人 | App/HubControls/HubStyle/HubComponents/MainView；同步native-controls规范 | RR-00；先提供局部视觉对照 | 3–6人日；radio→List→其他选择独立验收，Hub入口不扩散变更；不重构四栏 |
| RR-11 交互公共能力负责人 | App目录面板服务、访问作用域、共享时间入口，搜索/空态/导出收敛 | RR-00；与RR-10锁定文件owner | 1–3人日；单/多目录不同策略、scope成对释放、日期输入集合；低收益项可明确保留 |
| RR-12 草稿生命周期负责人 | UI/DraftTransitionCoordinator、App路由/sheet/窗口关闭与单主窗口壳 | RR-00 | 2–4人日；四种转场、完整保存/部分成功/放弃/取消、一个待决转场；关闭委托一次性放行及Cmd-Q协调，单主窗口明确 |
| RR-13 会话负责人 | Core/CredentialStore/Keychain实现、UI/SessionModel、App启动/设置、偏好账号元信息 | RR-15A身份；RR-03错误分类、RR-05注入 | 2–4人日；账户/服务隔离、sessionEpoch与凭据版本条件删除、锁定/离线/401、保存失败、本地退出清理失败；真实验收需稳定bundle身份 |
| RR-14T 解析负责人 | 隔离TOMLDecoder0.4.5验证；通过后接Core/PresetEditor的validator/patch planner | RR-00、RR-01；门禁和非托管保全不变 | 2–4人日验证及局部接线；合法/非法与非托管字节证据；不通过可作拒绝采用结论 |
| RR-14Y 解析负责人 | 隔离Yams6.2.2受限head对照；通过后替换唯一Core parser | RR-02；独立于RR-14T | 2–4人日验证；迁移另估；禁用语法/资源约束证明，不通过保留旧parser |
| RR-15A App壳负责人 | 定义bundleID/版本、Xcode App target和可导入AppUI边界，保留SwiftPM开发入口 | RR-00 | 1–2人日最小壳验证；Finder启动、资源/Commands/Settings、身份固定；不声称签名公证通过 |
| RR-15B 发行负责人 | 正式签名、公证、嵌套代码顺序、版本及构建产物；无手写第三方bundle系统 | RR-15A，证书/账户与环境 | 2–4人日工程；外部等待另计；codesign/Gatekeeper/公证实证、升级保身份 |
| RR-16 更新负责人 | App/Sparkle2.10.1嵌入、appcast、菜单、退出安装与草稿/运行任务协调 | RR-15B、RR-12 | 1–3人日基础集成；错误签名、离线/中断、旧版升级、取消和恢复均有实证 |
| RR-17 后台负责人 | SMAppService Helper、UserNotifications、真实状态设置；复用Core/DeploymentLock | RR-13、RR-15B；后台业务能力门禁独立通过 | Helper4–7、通知1–2人日；批准/关闭/升级/并发/恢复与拒绝通知权限；无条件则保持未实施 |

RR-04涉及Server/DTO，必须单独由契约owner统筹；不由UI任务顺手修改接口。RR-01/03/05均触及共享Core或Models，任务按接口先行、实现后合并，不允许多个worker同时重写同一文件。RR-10/11/12/15A共用App壳文件，应顺序合并或显式分配单一owner。依赖锁同一时间只有一个写入者。

## 3. 验收与回退要求

| 门槛 | 必须提供的证据 | 不通过时 |
|---|---|---|
| G-01 协议与状态 | owner-set及tree跨语言fixture；请求严格/响应兼容、显式null、大整数字符串保持；旧manifest/journal读取不改变 | 回退代码，不重写用户状态；摘要版本不确定进入恢复核验 |
| G-02 传输 | 缺/错Content-Length、超过限额立即停、tree预算、取消/超时、跨origin认证隔离、到期与错误摘要 | 不接正式下载；不自动换shared、旧票据或无限Data接口 |
| G-03 Artifact | 新ticket按精确artifact与user查询；冻结revision集合、内容摘要与layout操作匹配；file/tree特殊Unicode及规范等价路径并存 | 独立验证服务可报告不支持；正式门禁维持，不能fallback为raw payload或折叠路径后部署 |
| G-04 编辑与解析 | Core/UI行为矩阵、失败草稿不变、路径/1MiB/8MiB/200文件；TOML允许区证明；YAML正反语料与方言策略 | 保留单一已验证实现；不双parser择优、不整文件serialize |
| G-05 CLI | 七命令、help/空参、两种赋值、重复/tag/布尔、--、环境优先级、JSON/stdout/stderr/退出码 | 保留旧提交，兼容差异逐项处理；不得失败后再次执行副作用 |
| G-06 Diff | 空/末尾换行/重复行/Unicode、可重建目标、1k/10k与全不同大文本、切换任务与缓存上限 | tooLarge降级原文；不回退二维矩阵；调整阈值有测量记录 |
| G-07 原生交互 | macOS14与开发系统、Tab/方向键/空格、VoiceOver、禁用与深浅色；分页、筛选及未保存状态 | 只回退对应Hub内部实现，不批量改业务页面 |
| G-08 凭据与壳 | 稳定App身份下重启、账户/服务隔离、Keychain拒绝/锁定/网络/401、旧restore晚于新登录、保存失败、退出删除失败、地址重启生效 | 内存会话或可重试状态，不删新凭据、不误恢复已退出账户、不当作远端吊销 |
| G-09 发行与后台 | 签名公证、更新签名、嵌套资源、注册真实状态、升级/崩溃/多进程锁、journal恢复 | 不提供已支持标签；不以回退App覆盖恢复材料 |

回退以小PR/可回退提交为主，不引入永久旧新双实现运行模式。只有确有分阶段发布需要的局部选择才使用临时开关，并明确删除条件。任何回退不得绕开输入限制、身份绑定或既有文件保全。

实施时按修改范围运行现有五个Swift包的对应测试；Contract改变另跑DTO/共享fixture，Server票据另跑对应路由/属主隔离测试。整轮完成后跑完整现有检查一次。只对行为与协议边界增加有意义测试，不为颜色常量、四行剪贴板封装等建立镜像测试。

## 4. 全部64项处置映射

这里每个盘点ID只列一次，避免把跨领域重复机会计为多份工程量。**实施**纳入上述工作包；**验证后决定**可以得出不采用结论；**保留**是明确设计决策；**暂缓**说明触发条件。编号对应原专项报告，不修改其历史事实。

### 4.1 界面 U（15项）

| 盘点ID | 处置 | 工作包/方案 | 完成或重评条件 |
|---|---|---|---|
| U-01 | 实施 | RR-10 原生List选择对照 | 分页、焦点、无初选、滚动、草稿与视觉验收 |
| U-02 | 实施 | RR-10 原生radio | 保留Hub入口，键盘/VoiceOver/禁用正确 |
| U-03 | 验证后决定 | RR-10 Picker/Toggle/分段 | 原生视觉可接受且减少双份交互；否则保留局部样式 |
| U-04 | 实施 | RR-11 目录选择/AccessScope | 三用途策略分离，单/多选/取消/释放验证 |
| U-05 | 暂缓 | Bookmark扩展 | 跨启动或Helper访问需求明确，先验stale和重新授权 |
| U-06 | 实施 | RR-11 共享时间入口 | 保留小数秒/时区/无效回显与Contract独立校验 |
| U-07 | 实施 | RR-12 草稿转场 | 四入口及保存部分成功正确，单主窗口共享会话明确 |
| U-08 | 验证后决定 | RR-11 searchable/NSSearchField | 不改变提交搜索语义，Command-F与布局通过 |
| U-09 | 保留/局部收敛 | RR-08/RR-11 诊断DTO | NSSavePanel/JSON底座保留，白名单字段保持 |
| U-10 | 保留 | 现有NSPasteboard薄封装 | 无新增剪贴板库 |
| U-11 | 保留并补齐任务 | RR-05 | 保留标准视图/.task，模型取消与旧结果独立保护 |
| U-12 | 验证后决定 | RR-11 ContentUnavailableView | 低收益项允许保留HubEmptyState，不强制替换 |
| U-13 | 保留 | 现有HSplitView/主题；RR-12/15A壳协调 | 不进行四栏导航框架迁移 |
| U-14 | 保留 | Deployment/Activity业务视图 | 门禁/状态轴/恢复不能被通用组件替代 |
| U-15 | 保留 | PromptText和草稿映射 | 一次字面替换；typed draft收敛另按实际重复决定 |

### 4.2 网络 N（21项）

| 盘点ID | 处置 | 工作包/方案 | 完成或重评条件 |
|---|---|---|---|
| N-01 | 保留 | HTTPTransport + URLSession | 旧Data协议与测试注入兼容 |
| N-02 | 实施 | RR-03/RR-04 | 调试下载去掉shared捷径，正式验证独立，不直连applyFixture |
| N-03 | 实施 | RR-03 GitHub有界传输注入 | 用途实例隔离，不继承Hub PAT |
| N-04 | 实施 | RR-03 实际接收限额 | 超限主动cancel，不只在Data收齐后拒绝 |
| N-05 | 实施 | RR-03/RR-05 取消语义 | GUI读取取消正确，CLI机器协议不漂移 |
| N-06 | 实施 | RR-05 读取任务 | 保留requestID，不用取消替代正确性保护 |
| N-07 | 保留 | URLQueryItem/URLComponents | 特殊字符/base path fixture继续有效 |
| N-08 | 暂缓 | OpenAPI ADR | 正式规格、DTO语义及代码生成收益成立再试点 |
| N-09 | 保留 | Codable与Contract适配 | null/未知enum/十进制字符串保持 |
| N-10 | 明确策略并保留业务 | RR-03/RR-05，默认无自动重试 | GET显式opt-in另验；mutation不通用重放 |
| N-11 | 保留 | Hub认证/账号策略 | PAT不当refresh token，外域无Hub认证 |
| N-12 | 实施 | RR-04 完整ticket与内容摘要 | artifactId/revision绑定及语义摘要，不比较envelope raw SHA |
| N-13 | 实施 | RR-03 期限/重定向用途策略 | 测试HTTP例外与生产origin清晰 |
| N-14 | 暂缓 | 上传发布工作流 | 现有create/upload/finalize/Job闭环另立需求，不在网络收敛中伪造完成 |
| N-15 | 实施最小错误上下文 | RR-03/RR-05 | 保留限流/Retry-After用于诊断，默认不自动等待重放 |
| N-16 | 暂缓 | GitHub有界并发 | 有性能测量和限流预算后用task group；初期保留串行 |
| N-17 | 实施 | RR-05 Clock/等待注入 | 首批保留12次/1秒规则与明确超时，不混改退避 |
| N-18 | 暂缓精细metrics | RR-08先提供状态/耗时关联 | 实际归因需求成立再接TaskMetrics/EventMonitor |
| N-19 | 保留并扩展 | RR-00/RR-03 | 现有fake/URLProtocol保留，新增有界接缝测试 |
| N-20 | 实施 | RR-03 tree元数据预算 | 独立于Skill文件/包预算，截断/超量明确失败 |
| N-21 | 暂不需要 | 系统Network优先；不引Nuke/Kingfisher | 图片或网络提示需求成立后重评，路径可达不证明API可用 |

### 4.3 格式与文件 F（13项）

| 盘点ID | 处置 | 工作包/方案 | 完成或重评条件 |
|---|---|---|---|
| F-01 | 实施 | RR-02 | Core契约差异先明示，保留UI诊断再清死回退 |
| F-02 | 实施 | RR-01 | Contract唯一canonical，Core入口兼容 |
| F-03 | 实施 | RR-06 | fd增量hash-only，身份/偏移/取消保持 |
| F-04 | 验证后决定 | RR-14T | TOML解析与允许区patch双重证明，无整文件重编码 |
| F-05 | 验证后决定 | RR-14Y | 唯一Core parser方言对照，不双parser择优 |
| F-06 | 实施内部收敛；UTType按需 | RR-02 | 清回退MIME副本；固定映射不随OS自动改变 |
| F-07 | 保留 | Foundation JSON manifest编辑 | 保留未知语义键，不新增动态JSON库 |
| F-08 | 保留 | Contract严格/宽容解码规则 | 代码生成不能绕过现有验证 |
| F-09 | 保留并复用系统API | RR-01/RR-06/RR-11 | canonical、增量hash、日期各在正确层收敛 |
| F-10 | 保留 | 限定root扫描/身份策略 | Foundation列举不替代symlink/身份策略 |
| F-11 | 保留 | FileBackend + flock + journal | 便利API/数据库/actor均不替代保全发布协议 |
| F-12 | 暂缓 | ZIPFoundation/AppleArchive ADR | 真正归档需求后选格式，staging限额/路径规则先行 |
| F-13 | 暂缓 | Process/Subprocess ADR | 明确binary/argv/env/超时/输出上限后按复杂度选择 |

### 4.4 基础设施 I（15项）

| 盘点ID | 处置 | 工作包/方案 | 完成或重评条件 |
|---|---|---|---|
| I-01 | 保留 | Observation/MainActor | 不迁移状态框架 |
| I-02 | 实施 | RR-05 | 可取消读取与requestID双保护 |
| I-03 | 实施 | RR-05 | now/UUID/等待注入，墙上/单调时间分开 |
| I-04 | 保留并局部梳理 | RR-05 | 读写语义分开，部分保存/冲突不压成万能loading |
| I-05 | 保留/补轻量注入 | RR-05 | 构造器/协议为主，暂不加DI容器 |
| I-06 | 保留 | UserDefaults/AppStorage | 凭据和资产库不混入偏好 |
| I-07 | 保留 | LocalStateStore/DeploymentLock | 不新增SwiftData/GRDB离线库，不改journal schema |
| I-08 | 实施 | RR-08 OSLog | 白名单字段，日志不替代业务事件和恢复 |
| I-09 | 保留/局部收敛 | RR-08 诊断导出DTO | 用户导出白名单不扩大到原始日志 |
| I-10 | 实施 | RR-07 ArgumentParser | 旧机器协议和参数集合对照通过 |
| I-11 | 保留 | GUI/CLI错误边界 | 共用事实可行，展示与退出码不合并 |
| I-12 | 保留 | XCTest；Swift Testing按工具链渐进 | 不迁移全部测试，不加最新源码测试包 |
| I-13 | 实施 | RR-00 | 现有Mac包测试真正进入CI，live显式隔离 |
| I-14 | 暂缓 | SnapshotTesting/ViewInspector | RR-15A建立可导入视图后，有稳定需求才选测试依赖 |
| I-15 | 实施正式壳/发行 | RR-15A/B | 选择Xcode壳；Swift Bundler保留备选，不手写完整bundle链路 |

## 5. 首轮平台与编辑能力的补充处置

这些能力不另计入64项，确保首轮建议也有去向。

| 能力 | 决策与工作包 |
|---|---|
| Keychain恢复 | RR-13；稳定App身份RR-15A先行；不引KeychainAccess |
| Sparkle、Helper、通知 | RR-16/RR-17；各自准入，保持业务部署门禁 |
| 普通TextEditor | 保留；有查找/选区需求先做NSTextView桥接，不重写文字引擎 |
| CodeEditTextView/STTextView | 代码编辑需求成立才验证；后者须先明确GPLv3/商业许可路径 |
| MarkdownUI/Textual | 只读Markdown需求成立后验证MarkdownUI过渡；当前macOS14不采用最低15的Textual |
| Settings/Introspect | Settings Scene已有，保持；Introspect仅具体公开API缺口时按点评估 |
| Alamofire/Moya/Get | 当前保留URLSession；Alamofire以共同传输功能复杂度为触发；Moya/Get重复收益不足 |
| TCA/Dependencies/GRDB/swift-log | 当前不引入；架构、上下文依赖、本地关系查询、跨平台日志需求分别成立才重评 |

## 6. 实施记录格式

后续每个RR任务以独立PR或可审查变更交付：说明替代了什么、保留什么契约、实际依赖版本、运行了哪些有意义检查及结果、未通过项、回退方式。只有代码与验收完成才更新真实实现台账；POC拒绝采用需保留语料与原因，不能伪记成功集成。

新增票据接口、跨语言tree算法、Keychain真实签名访问、原生控件行为、TOML无越界patch及YAML方言，是应安排专项复核的变更。库文档或manifest可读性不代替项目构建结果；此计划没有执行任何测试、安装或迁移。

## 7. 本轮方案检查

主Agent完成正文、任务与映射，网络、格式/文件、基础设施三个SubAgent完成交叉设计审查；已修正传输/内容摘要混用风险，并补充会话epoch、条件凭据删除、窗口与应用退出协调、Backend事务取消边界和Unicode路径限制。

静态检查确认64项盘点ID全部且仅映射一次，20个RR工作包引用完整、前置依赖无环，相关文档的61处本地链接存在，表格列数与空白检查通过。179份源码/配置内容摘要与本轮开始时一致。以上只表示方案及文档一致性检查完成；RR任务、候选库构建、应用运行和发行验收均未开始。
