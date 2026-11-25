# macOS 基础 UI 与设置组件盘点

时点说明：这是 2026-11-23 的盘点快照。下文行号和「未实施」对应当时的树。服务端与 RR 交付已落地，见 [交付汇总](../implementation/macos-reuse-result.md)。Sparkle（RR-16）与 Helper/通知（RR-17）仍未做。

实施后路径说明：RR-15A 已将视图移至 `AgentHubAppUI`，下列源码链接已同步到当前目录；能力描述与行号仍为盘点时快照，当前实现以[实施台账](../implementation/macos-reuse-status.md)为准。

核查日：2026-11-23。范围：现有工作区中的 SwiftUI/AppKit 界面；只读盘点与官方资料核查，未安装库、未改代码、未编译候选或运行 UI 验收。文中人日为单人实施及局部回归的粗估，不是排期承诺。

## 结论

基础 UI 不需要引入一套新的第三方组件库。现有应用已经使用 Apple 的窗口、设置、菜单、表单、文本输入与分栏能力；主要维护负担来自自绘选择控件和手工列表交互，而不是缺少框架。

建议保留 `Hub*` 入口与品牌主题，把内部实现尽量收敛到系统控件。首先验证原生 `List(selection:)` 能否承担资产列表选择；随后评估原生 `Picker`、`Toggle` 对单选、多选和分段控件的替代。设置窗口已经完成原生接入，不推荐为了窗口管理再引入 Settings 库。

`HSplitView` 当前承载四栏，不能把只提供两栏或三栏的 `NavigationSplitView` 视为等价替换。三栏导航加 `.inspector` 是可行的设计候选，但属于布局重构，优先级低于减少手工交互。

## 当前实现与原生边界

代码定位以仓库根目录为基准；链接指向真实源码，行号为本次工作区快照。`HubControls.swift` 343 行、`HubStyle.swift` 395 行、`HubComponents.swift` 422 行，合计 1160 行；其中包含主题、品牌绘图和业务组件，不能当作可删除代码量。

| 能力 | 代码证据 | 当前边界与维护成本 | 建议 |
|---|---|---|---|
| 技术栈 | [Package.swift](../../../apps/macos/Package.swift)，第 1、7、12–14 行 | Swift tools 6.0、最低 macOS 14；只依赖本地 Core 包，无第三方 UI 依赖 | 保留原生技术路线 |
| 主窗口、菜单、设置场景 | [AgentHubApplication.swift](../../../apps/macos/Sources/AgentHubAppUI/AgentHubApplication.swift)，第 66–81、84 行 | `WindowGroup`、`Settings`、`Commands` 已由 SwiftUI 承担；菜单已有快捷键和禁用语义 | 直接继续用系统能力 |
| 设置页面 | [SettingsView.swift](../../../apps/macos/Sources/AgentHubAppUI/Screens/SettingsView.swift)，第 12、30、351 行 | 四页 `TabView`、分组 `Form`、`LabeledContent`、`@AppStorage`；地址校验、服务连接和诊断导出是业务内容 | 保留；不要重复接入设置窗口库 |
| 四栏壳布局 | [MainView.swift](../../../apps/macos/Sources/AgentHubAppUI/MainView.swift)，第 111、124 行 | 原生 `HSplitView` 提供拖动分隔；自管侧栏/检查器显示、栏宽与目的地；布局本身不是手写分栏引擎 | 当前保留；导航重构暂缓 |
| 侧栏 | 同上，第 183、229 行 | `ScrollView` 加按钮；自管目的地、选中态，未使用 sidebar List | 作为第二批 List 候选，业务目的地映射保留 |
| 资产列表 | 同上，第 421–449、1110 行；[HubStyle.swift](../../../apps/macos/Sources/AgentHubAppUI/HubStyle.swift)，第 171 行 | `ScrollViewReader`、`LazyVStack`、按钮行，自管焦点、方向键、滚动跟随与选中绘制 | 优先验证 `List(selection:)`；保留行内容和分页逻辑 |
| 按钮 | [HubStyle.swift](../../../apps/macos/Sources/AgentHubAppUI/HubStyle.swift)，第 219、248 行 | 原生 `Button` 加 `ButtonStyle`；自管品牌颜色、按下/悬停/禁用外观，不是重写按钮事件引擎 | 保留薄封装，不必为减少代码破坏现有样式 |
| 单行/多行输入 | [HubControls.swift](../../../apps/macos/Sources/AgentHubAppUI/HubControls.swift)，第 23、54、219 行；[HubStyle.swift](../../../apps/macos/Sources/AgentHubAppUI/HubStyle.swift)，第 362 行 | `TextField` / `TextEditor` 保留原生输入和选区；自管边框、标签与焦点外环 | 保留入口和轻量主题；正文编辑能力由专项报告评估 |
| checkbox | [HubControls.swift](../../../apps/macos/Sources/AgentHubAppUI/HubControls.swift)，第 81 行 | 自绘按钮切换状态，再以 `accessibilityRepresentation` 提供原生 Toggle 表示；仍需维护两套可见/无障碍表现 | 原生 `Toggle(.checkbox)` 是减负候选；视觉是否可接受待验证 |
| 下拉选择 | 同上，第 130 行 | 原生 `Menu` 加自绘闭合态，手管值、勾选、可访问性；已有原生菜单交互 | 优先比较 `Picker(.menu)`，在 `HubSelect` 内替换，业务调用不变 |
| radio | 同上，第 186、242 行 | `HubRadioGroup` 自管方向键；AppKit `NSButton(.radio)` 子类又负责绘制、焦点环、键码与尺寸 | 简化价值高；比较 `Picker(.radioGroup)` 与标准 `NSButton` 绘制 |
| 分段切换 | [HubComponents.swift](../../../apps/macos/Sources/AgentHubAppUI/HubComponents.swift)，第 5 行 | `HStack` 加按钮，自管选中态与宽度；注释明确要求内容宽度而非撑满 | 比较 `Picker(.segmented).fixedSize()`；不要假定能精确复现外观 |
| 空态 | 同上，第 360 行 | 约 50 行静态视图组合，有标题、说明和操作 | `ContentUnavailableView` 可替代；代码收益低，保持 `HubEmptyState` 入口即可 |
| 徽标、品牌图案、交付轨迹 | 同上，第 54、158、221、241 行 | 业务状态和品牌展示，并非标准控件引擎 | 保留；无需为短小视图额外引库 |
| 工具栏与窗口标题 | [MainView.swift](../../../apps/macos/Sources/AgentHubAppUI/MainView.swift)，第 610 行；[HubComponents.swift](../../../apps/macos/Sources/AgentHubAppUI/HubComponents.swift)，第 413 行；[AgentHubApplication.swift](../../../apps/macos/Sources/AgentHubAppUI/AgentHubApplication.swift)，第 247 行 | 原生 Toolbar 加标题隐藏适配；macOS 15 分支已有可用性判断，macOS 14 使用 AppKit 桥接 | 保留小型适配；不需广泛 introspection |
| 外观与主题 | [HubStyle.swift](../../../apps/macos/Sources/AgentHubAppUI/HubStyle.swift)，第 31、50 行 | 持久化 system/light/dark 及语义色板 | 保留品牌角色；后续单独验证高对比度与系统辅助功能偏好 |

## Apple 原生方案的适用性

Apple SDK 不是通过 SPM 下载的开源组件库；随 Xcode/系统 SDK 提供，使用遵循 Apple SDK 许可。本轮根据官方 API 文档确认最低系统可用性，未逐一验证所有重载在项目当前 SDK 下的编译情况。SDK 中最新示例出现的新 API 不能直接视作 macOS 14 可用。

| 候选 | 官方最低 macOS | 能替代的工作 | 本项目判断 |
|---|---|---|---|
| [Settings Scene](https://developer.apple.com/documentation/swiftui/settings) | 11 | 设置菜单入口与窗口显示管理 | 已采用，保持 |
| [List](https://developer.apple.com/documentation/swiftui/list) + selection | 10.15（具体重载另查） | 选择模型、列表容器和平台交互 | 资产列表第一候选；键盘、选区与分页刷新仍须实测 |
| [Table](https://developer.apple.com/documentation/swiftui/table) | 12 | 多列数据、选择、排序入口 | 当前资产列表是卡片式摘要，先用 List；若活动/版本页需要多列比较再使用 Table。排序数据仍由应用更新 |
| [NavigationSplitView](https://developer.apple.com/documentation/swiftui/navigationsplitview) | 13 | 两栏或三栏导航与可见性管理 | 不直接替换四栏 HSplitView；可与 inspector 组合验证 |
| [inspector](https://developer.apple.com/documentation/swiftui/view/inspector(ispresented:content:)) | 14 | 根据场景展示检查器 | 与当前最低系统相符；需要验证窗口宽度、工具栏和四栏密度 |
| [RadioGroupPickerStyle](https://developer.apple.com/documentation/swiftui/radiogrouppickerstyle) | 10.15 | 单选组呈现 | 优先验证能否删除自绘 radio/键盘分支 |
| [ButtonStyle](https://developer.apple.com/documentation/swiftui/buttonstyle) | 10.15 | 原生按钮的主题化 | 当前路线正确，可继续作为薄封装 |
| [ContentUnavailableView](https://developer.apple.com/documentation/swiftui/contentunavailableview) | 14 | 无内容/无搜索结果的标准展示 | 低成本可选项，优先级低于列表/选择控件 |

Swift 6 工具链可编译 Swift 5 语言模式的依赖；`swift-tools-version`、包语言模式和完整严格并发兼容是不同问题。仓库 tools 6.0 与任一候选的 manifest 只是静态约束证据，不等同于候选已在当前应用中构建通过。

## 两个第三方候选及不采用理由

### Settings：成熟的窗口管理专项库，但本项目收益小

[Settings](https://github.com/sindresorhus/Settings) 提供 AppKit 设置窗口管理和 SwiftUI 面板桥接，支持 SPM，MIT 许可；README 列出了多款使用它的应用。仓库未归档，但最新 HEAD 提交日期为 2025-11-10，不能据此声称维护活跃。官方 Releases API 标记的最新非预发布版本为 **3.1.1（2024-05-07）**，与标签列表中首先显示的 `v3.0.0` 不同；选型不能把 tags 第一项直接当最新版。[仓库](https://github.com/sindresorhus/Settings)、[最新 release 元数据](https://api.github.com/repos/sindresorhus/Settings/releases/latest)、[HEAD 元数据](https://api.github.com/repos/sindresorhus/Settings/commits?per_page=1)。

本轮读取的稳定版 **3.1.1** 与 main manifest（HEAD `f414757`）均要求 **tools 5.8、macOS 10.13**，并包含资源处理；旧 tag `v3.0.0` 为 tools 5.7。Swift 6 严格并发兼容与当前应用桥接均未实测。[3.1.1 Package.swift](https://github.com/sindresorhus/Settings/blob/3.1.1/Package.swift)、[main Package.swift](https://github.com/sindresorhus/Settings/blob/f41475771f65379ca10852c95119a7f53f0de5a5/Package.swift)。

**判断：暂不采用。** Agent Hub 已有 Settings Scene、TabView 和 grouped Form；迁入 SettingsWindowController 会增加桥接与窗口生命周期接线，却不能替代地址校验、会话状态等业务逻辑。仅在后续出现明确的原生 Settings Scene 无法满足的 AppKit 面板或窗口切换需求时重新评估。

### SwiftUI Introspect：保留为针对性补丁候选

[SwiftUI Introspect](https://github.com/siteline/swiftui-introspect) 用公开方法查找底层 AppKit/UIKit 控件，MIT 许可、支持 SPM；作者要求按系统版本选择 introspection 目标，并提醒系统升级后底层视图可能变化。它能为 SwiftUI 未暴露的属性提供出口，但不是标准控件库，也不能把自绘控件自动还原为原生控件。

官方 Releases API 最新稳定版为 **27.2.0（2026-11-21）**；该 tag 和 main manifest 均要求 **Swift tools 6.2、macOS 12**，并启用多项 upcoming language features。项目文档记录本机工具链为 6.2.1，但本轮未运行工具链/候选构建核验；macOS 14 部署目标在静态约束上满足。HEAD `ddf6849` 日期为 2026-11-22，未归档。上述是候选仓库状态，不是本项目集成通过证据。[稳定版 Package.swift](https://github.com/siteline/swiftui-introspect/blob/27.2.0/Package.swift)、[release 元数据](https://api.github.com/repos/siteline/swiftui-introspect/releases/latest)、[HEAD 元数据](https://api.github.com/repos/siteline/swiftui-introspect/commits?per_page=1)。

**判断：暂不采用。** 当前窗口标题适配规模很小，原生公开修饰符和现有桥接已足够；只有发现具体、可复现的底层控件缺口时才按点引入，并把系统版本回归列为维护成本。

## 建议的迁移顺序与验收

下面是后续可执行工作包，本轮没有执行。第一批建议总投入约 3–6 人日，按门槛逐项推进，不能把候选全部默认纳入。

| 优先级 | 动作与范围 | 估算 | 验收与决定门槛 |
|---|---|---|---|
| P1 | 在 `MainView.assetContext` 中比较 `List(selection:)` 与现有 LazyVStack，保留 `AssetContextRow`、搜索、分页、选中 ID 和模型调用 | 1–2 人日 | 中文搜索、方向键、无选中首项、翻页/刷新后选中状态、滚动、VoiceOver、焦点环、明暗外观；满足现有行密度与视觉才迁入 |
| P1 | 在 `HubRadioGroup` 内验证 `.radioGroup` 或标准 NSButton 绘制，保留所有页面入口 | 0.5–1 人日 | 鼠标、Tab/Shift-Tab、空格和方向键；组标签/选中值播报；禁用态；设置外观实时切换；明确是否接受系统视觉 |
| P1 | 在 `HubSelect`、`HubCheckboxStyle`、`HubSegmentedControl` 内比较标准 Picker/Toggle | 1–2 人日 | Menu 键盘选择和值绑定、checkbox 空格切换/读屏、分段选中语义及内容宽度；保留焦点管理和业务值，不引入双份状态 |
| P2 | `HubEmptyState` 内部比较 `ContentUnavailableView` | 0.25–0.5 人日 | 标题/说明/操作可访问性、长中文换行和窄窗布局；没有明显收益可保持现状 |
| P3 | 原生三栏 `NavigationSplitView` 加 `.inspector` 与四栏 HSplitView 比较 | 2–4 人日，独立估算 | 1100pt 最小窗口、分栏宽度、显隐持久化、详情路由、工具栏、快捷键及多窗口行为；需先确认布局目标 |
| 暂缓 | 接入 Settings 或 Introspect | 不分配实施预算 | 只有先给出当前原生方案无法满足的具体问题，才进入 POC |

实施时应先更新 [原生基础控件约定](../../design/native-controls.md) 对“组件内部实现”的描述；其第 26 行要求页面统一走 Hub 入口，并不妨碍在 Hub 组件内部采用系统样式。不要让业务页面绕过统一入口，也不要在未做视觉取舍时承诺同时保留全部像素规格并消除全部自绘。

## 证据限制

- 代码与官方网页/manifest 读取已完成；Context7 一次 library resolve 因 fetch failed 未取得内容，改用 Apple 官方 Markdown 文档与 GitHub 官方仓库/API。
- 没有安装第三方依赖、没有候选编译、没有截屏对比或本轮 UI 实测。因此“兼容”只表示已知平台静态约束相符，其他均列入后续验收。
- 已有文档记录的 2026-11-23 原生验证属于此前结果，本报告没有将其当作替换后方案的验证。
- 维护状态按 release、HEAD、归档状态和文档证据判断，未以 star 数给候选背书。
