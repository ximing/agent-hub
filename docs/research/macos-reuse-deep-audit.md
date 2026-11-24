# macOS 成熟能力与库组件深入盘点

时点说明：这是 2026-11-23 的盘点快照。下文行号和「未实施」对应当时的树。服务端与 RR 交付已落地，见 [交付汇总](../implementation/macos-reuse-result.md)。Sparkle（RR-16）与 Helper/通知（RR-17）仍未做。

核查日期：2026-11-23。状态：调研与迁移建议，未实施。本文承接[首轮组件汇总](macos-component-reuse.md)，把范围从界面扩展到整个 Swift 客户端及其共享 Core、Contract、CLI 和文件后端。

后续设计：[组件复用技术方案](../design/macos-reuse-architecture.md)与[实施任务/64项处置映射](../design/macos-reuse-migration-plan.md)。技术方案补充核实了artifact内容摘要与传输字节摘要的区别、精确artifact身份票据、tree路径UTF-16排序及客户端/服务端大小限制差异；实现以该方案的明确边界为准，本文保留盘点快照。

## 1. 结论

**当前最有价值的工作是先统一复用项目已有能力，再替换确实通用的自研基础设施。网络已有 URLSession 底座，不需要整套推倒；但下载链路没有统一复用这套底座，值得优先收敛。**

建议近期进入计划的项目：清理 UI 中已经过时的 Skill 编辑回退；共用规范摘要编码；统一网络传输、完整下载票据和有界读取；用系统增量哈希；评估 ArgumentParser、标准库 diff、原生列表与单选；补齐 Keychain 恢复和 OSLog 诊断。成熟 YAML/TOML 解析器值得验证，但业务允许的语义与非托管内容保全仍由本项目负责。

第三方库的明确结论是：**ArgumentParser 是优先引入候选；Alamofire 可在传输需求扩大时引入；Yams 与 TOML 解析器先做语义对照，验证通过后决定局部采用；Sparkle 进入正式发行阶段后采用。** Moya、TCA、数据库和通用 UI 大库当前都没有足够收益支持整套迁移。这里的“候选”不表示已锁定依赖或完成兼容性验收。

## 2. 调研组织、范围与证据

本轮主 Agent 负责界面交互深盘、源码交叉抽查、结论分级、总表和文档索引；三个 SubAgent 分别负责网络、格式/文件、基础设施。

| 深入报告 | 覆盖范围 | 条目编号 |
|---|---|---|
| [界面与系统交互遗漏](macos-ui-reuse-gap-audit.md) | 全部界面文件、选择/搜索/面板/日期/草稿交互 | U-xx |
| [网络与 API 库](macos-network-library-audit.md) | HTTP、下载、GitHub导入、请求建模、幂等、测试注入、候选网络库 | N-xx |
| [格式、文件与解析库](macos-format-file-library-audit.md) | YAML/TOML/JSON、摘要、文件发现、归档、进程、保全协议 | F-xx |
| [基础设施与工具库](macos-infrastructure-library-audit.md) | 状态/并发、存储、日志、CLI、测试、构建发行工具 | I-xx |

四份深入报告共列出 **64 条源码映射**：U 15 条、N 21 条、F 13 条、I 15 条。条目包括应复用、已复用、业务保留与条件候选；跨领域也有重叠，不能将它们计为64个独立缺陷或64项必须迁移。

代码边界为当前工作区 `apps/macos` 与 `swift/`：5 个 Package.swift，Sources 下 62 个 Swift 文件（约 24,441 行，含 CLI 和故障探针），Tests 下 17 个 Swift 文件。各领域采用符号检索、调用路径定点阅读和测试/清单核对，不等于逐行缺陷审计。以下目录均进入了盘点范围：

| 源码组 | 文件数 / 行数快照 | 审阅分工与主要结论 |
|---|---|---|
| AgentHubApp | 15 / 8,400 | 主 Agent：系统控件大多已用，手工列表/选择、重复面板与时间处理仍有收敛空间 |
| AgentHubUI | 11 / 3,790 | 三领域交叉：过渡回退、分散下载与模型任务边界，比新增 UI 框架更值得处理 |
| AgentHubCore | 15 / 6,161 | 网络/格式/基础设施：保留业务门禁和本地协议，复用解析、传输与哈希底座 |
| AgentHubContract | 9 / 2,828 | 格式为主：请求严格与响应兼容规则需保留；规范摘要应单一实现 |
| FileBackend（含探针） | 6 / 2,396 | 格式/文件：POSIX保全协议保留；读取/哈希可用成熟系统能力优化 |
| AgentHubCLI | 6 / 866 | 基础设施：通用参数和帮助系统适合 ArgumentParser，业务退出码与JSON envelope保留 |

本轮不审计 TypeScript 服务端的全部依赖，不更改四端 CLI 兼容性结论，也不把第三方库未采用自动列为问题。首轮的 [UI](macos-native-ui-inventory.md)、[编辑](macos-editing-inventory.md)、[系统集成](macos-platform-inventory.md) 报告继续适用。

资料来自当前源码、Apple/Swift 官方文档、上游稳定 tag manifest、许可证和发行记录。Context7 查询失败的领域已回退官方来源；部分 GitHub API 后续受到匿名限流，未核实项按专项报告标明。没有安装候选、运行性能实验或集成验证。

## 3. 哪些应该复用，却尚未充分复用

“应复用”分为三种：**统一现有实现**、**采用系统/标准库**、**引入专项依赖**。它们对应的成本和决策不同。下列条目有当前代码证据；范围和验收细节见对应深入报告。

| 项目 | 当前证据 | 应复用什么 | 不能交给库的边界 | 建议 |
|---|---|---|---|---|
| Skill 编辑遗留回退 | `UI/SkillPackageEditing.swift` 中按“not implemented”字符串启用的解析/增删改回退；Core相应API已有实现 | 统一调用 Core 的 SkillFrontmatterParser / SkillPackageEditor | 路径、文件大小、可执行位、受限frontmatter策略 | 近期优先清理；仅删除确认不再触发的兼容回退，保留UI业务诊断，先核对现有测试和错误语义 |
| 规范摘要双份实现 | `Core/OwnerSetCanonical.swift` 与 `Contract/OwnerSetDigest.swift` | 共用协议级canonical编码和UTF-16排序 | 与服务端fixture逐字节一致；不能改为普通JSONEncoder默认输出 | 近期优先统一 |
| 下载绕开传输边界 | `UI/Models.swift:1030` 在调试部署路径调用 URLSession.shared；GitHub importer另建session | 现有HTTPTransport思路、统一注入session及缓存/重定向策略 | 签名URL不附带中心API令牌，调试路径不得直接成为正式部署实现 | 正式下载前必须收敛；不据此声称现有正式门禁已放开 |
| 下载票据被缩成URL | `UI/HubAPI.swift:186–191` 的 artifactURL | 复用完整ArtifactDownload模型，保留digest/expiresAt | 到期、摘要和计划关联由业务校验 | 与正式下载一起处理 |
| 有界下载 | `Core/SkillPackage.swift` 的 GitHub读取在完整data返回后检查大小 | URLSession.AsyncBytes或受控delegate，复用限额/取消策略 | Content-Length不是可信上限；每次读取都要累计并及时停止 | 近期优先，现有大小限制不能视作读取前内存限额 |
| 整文件哈希 | Discovery/FileBackend的读取后SHA路径 | CryptoKit增量update，与既有fd身份核验结合 | 不改路径归属、inode核对和竞争处理；大文件分块不自动解决并发写入 | 局部替换验证，不新增crypto库 |
| 手写命令解析与帮助 | CLI Parse/Help/Run中的全局参数循环、命令分发、逐命令未知参数检查 | ArgumentParser | 保持 `--json`、退出码、环境变量、禁传密码和幂等键行为 | 优先第三方候选 |
| 自研diff内核 | `UI/TextDiff.swift:92–110` 的二维LCS表 | 标准库difference + 自有Line适配 | 换行元数据、等价编辑路径、展示、规模降级与过期结果处理 | 优先验证；不能承诺消除最坏O(n×m)时间 |
| 系统凭据 | SessionModel只形成内存PAT会话 | Security/Keychain薄封装 | endpoint/account归属、失效/离线/注销、设备注册 | 优先功能补齐，属于成熟系统能力未接入 |
| 日志诊断 | ActivityModel是业务事件；源码未发现OSLog Logger | OSLog分类、隐私标记和必要signpost | Activity记录和服务端requestId关联仍需业务负责 | 近期补齐，不能用日志替代恢复journal |
| 手工列表、radio | MainView.assetContext；HubRadioGroup/HubRadioButton | 原生List/Picker或标准NSButton | 品牌视觉、分页、选中资产与草稿策略 | 设计取舍后局部迁移 |
| 重复日期与目录面板 | MainView/RevisionHistory的时间解析；三个页面的NSOpenPanel | 统一Foundation时间入口；复用目录选择/访问作用域封装 | 单/多选、扫描范围、实际授权、无效时间回显 | 小范围收敛，不需额外库 |
| 草稿处置提示 | 已有AssetEditorModel.isDirty；关闭/新草稿入口未统一决策 | 既有dirty状态 + 系统确认UI | 何时保存/放弃、窗口/文档生命周期仍是业务 | 纳入交互验证；没有把关闭sheet推定为已复现数据丢失 |
| YAML/TOML语法处理 | Core手写frontmatter子集和TOML子集编辑 | 验证Yams/TOML解析层 | 受限语义、未知键、注释/顺序/非托管字节、能力门禁 | 明确解析与保留边界后局部采用，不整文件序列化替换 |
| 已有Mac UI测试未进CI | `.github/workflows/ci.yml` 的swift job只跑四个swift子包 | 复用现有 `swift test --package-path apps/macos` 入口 | opt-in live测试仍需保持隔离，不让CI连真实服务 | 低成本优先补齐；这是工程能力遗漏，不是缺测试框架 |

表中 `UI/` 为 `apps/macos/Sources/AgentHubUI/`；`Core/`、`Contract/`、`CLI/` 分别为对应 `swift/` 包的 Sources 目录。文件/行号按快照定位；深入报告提供符号和更细的证据。

## 4. 库组件全景与本项目决策

下表列出已评估的路线，不能理解成建议全部安装。精确稳定版本、最低系统、tools/language mode、许可证、传递依赖和核查限制分别记录在专项报告；主表保留实际用途与决策，避免重复版本资料互相漂移。

| 类别 | 系统／现有方案 | 第三方或专项库 | 当前建议 |
|---|---|---|---|
| HTTP传输 | URLSession + HTTPTransport | Alamofire | 先统一现有transport；需要拦截器、进度、多种上传等共同能力后再引入Alamofire，仍需明确session配置 |
| API端点建模 | HubAPIClient、现有DTO | Moya | 暂不迁移；它在Alamofire外再加建模层，与当前客户端重复较多 |
| API代码生成 | 现有Zod/Swift契约和fixture | Swift OpenAPI Generator / Runtime / URLSession transport | 有规范化OpenAPI文档与生成边界后再用；不推翻未知枚举、可空键和十进制字符串契约 |
| 下载、重试与可达性 | URLSession AsyncBytes/delegate、Swift Task、Network | 网络库内重试/可达性封装 | 复用系统传输；重试策略按业务幂等性定义，不因路径可达就推定API成功 |
| 图片加载 | 当前无远程图片列表需求 | Nuke / Kingfisher 类库 | 不引入；没有对应源码问题，不能算应该复用但未复用 |
| JSON | Foundation Codable / JSONSerialization，Contract校验 | 动态JSON/映射类库 | 保留现有底座；严格请求/宽容响应需要适配，不能靠自动映射库省掉协议 |
| YAML/frontmatter | 现有限定语义解析与编辑 | Yams | 值得验证解析层；保留节点类型、重复键、别名/标签及标量语义策略 |
| TOML | 非托管格式保留式编辑 | TOMLKit / TOMLDecoder | 候选用于完整语法验证/解码；写回继续受控补丁，未证实成熟库能无损回写本项目全部格式 |
| 归档 | 当前主要使用目录和内联文本；无现成ZIP实现 | ZIPFoundation / AppleArchive | 压缩包导入需求成立后采用对应格式方案；AppleArchive不是ZIP兼容替代，不能称当前在自研ZIP |
| 哈希／加密 | CryptoKit已用 | swift-crypto | macOS当前不需增加；先复用CryptoKit增量哈希，跨平台需求成立再重评 |
| 文件系统 | Foundation枚举 + Darwin/POSIX保全协议 | 通用文件便利库 | 保留协议；通用覆盖写入不等价于身份校验、保全和无覆盖发布 |
| 子进程 | 当前生产调用链未实现Process执行 | Foundation Process / swift-subprocess | 未来读取CLI版本/运行探针时复用；不能把尚未实现列成重复造轮子 |
| CLI | 当前自写Parse/Help | ArgumentParser | 优先验证迁移，保留机器接口兼容层 |
| 状态／并发 | Observation、MainActor、Task、actor | TCA / swift-dependencies | 保留当前架构；针对时间、UUID、网络增加轻量注入，不为此整套迁移TCA |
| 小型配置 | UserDefaults / AppStorage | 设置包装库 | 已有成熟系统底座，无需新增 |
| 本地数据库 | 当前小型manifest/journal，不是离线业务库 | SwiftData / GRDB | 当前不引入；规模和跨记录事务需求成立后重评，数据库也不替代文件事务journal |
| 运行日志 | 当前业务Activity事件 | OSLog / swift-log | macOS优先OSLog；需跨平台统一日志接口时再评估swift-log |
| 行为测试 | 已有XCTest和可注入HTTPTransport | Swift Testing | 新测试可按工具链渐进采用，不迁移全部已有测试，先补Mac包CI覆盖 |
| 视觉／视图测试 | 原生交互、人工截图和源码测试 | SnapshotTesting / ViewInspector | 有稳定回归需求时局部引入；快照/视图检查不能证明IME、真实窗口和VoiceOver通过 |
| App打包 | 当前SwiftPM executable | Swift Bundler / Xcode工具链 | 作为发行链路专项验证；不把bundle工具等同签名公证和更新服务 |
| App自动更新 | 尚未接入 | Sparkle | 首选专项方案，正式bundle、签名、公证和更新源准备好后接入 |
| 凭据 | Security / Keychain | KeychainAccess | 优先系统薄封装；后者作为备选而非默认新增 |
| 登录项／通知 | ServiceManagement / UserNotifications | 通用包装 | 直接用系统；业务任务、授权状态与恢复另做 |
| 普通文本 | TextEditor / NSTextView | CodeEditTextView / STTextView | 系统优先；代码编辑专项候选须过IME/Undo/许可验收 |
| Markdown显示 | 原文只读视图 | MarkdownUI / Textual | macOS14可验证MarkdownUI过渡；Textual当前最低macOS15，暂不采用 |
| 窗口／控件 | SwiftUI/AppKit、现有Hub薄封装 | Settings / SwiftUI Introspect | 当前不引入；设置场景已存在，introspection按具体缺口使用 |

成熟方案与业务需求存在边界：网络库不决定哪个mutation可重试；数据库不证明文件归属；归档库不定义可信导入策略；文本编辑器不解释Skill能力；组件库不维护部署门禁。相应业务代码应保留，而不是被算作可删除的基础设施。

## 5. 网络库的具体选择

当前推荐顺序为：

1. 保留 `HTTPTransport` 和现有HubAPIClient路由/DTO层；让正式产物下载、GitHub内容读取拥有一致可注入的传输策略，同时保持不同信任域的session/header隔离。
2. 用系统有界读取处理下载限额、取消与响应检查，保留完整下载票据并校验摘要；对副作用请求制定明确幂等重试规则。
3. 如果后续上传/下载进度、multipart、鉴权拦截和请求监控形成共同需求，再验证Alamofire能否减少这些实现。普通API请求可以在transport内部适配；现有 `HTTPTransport.send` 返回完整Data，流式读取、进度和文件上传仍需新增或扩展协议接缝。无需让业务模型接触AF类型，但不能承诺仅替换29行transport就补全这些能力。
4. 当API变更造成大量手写端点成本时，先补规范化OpenAPI，再评估官方生成链路；没有规格文件时直接引生成器不会减少契约工作。

Alamofire是有实质能力的成熟候选，并非因为URLSession已存在就排除；但当前代码最明显的问题是路径绕开统一策略，换库后同样可能发生。Moya增加的Target建模与现有HubAPIClient重叠，因此不优先推荐。版本和依赖细节见[网络专项](macos-network-library-audit.md)。

## 6. 建议推进顺序与决策门槛

| 阶段 | 建议工作包 | 进入条件与完成证据 |
|---|---|---|
| A：统一已有能力 | Skill回退收敛、canonical编码单一实现、统一下载入口/票据、Mac包CI覆盖、时间与面板公共边界 | 现有fixture/错误语义保持，业务门禁不变；不以删除行数衡量完成 |
| B：替换通用内核 | ArgumentParser对照、标准库diff、有界读取/增量hash、原生List/radio、OSLog | 参数/JSON退出码、换行与diff等价性、上限和取消、fd身份、键盘/无障碍均有对应验收 |
| C：补系统能力 | Keychain会话恢复、按需求增加bookmark、未保存草稿处置 | 身份、地址、失效、授权和草稿生命周期明确，不能靠“成功读出值”推定业务已就绪 |
| D：按需求引专项库 | Yams/TOML解析层、NSTextView/代码编辑、Markdown显示、Alamofire/OpenAPI | 明确要替代的代码和减少的维护责任；只对拟采用稳定版本做实际构建/POC |
| E：发行与后台 | 正式app bundle、签名公证、Sparkle、SMAppService、通知 | 生命周期和用户授权、升级与恢复、GUI/CLI/Helper并发有真实验证；发行工具不能替代这些证据 |

A–E 是依赖关系和分组，不是必须串行完成的排期；Keychain等独立工作可与A/B并行。具体人日见专项工作包，存在重叠，不相加生成总工期。所有实施仍待后续开发，调研阶段没有自动触发迁移。

## 7. 库选型中发现的容易误判之处

- **根manifest不一定是当前工具链读取的manifest。** Alamofire、Yams、ZIPFoundation等存在版本化manifest；需按实际Swift工具链检查。不能看到根文件tools6.4就判定所有较旧工具链均不可用。
- **tools、language mode、部署目标和运行行为不同。** 可以解析manifest，不等于Swift6严格并发编译通过；macOS目标满足，也不等于中文输入、sandbox或Keychain共享验收通过。
- **发布分支与稳定tag不同。** 维护时间与版本约束按具体tag记录；一个root或HEAD文件不能代表所有已发版本。
- **通用解析器不等于无损编辑器。** TOML/YAML读写可能规范化注释、空白、顺序和标量类型；本项目非托管内容保全应另设门槛。
- **不是每处相同API都值得建新库。** 四行剪贴板、少量品牌视图和业务状态文字已有合理实现；优先收敛行为策略和协议编码，避免新增过度抽象。
- **当前没有的功能不能记为自研。** ZIP解包、真实CLI子进程、完整离线数据库等均按需求候选处理，不计入“应该替换的现有实现”。

## 8. 本轮产物与验证边界

新增本汇总及四份深入报告，补充首轮报告和文档索引的入口。没有修改Swift源码、Package依赖、CI、签名分发配置或用户Agent文件；没有访问真实凭据或执行部署。

报告中的“应该复用”是基于静态现状的工程建议；“待验证”没有被改写成通过。校验内容为文档路径、重复/矛盾建议和源码证据一致性，最终候选仍需在项目工具链下构建，并按专项清单实测。

本轮实际校验：9份macOS调研报告及文档入口的75处本地Markdown引用存在；表格列数、尾空格与行末换行检查通过；U/N/F/I共64个唯一领域条目编号与汇总一致。84份Swift源码/测试/Package清单文件的内容摘要与本轮开始时一致。`swift --version` 实际返回Apple Swift 6.2.1；没有运行应用测试或候选构建，不据此宣称候选兼容性通过。三个SubAgent另对主汇总进行了交叉复核，已收紧YAML/TOML候选措辞，并明确流式传输需扩展现有Data返回接口。
