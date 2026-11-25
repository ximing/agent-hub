# macOS App 成熟组件盘点与复用建议

时点说明：这是 2026-11-23 的盘点快照。下文行号和「未实施」对应当时的树。服务端与 RR 交付已落地，见 [交付汇总](../implementation/macos-reuse-result.md)。Sparkle（RR-16）与 Helper/通知（RR-17）仍未做。

实施后路径说明：RR-15A 已将视图移至 `AgentHubAppUI`，下列源码链接已同步到当前目录；能力描述与行号仍为盘点时快照，当前实现以[实施台账](../implementation/macos-reuse-status.md)为准。

日期：2026-11-23。状态：选型调研，待评审；未实施迁移，未增加依赖。

后续补充：[成熟能力与库组件深入盘点](macos-reuse-deep-audit.md) 已扩展到网络、解析、文件、状态、存储、日志、CLI、测试与构建工具，并汇总64条源码映射。本文保留首轮UI与平台建议；详细的应复用清单及全局推进顺序以深入报告为准。

## 1. 结论

**当前项目适合继续使用 SwiftUI/AppKit，以系统组件承接交互，保留轻量品牌封装；复杂编辑、预览和发行能力按需引入专项库。没有必要先引入一套通用 UI 组件库。**

最值得推进的方向是：标准库 diff 计算与现有展示解耦、系统 Keychain 会话恢复、手工列表与选择控件的原生化评估。自动更新优先考虑 Sparkle，但要先具备正式 `.app`、签名、公证和发行链路。正文编辑器和 Markdown 预览按明确需求选择，不为引库而替换现有 `TextEditor`。

本次结论是“源码盘点与上游资料核查后的推荐”，不代表候选库已在本项目构建、运行或通过兼容性验收。成本为工程估算，不能据此把任何能力标记为已完成。

## 2. 分工与证据

主 Agent 负责拆分范围、抽查源码及关键上游约束、统一推荐和优先级、维护本汇总与文档入口。三个 SubAgent 各自形成专项报告：

| 报告 | 负责范围 | 阅读时重点 |
|---|---|---|
| [基础 UI 与设置盘点](macos-native-ui-inventory.md) | 控件、主题、壳布局、列表、设置窗口 | 哪些已经复用系统能力，哪些手工交互可以减少 |
| [编辑、预览与差异盘点](macos-editing-inventory.md) | 正文编辑、Skill 编辑、Markdown、diff | 系统版本、许可、中文输入与大文本约束 |
| [系统集成盘点](macos-platform-inventory.md) | Keychain、更新、分发、Helper、通知、快捷键 | 系统框架解决的边界及发行前置条件 |

盘点基于当前工作区，包含用户已有未提交修改，不以 HEAD 作为唯一事实。源码位置使用报告编写时的行号，后续修改后需按符号定位。仓库无 `.codegraph/`，本轮未创建索引。

资料优先级为：本地现状源码、官方包 manifest/许可证/发行记录、Apple 文档与上游说明。Context7 查询未成功返回资料，专项报告改用官方来源；没有以模型记忆补出缺失的兼容性结论。

## 3. 项目现状与自研边界

| 部分 | 当前事实与代码证据 | 判断 |
|---|---|---|
| 平台与依赖 | [Mac Package.swift](../../../apps/macos/Package.swift)，Swift tools 6.0、macOS 14，仅依赖本地 AgentHubCore；[Core Package.swift](../../../swift/AgentHubCore/Package.swift) 也仅引用本地包 | 新库必须适配现有底线，不能随手抬高最低系统 |
| 基础 UI | `HubControls.swift` 343 行、`HubStyle.swift` 395 行、`HubComponents.swift` 422 行，合计 1160 行 | 这是主题、包装、图形和业务展示的混合体，不能把 1160 行都计为可删除的重复实现 |
| 设置 | [AgentHubApplication.swift](../../../apps/macos/Sources/AgentHubAppUI/AgentHubApplication.swift) 的 `Settings` Scene（77 行）已经存在 | 设置窗口已经使用官方能力，无需重复引入窗口库 |
| 正文编辑 | [HubControls.swift](../../../apps/macos/Sources/AgentHubAppUI/HubControls.swift) 的 `HubTextArea`（219 行）内部为 `TextEditor` | 已复用系统编辑底座，新增需求才驱动更换 |
| diff 算法 | [TextDiff.swift](../../../apps/macos/Sources/AgentHubUI/TextDiff.swift) 的 `compare`（92 行）分配二维 LCS 表 | 计算内核值得替换评估；行号、末尾换行和展示模型仍需保留适配 |
| diff 调用 | [RevisionHistoryView.swift](../../../apps/macos/Sources/AgentHubAppUI/Screens/RevisionHistoryView.swift) 的 `diffContents`（375 行）在构建视图时计算差异 | 还需评估后台计算、取消和结果缓存，单纯换算法不完整 |
| 登录凭据 | [Models.swift](../../../apps/macos/Sources/AgentHubUI/Models.swift) 的 `SessionModel.signIn`（48 行）签发 PAT 后仅形成内存会话 | 缺的是凭据生命周期与恢复；不是再建鉴权协议 |
| 网络 | [HubAPIClient.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/HubAPIClient.swift) 的 `ephemeralSession`（86 行），已有 URLSession transport 与禁用磁盘缓存配置 | 保留现有系统底座，未发现必须引入另一套网络库的证据 |
| 部署与恢复 | [DeploymentCore.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/DeploymentCore.swift) 调用 FileBackend，并保留正式部署能力门禁 | 所有权、计划、日志、冲突恢复是项目业务核心；UI/后台框架不能替代 |

历史 [开源应用调研](open-source.md) 讨论“能否直接采用完整产品”，本文讨论“当前原生客户端哪些组件可以复用”，两者范围不同。[原生控件规范](../../design/native-controls.md) 仍是当前实现约定；本文的原生化建议需要在后续迁移时同步评审该规范。

## 4. 采用、保留与暂缓矩阵

“采用”表示推荐方向；涉及实现的项目均待后续开发与验收。

| 能力 | 推荐方案 | 决策 | 原因与边界 |
|---|---|---|---|
| 按钮、输入、菜单、多选 | SwiftUI 原生控件 + 现有 Hub 薄封装 | 保留并收敛 | 原生语义和键盘能力优先；保留颜色、间距、业务标签 |
| 单选、分段选择 | 原生 Picker 样式 | 优先做局部对照评估 | 可减少手工选择逻辑；原生外观与当前品牌规格存在取舍 |
| 资产列表选择 | 原生 `List(selection:)`，有列式排序需求再考虑 `Table` | 优先评估替换手工交互 | 不推定列表组件能替代远端分页、筛选和草稿保护 |
| 主窗口布局 | 现有 HSplitView | 保留 | 当前四栏结构不宜直接套用仅二/三栏的 NavigationSplitView |
| 设置窗口 | 现有 Settings Scene / TabView / Form | 直接保留 | 不引入 Settings 包重复解决已完成部分 |
| SwiftUI 底层属性适配 | 现有公开 API 与局部 AppKit 桥接 | 暂不引入 Introspect | 有具体、可复现缺口时再按点引入，避免额外系统版本适配成本 |
| 普通正文编辑 | 现有 TextEditor，能力不足时桥接 NSTextView | 保留／薄封装 | 先保证中文输入、撤销、查找和草稿绑定 |
| 代码编辑增强 | CodeEditTextView | 专项候选，暂缓默认采用 | 系统底线和许可可进入评估，但代码场景与普通文字编辑需求不同 |
| Markdown 预览 | MarkdownUI 固定版本作为 macOS 14 候选 | 有预览需求时再验证 | 已进入维护模式，须接受维护成本；原始正文始终为权威内容 |
| 新一代预览 | Textual | 当前平台底线下不采用 | 当前 manifest 要求 macOS 15，不能为引库静默抬高应用底线 |
| TextKit 2 编辑器 | STTextView | 暂缓 | 当前上游声明 GPLv3／商业双许可，需要明确许可路径后才评估集成 |
| diff 计算 | 标准库 `CollectionDifference` + TextDiff 展示适配 | 优先验证 | 减少自维护算法；仍有病态输入性能边界，输出顺序需映射 |
| diff 展示 | 现有只读行视图 | 保留薄业务层 | 标准库不提供统一差异 UI、hunk 折叠、行号和缺失正文状态 |
| 凭据保存 | Apple Security / Keychain + CredentialStore 薄封装 | 优先采用 | 会话只需有限能力；地址、账号隔离与失效处理仍由业务实现 |
| Keychain 包装 | KeychainAccess | 保留备选 | 不能仅因知名度作为首选；发布较旧，Swift 6 集成需要专门核验 |
| App 自动更新 | Sparkle | 发行准备完成后采用 | 更新框架有成熟方案，但不代替 `.app` 构建、签名、公证和更新源运营 |
| 登录启动／后台 Helper | ServiceManagement / SMAppService | 后续采用系统框架 | 注册与系统生命周期可复用；部署任务、锁和恢复逻辑仍复用 Core |
| 通知 | UserNotifications | 随可靠事件来源接入 | App 申请并读取系统授权状态，按业务事件生成内容；用户和系统决定授权，通知不证明部署成功 |
| 应用内快捷键 | 现有 Commands / keyboardShortcut | 保留 | 暂无明确全局热键需求，不新增热键依赖 |
| 网络、设置持久化 | URLSession、UserDefaults / AppStorage | 保留 | 本轮没有发现换用通用网络库、设置库的必要性 |
| 部署协议与本地状态 | 现有 Core / FileBackend | 继续维护业务逻辑 | 库不能替代跨客户端语义、路径归属、能力门禁和恢复证据 |

候选约束来自官方来源：Textual [0.5.0 Package.swift](https://github.com/gonzalezreal/textual/blob/0.5.0/Package.swift)、MarkdownUI [维护说明](https://github.com/gonzalezreal/swift-markdown-ui)、STTextView [2.4.1 许可证](https://github.com/krzyzanowskim/STTextView/blob/2.4.1/LICENSE.md)、Sparkle [2.10.1 发行记录](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1)、KeychainAccess [发行记录](https://github.com/kishikawakatsumi/KeychainAccess/releases)。具体版本、工具链、许可证证据与待验证项见专项报告。

## 5. 优先级与下一阶段验证

下表是建议开发顺序，不是本轮执行清单。人日按一位熟悉 Swift/macOS 的工程师估算，包含局部集成和相应验证；各项有重叠，不应机械相加。未知的证书、发行设施、系统版本和商业许可成本不计入估算。

| 优先级 | 工作包 | 估算 | 进入实施前的条件 | 验收重点 |
|---|---|---|---|---|
| P0 | diff 计算解耦与标准库对照 | 2–4 人日 | 固定现有换行、行号和替换顺序契约 | 空文本、CRLF、无末尾换行、重复行；1千/1万行少量修改及完全不同输入；取消和快速切换 revision；性能需实测 |
| P0 | Keychain 会话恢复 | 2–4 人日 | 确定 App 身份、账户/服务地址隔离与注销语义 | 重启恢复、401 失效、服务地址变化、Keychain 锁定/拒绝；凭据不出现在诊断与日志 |
| P1 | List 与原生选择控件局部对照 | 3–6 人日 | 先决定可接受的原生视觉变化，同步控件规范 | 键盘选择、焦点、VoiceOver、禁用态、分页、筛选、未保存草稿、深浅色 |
| P1 | 编辑能力缺口验证 | 1–2 人日调查与最小对照；NSTextView 迁移另估 2–4 人日 | 明确要补查找、行号或语法高亮中的哪一项 | 中文组合输入、撤销重做、选区保持、10万字符、长单行、滚动与字体变化 |
| P2 | Markdown 只读预览 | 1–3 人日 | 确认需求与维护模式可接受，固定兼容版本 | GFM 表格、代码块、链接、外部图片策略、长文、原文不回写 |
| P2 | Sparkle 发行集成 | 基础就绪后 1–3 人日；bundle/签名公证设施另估 2–4 人日，外部等待另计 | 正式签名公证 `.app`、更新源、固定框架版本 | 更新签名、拒绝损坏包、升级/取消/退出安装、旧版兼容、失败可恢复 |
| P3 | Helper 与通知 | Helper 4–7 人日；通知另估 1–2 人日；业务任务扩展另估 | 后台需求明确且 Core 对应能力门禁已通过 | 用户关闭登录启动、系统批准状态、前台/CLI并发、离线与重启恢复、通知权限拒绝 |

diff 当前在 64 位平台上比较两份各 1 万行文本，仅 `(10001 × 10001)` 个 Int 矩阵元素就约占 800 MB；这是源码推导，不是内存测试结果。标准库 `difference(from:)` 在病态输入上仍有 O(n×m) 最坏时间复杂度，因此必须同时验证输入限制、异步调度及结果缓存，不能承诺换用标准库即获得线性性能。[Swift 官方 SE-0240](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0240-ordered-collection-diffing.md) 此外，取消外层 Task 不等于中断标准库内部的同步计算；需明确超限降级和过期结果丢弃策略。

本表的 P0–P3 为主 Agent 汇总后的全局优先级；专项报告中的顺序号仅表示各自领域的推进顺序。

## 6. 选型准入与维护方式

每个拟引入包先通过下列门槛，再进入局部验证：

1. **能力匹配**：说明省掉哪段现有实现或补上哪个已确认缺口，不能只给功能清单。
2. **版本匹配**：核对拟采用的稳定 tag 的 Package.swift、依赖树和发行说明；HEAD 只能说明当前开发状态，不能代替稳定版契约。
3. **许可明确**：按具体版本的许可证及传递依赖保留声明；商业双许可需确定适用路径。本报告仅记录上游声明。
4. **兼容证据**：区分最低部署版本、Swift tools 版本、Swift language mode 和本项目实际构建。manifest 可接受不等于 Swift 6 严格并发检查或运行验收通过。
5. **维护可承受**：结合发布节奏、实际变更、已知限制与问题响应判断，不以 star 数代替成熟度，也不单凭久未发布断言不可用。
6. **可退出**：通过既有 HubTextArea、TextDiff，以及建议新增的 CredentialStore 接口隔离依赖，避免在业务模型中扩散第三方类型。

不建议本轮同时替换 UI 框架、状态架构、网络层和存储方案。当前 `@Observable`、URLSession 与既有 Core 已能作为复用底座；扩大替换范围会增加迁移成本，且不直接解决本次发现的主要缺口。

## 7. 本轮交付与限制

本轮新增本汇总和三份专项报告，并在 [文档入口](../../README.md) 增加链接。未新增 Swift Package、未修改业务源码、未运行候选库 POC、未操作 Keychain、用户 Agent 配置、签名或发布系统。

校验范围为报告内容、引用路径和现有源码的一致性；应用测试与运行兼容性不属于本次文档调研的通过项。上游资料核查日为 2026-11-23，实际采用时应复核版本及依赖。现有历史台账与架构稿中的完成状态保持原样，本报告不提升任何部署或发行能力的状态。
