# macOS 界面与系统交互：未充分复用能力的深入盘点

时点说明：这是 2026-11-23 的盘点快照。下文行号和「未实施」对应当时的树。服务端与 RR 交付已落地，见 [交付汇总](../implementation/macos-reuse-result.md)。Sparkle（RR-16）与 Helper/通知（RR-17）仍未做。

核查日：2026-11-23。范围：`apps/macos/Sources/AgentHubApp` 的 15 个 Swift 文件，结合 UI model 定点阅读。方法为符号检索、调用位置检查和关键实现阅读，不是逐行正确性审计。只交付文档，未运行应用、替换控件或安装依赖。

## 1. 判断方式

**最该复用的是现有系统交互和项目已有公共能力。** 某个功能没有使用第三方库，并不等于存在问题。下面把结论分为：

- **应复用**：当前有明确重复或已有通用能力，应纳入后续实现计划；具体行为仍需回归验证。
- **条件采用**：需求、设计或持久授权目标成立后才值得接入。
- **已复用／保留**：当前做法已经使用成熟底座，不建议更换。
- **业务保留**：通用组件不能接管项目语义。

优先级是本领域局部顺序；跨领域排序见[深入盘点总表](macos-reuse-deep-audit.md)。原生控件的基础对照、第三方设置与 introspection 库版本见[首轮 UI 报告](macos-native-ui-inventory.md)，编辑与 Markdown 候选见[编辑专项](macos-editing-inventory.md)。

## 2. 逐项盘点

路径均相对仓库根目录，行号对应核查时工作区。

| ID / 判断 | 现有代码证据 | 现在自行承担的工作 | 推荐复用与不能省掉的部分 | 优先级 / 工作量估算 |
|---|---|---|---|---|
| U-01 应复用，视觉须取舍 | `AgentHubApp/MainView.swift:421–449,1110` 的 `assetContext` / `moveAssetSelection` | 按钮行、方向键、选中 ID、滚动跟随、列表焦点 | 以 `List(selection:)` 接管列表选择与平台交互；行内容、远端分页、搜索、草稿保护继续由业务负责，不承诺无条件保留全部像素规格 | P1，1–2 人日局部对照 |
| U-02 应复用，视觉须取舍 | `AgentHubApp/HubControls.swift:186–215,242–343` 的 `HubRadioGroup` / `HubRadioButton` | 两层方向键处理、焦点、原生按钮子类绘制、尺寸 | 优先原生 radio Picker 或标准 NSButton 绘制；保留 Hub 入口和标签。减少控件实现维护，不改变 revision selector 等业务值 | P1，0.5–1 人日 |
| U-03 条件采用 | `HubControls.swift:81–115,130–183`；`HubComponents.swift:5–52` | checkbox 可见按钮与无障碍 Toggle 双份表示；Menu 闭合态、分段按钮选中态 | 在 Hub 内比较原生 Toggle/Picker；Menu 已复用原生弹出交互，不能称为从零实现菜单。验收当前29pt规格与原生视觉取舍 | P1，1–2 人日，与 U-02 有重叠 |
| U-04 应统一复用已有系统底座 | `Screens/ImportView.swift:319–348,361–369`；`ProjectsView.swift:927–979`；`SkillPackageEditorView.swift:222–239` | 三份目录面板配置、单/多选、URL归一、scope成对释放 | 抽取小型目录选择/授权作用域边界；内部继续 NSOpenPanel。可比较 `fileImporter` 或非阻塞 sheet，但不能为了抽象合并三种不同的授权、扫描和草稿语义 | P1，1–2 人日 |
| U-05 条件采用 | 同 U-04；源码未发现 `bookmarkData` 或 bookmark 恢复 | 目前选中 URL 在内存草稿中使用，尚无持久授权恢复 | 若要跨启动访问目录或交给 Helper，复用 Foundation security-scoped bookmarks，而非仅保存路径字符串；还需 stale 检测、重新授权和根身份核验。当前只做本次会话草稿时，不算已承诺功能的缺陷 | P2，1–3 人日；Helper共享另验 |
| U-06 应复用现有语义并统一系统格式化 | `MainView.swift:1169–1182` 的 `relativeTimestamp`；`RevisionHistoryView.swift:650–661` 的 `revisionDate/parseDate`；`Core/Support.swift:40` 的 `HubTime` | 多处重复 ISO8601 双分支解析；列表每次格式化新建 formatter；相对时间硬编码 zh_CN | 统一时间解析入口，底层仍用 Foundation；评估值类型 `ISO8601FormatStyle` / `Date.FormatStyle`，保留小数秒与无小数秒两类输入及无效值回显。现有 `HubTime` 是 internal，跨模块需明确公开边界，不能直接调用未公开符号 | P1，0.5–1 人日 |
| U-07 应复用已有 dirty 状态和系统确认 UI | `Screens/AssetEditorView.swift:184–185` 的关闭直接 `dismiss()`；`MainView.swift:37–44` 的 `beginNewDraft`；`AgentHubUI/AssetEditorModel.swift:90–94` 已有 `isDirty` | 有未保存标识，关闭/开始新草稿入口未统一经过草稿处置决策 | 复用 `isDirty`，用原生 alert/confirmation dialog 表达保存/放弃/取消；窗口关闭另需 macOS 14 可用的生命周期适配。关闭 sheet 不一定立即丢失共享 model，本项不把它等同已复现数据丢失。系统弹窗不决定何时覆盖业务草稿 | P1，1–3 人日 |
| U-08 条件采用 | `MainView.swift:633–668` 的自定义搜索工具栏 | 搜索图标、TextField、清除按钮、焦点、快捷键提示的容器 | 原生 `.searchable` 或 `NSSearchField` 可减少平台搜索交互维护；当前是提交搜索，不应擅自改为逐字请求。布局与 Command-F 行为验证后再决定，无需搜索框库 | P2，0.5–1.5 人日 |
| U-09 已复用／可收敛 | `Screens/SettingsView.swift:272–300` 的 `exportDiagnostics` | NSSavePanel、JSONSerialization、用户选择的目标写入 | 保存面板和 JSON 引擎本已复用系统；可用 Codable 诊断 DTO 收敛 schema，未来按需求考虑 FileDocument/fileExporter。不要把用户导出文件和受管配置的保全发布协议混用；导出 .atomic 写入不是替换 FileBackend 的理由 | P2，0.5–1 人日，可不改 |
| U-10 已复用／保留 | `AgentHubApp.swift:203–208` 的 `pasteCopiedText` | 四行 NSPasteboard 封装 | 已是成熟系统剪贴板能力，无需引入剪贴板包、跨应用历史或后台监听 | 保留，0 |
| U-11 已复用／保留 | `Screens/*` 中 ProgressView、sheet、FocusState、LabeledContent；`AssetLibraryView.swift:30`、`AssetEditorView.swift:127`、`RevisionHistoryView.swift:34` | 声明式加载、弹窗、焦点、按ID启动任务 | 已有 `.task(id:)` 与标准组件；不要把全部 Task 包装改成新任务库。取消后模型发布过期结果的问题须在模型层另审，视图自动取消不等于副作用自动回滚 | 保留，相关并发工作见基础设施专项 |
| U-12 条件采用 | `HubComponents.swift:360–410` 的 `HubEmptyState` | 空态图标、标题、说明、操作组合 | 可在保留 Hub 入口的前提下使用 ContentUnavailableView；约50行组合本身成本低，收益低于列表/单选 | P3，0.25–0.5 人日 |
| U-13 已复用／保留 | `MainView.swift:124` 的 HSplitView；`AgentHubApp.swift:66–81` 的 WindowGroup/Settings；`HubStyle.swift:248` 的 ButtonStyle | 四栏布局、品牌样式、窗口生命周期 | 都有系统底座；不存在必须用通用 UI 框架替换的依据。四栏与 NavigationSplitView 的两/三栏不是等价关系 | 保留；布局重构另立需求 |
| U-14 业务保留 | `Screens/DeploymentView.swift:49–103,391起`；`ActivityView.swift:94–155,313起`；`HubComponents.swift:241起` | 能力门禁、执行前信息、交付状态轴、恢复事件 | 继续使用标准视图组合承载业务。通用进度条、toast或确认弹窗不能替代部署计划、真实结果、冲突与恢复状态 | 保留；不按组件库重写 |
| U-15 业务保留，优先复用本项目模型 | `Screens/AssetEditorView.swift:484–578` 的 prompt变量JSON映射；`AgentHubUI/PromptText.swift:32–99` | 占位符名、一次字面替换、必填、草稿 JSON 映射 | PromptText 已用标准库 Regex；不引入通用模板语言改变转义/执行语义。`Contract/Content.swift:220–251` 虽有 PromptVariable/PromptContent，但为不可变解码模型，不是可直接替换的可编辑草稿；可提取 typed draft 适配，业务仍维护 | 保留；草稿收敛按需1–2人日 |

表中 `AgentHubApp/` 与 `AgentHubUI/` 指 `apps/macos/Sources/` 下对应目录；`Core/` 与 `Contract/` 指 `swift/AgentHubCore/Sources/AgentHubCore/` 和 `swift/AgentHubContract/Sources/AgentHubContract/`。估算为熟悉项目的单人工程量，包含局部验证，存在交叉，不能相加为承诺。

## 3. 原生方案的官方证据与适用约束

| 能力 | 官方资料 | 对当前项目的意义 |
|---|---|---|
| 目录选择 | [NSOpenPanel](https://developer.apple.com/documentation/appkit/nsopenpanel)、[fileImporter](https://developer.apple.com/documentation/swiftui/view/fileimporter%28ispresented%3Aallowedcontenttypes%3Aallowsmultipleselection%3Aoncompletion%3A%29)、[beginSheetModal](https://developer.apple.com/documentation/appkit/nssavepanel/beginsheetmodal%28for%3Acompletionhandler%3A%29) | fileImporter 此重载自 macOS 11 提供，返回URL仍须遵循scope访问生命周期；替换容器不会自动取得永久目录授权。AppKit额外选项有价值时继续使用面板 |
| 跨启动目录引用 | [URL.bookmarkData](https://developer.apple.com/documentation/foundation/url/bookmarkdata%28options%3Aincludingresourcevaluesforkeys%3Arelativeto%3A%29) | 基本API自macOS10.10提供；security-scope、签名、沙盒与跨进程访问需专门验证，不能仅按方法存在认定已经授权 |
| 搜索字段 | [searchable](https://developer.apple.com/documentation/swiftui/view/searchable%28text%3Aplacement%3Aprompt%3A%29-18a8f) | 此重载自macOS12提供，负责搜索UI，不自动实现远端搜索、取消、缓存或分页 |
| 时间 | [Date.ISO8601FormatStyle](https://developer.apple.com/documentation/foundation/date/iso8601formatstyle)、[RelativeDateTimeFormatter](https://developer.apple.com/documentation/foundation/relativedatetimeformatter) | FormatStyle自macOS12提供；小数秒解析在不同Foundation/Swift版本有差异，应保留已接受的输入样本验证，不能只按最新SDK示例简化 |
| 草稿处置提示 | [confirmationDialog 的 LocalizedStringKey 重载](https://developer.apple.com/documentation/swiftui/view/confirmationdialog%28_%3Aispresented%3Atitlevisibility%3Aactions%3A%29-87n66) | 可复用系统呈现；最新文档中的窗口dismissal API不一定覆盖macOS14，不能把限制sheet交互等同拦截所有窗口关闭 |

所有原生API随SDK提供，非新SPM包。此处核查的是文档与当前源码；没有进行编译可用性或实际多窗口、沙盒授权验收。

## 4. 当前页面覆盖清单

| 文件（均在 AgentHubApp） | 盘点内容 | 对应条目 |
|---|---|---|
| AgentHubApp.swift | Scene、Commands、Settings、剪贴板、AppKit窗口桥接 | U-10、U-13及首轮平台报告 |
| MainView.swift | 四栏、列表选择、搜索、保存/新草稿入口、相对时间、状态栏、Prompt sheet | U-01、U-06、U-07、U-08、U-11、U-13 |
| HubControls.swift | 输入、checkbox、Menu、radio、TextEditor | U-02、U-03、U-11及编辑专项 |
| HubStyle.swift | 主题、ButtonStyle、行/工具栏样式、错误与Section | U-13；业务标签与主题保留 |
| HubComponents.swift | 分段、品牌Shape、badge、交付轨迹、空态 | U-03、U-12、U-14 |
| Screens/AssetLibraryView.swift | sheet、按revision加载、原文查看/复制、现有取消检查 | U-10、U-11及编辑/网络专项 |
| Screens/AssetEditorView.swift | 编辑加载、关闭、dirty展示、变量草稿映射 | U-07、U-11、U-15 |
| Screens/SkillPackageEditorView.swift | 文件草稿、目录导入、GitHub导入入口 | U-04及格式/网络专项 |
| Screens/RevisionHistoryView.swift | 按资产加载、日期排序/解析、diff调用与展示 | U-06、U-11及编辑专项 |
| Screens/ImportView.swift | 显式选根、scope、detached扫描、错误与结果展示 | U-04、U-05、U-11及格式专项 |
| Screens/ProjectsView.swift | 多目录面板、路径草稿、表单sheet、分步提交 | U-04、U-05、U-11；项目映射是业务 |
| Screens/DeploymentView.swift | 计划/执行确认sheet、门禁、状态、调试路径 | U-11、U-14及网络专项 |
| Screens/ActivityView.swift | 业务事件列表、Job查询、恢复展示 | U-11、U-14及基础设施专项 |
| Screens/SettingsView.swift | AppStorage、能力缺口说明、诊断导出 | U-09、U-13及首轮平台报告 |
| Screens/LoginView.swift | 标准输入、提交、主操作与内存登录 | U-11及首轮Keychain专项 |

## 5. 后续验证重点

先验证 U-01/U-02/U-04/U-06/U-07；它们对应具体维护代码或已有业务状态的未充分复用。U-03/U-08 必须接受设计取舍后再迁移。U-05 依赖持久访问需求，不能因存在 bookmark API 就引入完整权限子系统。

验收至少覆盖：列表无初始选中时的方向键、筛选后ID、分页与滚动；radio/checkbox 的键盘与VoiceOver；目录选择取消、scope释放、单/多选差异；有/无小数秒、时区偏移与无效时间；保存/放弃/取消后原始草稿；关闭sheet、关闭窗口、新建草稿和切换资产四条不同路径。应用共享model和多窗口行为需要单独检查，不能用界面看似关闭作为数据生命周期结论。
