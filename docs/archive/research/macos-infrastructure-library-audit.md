# macOS 基础设施与开发工具复用深度盘点

时点说明：这是 2026-11-23 的盘点快照。下文行号和「未实施」对应当时的树。服务端与 RR 交付已落地，见 [交付汇总](../implementation/macos-reuse-result.md)。Sparkle（RR-16）与 Helper/通知（RR-17）仍未做。

核查日期：2026-11-23。范围：Swift 客户端的状态与并发、存储和偏好、日志诊断、CLI、测试与 App 构建。仅调研当前工作区及上游官方资料；未修改业务代码、增加依赖、执行候选构建或访问真实服务。编号 `I-xx` 用于主报告引用。

## 1. 结论

明确值得补上的复用有三类：**用 ArgumentParser 收敛手写 CLI 语法与帮助；用系统 OSLog 补诊断日志；让现有 CI 跑到已存在的 Mac App 包测试。** 后两项无需新增运行时第三方库。任务生命周期与时间注入也值得改进，可先使用 Swift concurrency、Clock 和现有构造器注入，不需要先迁入完整状态框架。

现有 `@Observable`、`@MainActor`、actor、UserDefaults、Codable、XCTest 与 URLProtocol 都是已经复用的成熟底座。GRDB、SwiftData、TCA、Dependencies、SnapshotTesting、ViewInspector 有各自用途，但不是“没有引入就是遗漏”。当前服务器权威数据、最小本地状态的架构不需要为了复用数据库组件创建完整离线资产库。

工具链核验必须包含版本化manifest：TCA **1.26.2** 和 Dependencies **1.17.2** 的根manifest虽要求tools **6.4**，但对应tag分别提供 `Package@swift-6.1.swift` 与 `Package@swift-6.0.swift`，可供项目文档记录的 **6.2.1** 工具链选择。不能仅按根文件排除它们；当前暂缓原因是迁移范围和收益，不是已证实不兼容。传递依赖及实际集成仍待验证。

## 2. 已检查的代码覆盖

路径以仓库根目录为准，行号对应本次工作区快照。以下是实际读取的边界，不表示对所有业务分支完成正确性审计。

| 范围 | 已读文件与关键位置 | 核查内容 |
|---|---|---|
| 状态与组装 | `apps/macos/Sources/AgentHubUI/Models.swift:24–109,122–245,458–577,596–806,1078–1088,1152–1210` | Session、Browser、Revision、Binding、Job 轮询、AppModel 注入 |
| 编辑与任务 | `AssetEditorModel.swift:7–59,104–131,226–269,323–375,489–569`；`PromptUseModel.swift:7–81` | MainActor/Observation、请求序号、保存状态、导入器注入与过期结果保护 |
| 项目与活动 | `ProjectModel.swift:6–25,154–203`；`ActivityModel.swift:10–129` | 写操作状态、内存事件、按 Job ID 的并发状态 |
| 错误与偏好 | `Failure.swift:4–42`；`LocalPreferences.swift:3–23`；`AgentHubApp.swift:6–20,34–64`；`Screens/SettingsView.swift:12–39,272–297` | 错误契约、UserDefaults/AppStorage、诊断导出 |
| 本地恢复状态 | `swift/AgentHubCore/Sources/AgentHubCore/LocalStateStore.swift:110–260,268–352`；`DeploymentCore.swift:19–52,103–138`；`Support.swift:210–258` | Codable 校验、原子持久化、actor 与跨进程锁的不同职责 |
| CLI | `swift/AgentHubCLI/Sources/AgentHubCLICore/Parse.swift:5–193`、`Help.swift:1–49`、`Run.swift:5–74,98–145,318–382`、`Envelope.swift:64–105`、`CLIFailure.swift:4–93`；`Sources/agent-hub/main.swift:1–15` | 手写语法、帮助、分发、输出、退出码 |
| 测试与构建 | `apps/macos/Package.swift`、`swift/AgentHubCLI/Package.swift`、`swift/AgentHubCore/Package.swift`；`.github/workflows/ci.yml:48–66`；`apps/macos/Tests/AgentHubUITests/{LocalPreferencesTests,LiveServiceTests,ProjectActivityModelTests,ViewModelTests}.swift`；`Core/Tests/.../HubAPIClientTests.swift:560–608,925起` | 测试宿主、隔离注入、CI 覆盖、当前发行缺口 |
| 既有说明 | `docs/running.md:3,46–54`、`docs/architecture.md:68–70`、`docs/archive/plans/implementation-status.md` | SwiftPM 开发进程与正式 App bundle/签名公证的区别 |

格式、网络和文件原语由相邻专项继续详查；本报告不把它们的业务规则重复计为可被基础设施库替代的代码。

## 3. 源码到复用机会的逐项清单

分类：**已复用**＝保留成熟底座；**应补复用**＝已有明确职责和收益；**条件候选**＝需求或验证成立后再采用；**业务保留**＝框架无法替代。

| ID / 分类 | 代码证据与现状 | 推荐复用及可减少的实现 | 必须保留的部分 / 优先级 |
|---|---|---|---|
| I-01 已复用 | `Models.swift:24–26,121–123`、`AssetEditorModel.swift:7–9`、`ProjectModel.swift:6–8`、`ActivityModel.swift:39–41` 已使用 `@MainActor @Observable` | 继续使用系统 Observation 与 SwiftUI 状态绑定；不用自建发布订阅或迁回 Combine 才算成熟 | Observation 不负责网络竞争、业务状态机或持久化；保留现状 |
| I-02 应补复用 | `Models.swift:159,185–240`、`AssetEditorModel.swift:40,323–375` 通过递增 requestID 丢弃过期响应；多处视图按钮 `Task` 不保留句柄。部分页面已有 `.task(id:)`，如 `AssetLibraryView.swift:30`、`AssetEditorView.swift:127` | 对读取请求使用 SwiftUI `.task(id:)` 或显式 Task 句柄与取消策略；任务发起/取消接线可收敛为局部机制，不必上 TCA | requestID 并非可直接删掉：底层取消可能不及时，仍需过期结果保护。写操作取消不能撤销服务端已提交变更。P1 |
| I-03 应补复用 | `Models.swift:1078–1088` 的 `waitForJob` 固定12次轮询、直接 `Task.sleep`；`ActivityEvent` 默认 `Date()`/`UUID()`（`ActivityModel.swift:20–22`）、幂等 key 直接 UUID（`Models.swift:108–109`） | 使用标准 `Clock`/`ContinuousClock` 与小型注入接口，使轮询、时间、ID 在测试中可控；若未来范围扩大再评估 Dependencies / swift-clocks | Clock 提供计时/睡眠，不决定业务超时、终态、退避、幂等 key 生命周期。返回“最后一次状态”不等于成功。P1 |
| I-04 业务保留 | `ProjectModel.swift:154–183` 自管 pendingMutations、mutationID、失败映射与活动；`AssetEditorModel` 维护部分保存、baseConflict 等状态 | 可抽少量重复执行壳；TCA 可在需要可组合 reducer/effect 的新模块作候选 | 最新写入覆盖较早结果是否符合每类操作，需业务定义；泛型 Loadable 或 TCA 不自动证明正确。不要把全部状态压为一个 loading/error。P1局部梳理，TCA暂缓 |
| I-05 已复用 | `AppModel.init`（`Models.swift:1169–1181`）集中构造子模型；Session 注入 makeClient，Editor 注入 `SkillPackageImporting`（`AssetEditorModel.swift:52–59`）；HTTPTransport 可注入 | 保留构造器/协议注入；小范围补 now/UUID/Clock 即可，不为 DI 单独引重型容器 | TCA/Dependencies 能改善上下文覆盖和测试，但会增加学习、宏和依赖图成本。P2条件候选 |
| I-06 已复用 | `AgentHubApp.swift:10,38–40,59–61`、`SettingsView.swift:12–39` 已用 UserDefaults/@AppStorage，`HubLocalPreferences` 统一 key 和 URL 校验 | 系统偏好存储已足够；无需为6个 key 引设置数据库。可继续集中类型化默认值和迁移 | 凭据不能移入 UserDefaults；URLComponents 校验属于业务约束。无新增库 |
| I-07 业务保留 | `LocalStateStore.swift:113–152,161–217,240–260` 以 actor、JSONEncoder/Decoder、受控临时文件、fsync、rename 保存两份恢复状态；`Support.swift:218–258` 的 DeploymentLock 用 flock | Codable、POSIX 和 Foundation 已复用。少量 JSON 状态继续保留；数据库需求成立时再评估 GRDB | SwiftData/SQLite 不能让数据库事务同时涵盖外部 Agent 文件替换；actor 不能替代 flock；不要把 journal 当可丢缓存。P2，仅另做事务/锁协议审计 |
| I-08 应补复用 | `ActivityModel.swift:10–18,61–77` 只是内存业务事件；本次扫描 App/Core/CLI 未发现 `Logger`/OSLog 的诊断接入；错误多由状态或返回值呈现 | 用系统 `os.Logger` 按 api/deploy/recovery 分类记录阶段、错误码、请求关联信息；有跨平台统一日志接口需求时再考虑 swift-log | OSLog 是诊断日志，不是活动页或持久恢复 journal。默认隐私处理不能替代不记录 token/正文/签名URL/真实路径的规则。P1 |
| I-09 已复用 / 局部改进 | `SettingsView.swift:272–297` 使用 NSSavePanel、JSONSerialization、Data.write(.atomic) 导出白名单字段；不导出 token、正文和错误原文 | 系统导出能力保持。报告字段增长时可改内部 Codable DTO，使格式和测试明确；不必引日志导出SDK | 技术日志的更多信息不能自动纳入此白名单。JSONSerialization 本身已成熟，并非手写JSON。P2 |
| I-10 应补复用 | `Parse.swift:20–118` 手写长选项、`--x=y`、重复检查和环境回退；`Run.swift:38–54` 手写命令数组分发；`Help.swift` 手写49行说明；各命令另有 rejectUnknown | ArgumentParser 的 Option/Flag/Argument、子命令、帮助与补全可接管 CLI 语法层，减少列表和帮助同步维护 | 严格拒绝重复选项、禁止密码flag、全局选项位置、环境优先级、`--json`失败信封、退出码2–8、业务校验与部署门禁须显式适配。P1 |
| I-11 业务保留 | `Failure.swift:16–42` 保留未知服务端 code；CLI `CLIFailure.swift:4–93` 映射不同退出码；`Envelope.swift:64–105` 输出独立JSON信封 | 可共享“错误事实”或分类帮助函数，但保留 GUI 与 CLI 表达层；不需要通用错误框架 | 用户错误与机器退出码不是同一协议；ArgumentParser 默认错误输出不能覆盖现有契约。P2 |
| I-12 已复用 | 现有测试均基于 XCTest；Core `HubAPIClientTests.swift:560–608` 已通过 URLProtocol 注入；UI 测试通过 makeClient/Importer fake | 保留既有有效测试与注入点。Swift Testing 可用于新增参数化、并发纯逻辑测试，无需一次迁移全部 XCTest | Swift Testing 测试并行化会暴露共享静态 stub 状态，不能直接换断言就假设隔离。无需为测试语法增加另一份源码依赖 |
| I-13 应补复用 | `.github/workflows/ci.yml:48–66` 的 swift job 只执行 Contract/FileBackend/Core/CLI 四包；`apps/macos/Package.swift` 已有 AgentHubUITests target | CI 直接复用 `swift test --package-path apps/macos` 运行现有测试，不需新增测试框架 | LiveServiceTests.swift:10–14 是明确 opt-in，不应在无凭据 CI 连真实服务；CI执行不等于界面交互测试。P0 |
| I-14 条件候选 | UI 包测试 target 仅依赖 AgentHubUI/Core；实际视图在 AgentHubApp executable 内。当前视觉验证以既有手工原生报告为主 | 少量长期维护的核心视图可评估 SnapshotTesting；属性/交互断言可评估 ViewInspector；端到端仍用原生 UI 自动化 | 必须先解决视图可导入/宿主问题。snapshot受系统/字体/渲染环境影响；ViewInspector不是实际焦点、输入法或VoiceOver的验证。P2 |
| I-15 应补复用 / 工具待选 | `apps/macos/Package.swift` 只有 executable；`AgentHubApp.swift:55–58` 为SwiftPM开发进程设置 activation policy；`docs/running.md:3,54` 明示无签名公证/DMG | 正式发行使用 Xcode App target/xcodebuild/codesign/notarytool，或先验证 Swift Bundler 的SPM打包，避免手写完整bundle/签名编排 | Swift Bundler不是运行时依赖；当前稳定tag与main差距显著且有分支依赖。证书、Keychain身份、Helper/Sparkle嵌入与升级仍要独立验收。P2 |

## 4. 系统底座与第三方库对比

### 系统能力

| 能力 | 系统方案 / 证据 | 项目判断 |
|---|---|---|
| 状态观察 | [Observation](https://developer.apple.com/documentation/observation)，macOS14起 | 已采用，保留。框架首页的新API不代表全部在14可用 |
| 调度与计时 | [Clock](https://developer.apple.com/documentation/swift/clock)，macOS13起；Swift concurrency Task | 覆盖14基线，补测试注入优先，不另造轮询计时器 |
| 日志 | [os.Logger](https://developer.apple.com/documentation/os/logger)，macOS11起，提供级别、subsystem/category和插值隐私控制 | 应采用，无第三方依赖；日志可能持久化，遵循字段白名单 |
| 偏好 | [UserDefaults](https://developer.apple.com/documentation/foundation/userdefaults) / [AppStorage](https://developer.apple.com/documentation/swiftui/appstorage) | 已采用，不将凭据或资产库混入偏好 |
| 数据持久化 | [SwiftData](https://developer.apple.com/documentation/swiftdata)，macOS14起 | 可用但当前没有新增数据库需求；不替换对外文件协议 |
| 单元与UI测试 | [Swift Testing](https://developer.apple.com/documentation/testing)、[XCTest](https://developer.apple.com/documentation/xctest) | 用工具链随附版本；保留XCTest。Swift Testing不替代原生UI自动化 |

Apple SDK能力按相应SDK条款使用，并非新增MIT依赖。平台下限是资料证据，未进行候选编译验证。

### 第三方专项库

下列稳定版本、发布日期来自核查时 GitHub 官方 release 元数据；manifest 和许可证读的是对应 tag。日期不是质量分数。所有包实际的 Swift6集成与传递依赖解析均未执行。

| 库 / 稳定候选版本 | SPM、平台与工具链静态约束 | 许可证、依赖成本及用途判断 |
|---|---|---|
| **swift-argument-parser 1.8.2**，2026-06-04 | SPM；tools6.0；根manifest未显式声明macOS下限，按项目14基线实际构建待验；适配异步命令 | Apache-2.0；根包无外部package依赖声明。**推荐引入语法层**，保留业务输出/退出协议；无需让命令库直接写用户文件。[发行](https://github.com/apple/swift-argument-parser/releases/tag/1.8.2) / [manifest](https://github.com/apple/swift-argument-parser/blob/1.8.2/Package.swift) / [许可](https://github.com/apple/swift-argument-parser/blob/1.8.2/LICENSE.txt) |
| **TCA 1.26.2**，2026-08-28 | SPM；根tools6.4，但另有tools6.1版本化manifest；两者macOS13、Swift6 mode，部分target有单独设置。6.2.1可选兼容manifest，未构建 | MIT；依赖Collections、Schedulers、Clocks、Dependencies、Navigation、Sharing、SwiftSyntax等，属于架构选择。**暂不迁移**，原因是架构迁移成本和现有方案可用。[发行](https://github.com/pointfreeco/swift-composable-architecture/releases/tag/1.26.2) / [根manifest](https://github.com/pointfreeco/swift-composable-architecture/blob/1.26.2/Package.swift) / [6.1 manifest](https://github.com/pointfreeco/swift-composable-architecture/blob/1.26.2/Package%40swift-6.1.swift) / [许可](https://github.com/pointfreeco/swift-composable-architecture/blob/1.26.2/LICENSE) |
| **Dependencies 1.17.2**，2026-10-30 | SPM；根tools6.4/macOS12，但另有tools6.0/macOS10.15版本化manifest，Swift6 mode，含宏target。6.2.1可选6.0变体，未构建 | MIT；依赖Clocks、Schedulers、ConcurrencyExtras、IssueReporting、SwiftSyntax等。比TCA范围小，当前先补构造器注入；依赖上下文覆盖需求扩大后作为**条件候选**。[发行](https://github.com/pointfreeco/swift-dependencies/releases/tag/1.17.2) / [根manifest](https://github.com/pointfreeco/swift-dependencies/blob/1.17.2/Package.swift) / [6.0 manifest](https://github.com/pointfreeco/swift-dependencies/blob/1.17.2/Package%40swift-6.0.swift) / [许可](https://github.com/pointfreeco/swift-dependencies/blob/1.17.2/LICENSE) |
| **GRDB 7.12.0**，2026-11-01，tag `v7.12.0` | SPM；tools6.1；macOS10.15；Swift6 mode，部分test单独Swift5；依赖系统SQLite | MIT；可选SQLCipher配置、文档插件不是默认业务需求。**若以后本地安装记录需要索引/关系/迁移再评估**，不新增离线资产库，不假设SQLite事务覆盖外部文件。[发行](https://github.com/groue/GRDB.swift/releases/tag/v7.12.0) / [manifest](https://github.com/groue/GRDB.swift/blob/v7.12.0/Package.swift) / [许可](https://github.com/groue/GRDB.swift/blob/v7.12.0/LICENSE) |
| **swift-log 1.17.2**，2026-11-17 | SPM；tools6.2；根manifest未声明macOS下限，集成须构建核验 | Apache-2.0；日志API与handler边界，不是自动开启OSLog。**当前优先直接OSLog**；Swift Core未来跨平台/多sink时再采用统一接口。[发行](https://github.com/apple/swift-log/releases/tag/1.17.2) / [manifest](https://github.com/apple/swift-log/blob/1.17.2/Package.swift) / [许可](https://github.com/apple/swift-log/blob/1.17.2/LICENSE.txt) |
| **SnapshotTesting 1.19.7**，2026-10-21 | SPM测试依赖；tools6.0；macOS10.15；Swift5 mode | MIT；根manifest包含CustomDump与SwiftSyntax，目标级实际依赖要核验。**小范围视觉回归候选**；不是替代所有断言的黄金截图工程。[发行](https://github.com/pointfreeco/swift-snapshot-testing/releases/tag/1.19.7) / [manifest](https://github.com/pointfreeco/swift-snapshot-testing/blob/1.19.7/Package.swift) / [许可](https://github.com/pointfreeco/swift-snapshot-testing/blob/1.19.7/LICENSE) |
| **ViewInspector 0.10.5**，2026-09-30 | SPM测试依赖；tools5.9；macOS12 | MIT；根manifest未发现外部package依赖；依赖SwiftUI运行时结构的检查。**条件候选**，不用于证明真实窗口键盘/输入法正确性，系统升级需回归。[发行](https://github.com/nalexn/ViewInspector/releases/tag/0.10.5) / [manifest](https://github.com/nalexn/ViewInspector/blob/0.10.5/Package.swift) / [许可](https://github.com/nalexn/ViewInspector/blob/0.10.5/LICENSE) |
| **Swift Bundler v2.0.4**，latest release页面指向此tag；本次未取得精确发行年份 | 开发工具，经SPM构建；稳定tag tools5.5/macOS10.15；main已tools6.0且依赖面扩大 | Apache-2.0；稳定tag依赖fork ArgumentParser的`main`分支，还含日志、解析、TOML等。**仅作打包候选**，锁定tag仍需锁定其分支依赖。官方README安装指向main，不可当可复现版本锁。[发行](https://github.com/moreSwift/swift-bundler/releases/tag/v2.0.4) / [manifest](https://github.com/moreSwift/swift-bundler/blob/v2.0.4/Package.swift) / [项目与许可](https://github.com/moreSwift/swift-bundler) |

Swift Testing应优先使用当前Swift工具链附带的框架，而非为了“最新版”添加源码包。核查时官方仓库最新发布为 `swift-6.4.3-RELEASE`（2026-11-20），其manifest要求tools6.3且关联SwiftSyntax604；这与当前6.2.1基线并不一致。[上游发行](https://github.com/swiftlang/swift-testing/releases/tag/swift-6.4.3-RELEASE)、[manifest](https://github.com/swiftlang/swift-testing/blob/swift-6.4.3-RELEASE/Package.swift)

## 5. 建议推进顺序与验证

人日为一位熟悉Swift/macOS开发者的实现与相应局部验证估算，存在重叠，不可直接相加。以下均未实施。

| 工作包 | 估算 | 关键验收 |
|---|---|---|
| I-13：让现有Mac包测试进入CI | 0.25–0.5人日 | CI实际执行UI model测试；live服务测试仍显式opt-in；未配置凭据不访问真实服务；记录真实工具链 |
| I-10：ArgumentParser接管语法 | 2–4人日 | 现有7类命令、所有选项形式、重复与未知参数、全局选项位置、help、环境优先级；JSON错误输出与退出码不漂移；禁止密码flag、门禁不变 |
| I-08：OSLog最小接入 | 1–2人日 | 分类与request/attempt关联；失败阶段可定位；token、正文、完整路径、签名URL不记录；活动与journal继续独立 |
| I-02/I-03：读取任务与Clock注入 | 2–4人日 | 连续切换/搜索、视图退出、取消和过期结果不覆盖新状态；轮询可用受控时间测试；写请求完成状态正确回报 |
| I-14：少量视图测试宿主与候选验证 | 2–4人日 | 先使核心视图可被测试导入；固定系统/字体；只对长期维护的关键状态建少量快照；保留原生键盘/VoiceOver验收 |
| I-15：App构建路径对照 | 1–2人日调查与最小bundle验证；签名发行产品化另估 | Xcode target或Swift Bundler二选一；Finder启动、资源、版本、bundleID、Helper/Sparkle嵌入与签名顺序；有证书后再验公证 |

TCA/Dependencies整库迁移、SwiftData/GRDB状态库迁移不进入当前建议清单。需要先证明当前轻量方案在可测试性、关系查询或跨进程一致性上确有不能合理解决的缺口，再单独提出架构方案。

## 6. 不应通过引库掩盖的边界

- `LocalStateStore`与`DeploymentLock`分别提供进程内串行和跨进程互斥。数据库或actor不能凭自身把外部配置文件、日志和远端确认变成一个原子事务。
- `ActivityModel.events`、技术日志与恢复journal各有不同用途。OSLog可丢弃或受系统保留策略影响，不作为恢复证据；业务事件也不能被日志库替换后假设具有服务器历史。
- 部分请求序号和保存状态重复是领域差异，不应机械抽象成万能请求管理器。读取的latest-wins与写入的每项结果保留需要分别定义。
- 测试框架更换无法弥补CI漏跑已有测试，截图测试也无法证明输入法、焦点和系统授权流程正确。
- 打包工具不会提供开发者身份、生成可用证书或自动满足公证；SPM executable不是已签名App。

## 7. 证据限制

本次读取官方release元数据、对应tag manifest与许可证、Apple文档。Context7一次resolve返回`fetch failed`，已回退官方来源。随后GitHub匿名API出现403 rate limit，未反复重试；已取得的release/tag信息与raw文件仍可复核，未取得的Swift Bundler精确发行日期明确保留未知。

表中tools version、Swift language mode、最低部署系统及传递依赖是不同约束；未解析完整依赖锁，也没有在本项目构建任何候选。因此“推荐”是下一步选型意见，不是已经通过兼容性测试。已有应用测试结果与旧版UI验证不能当作组件迁移后的证据。
