# 原生基础控件

设计基线：`macos-app.html` 只保留控件几何和视觉标记。稿里「正式部署门关闭」「只演示沙盒写入」是旧交互稿文案，不是当前安装行为。当前 Skill 安装以 `ManagedAssetInstaller` 为准。业务入口位于 `apps/macos/Sources/AgentHubAppUI/HubControls.swift`、`HubStyle.swift`、`HubComponents.swift`；资产上下文 List 位于 `MainView.swift`。四栏 `HSplitView` 保持不变。

## 统一规格与系统取舍

Hub 输入框和普通操作按钮继续采用最小高度 29 pt、圆角 6 pt、正文 12 pt、标签 11 pt 与 `HubPalette`。输入框绿色焦点边框、普通按钮角色、品牌图形和交付轨迹不在 RR-10 重写范围。

选择控件使用 macOS 原生 Picker/Toggle/List，优先保留系统键盘、焦点、无障碍、禁用及选中行为。公开 API 通过 `.controlSize(.small)`、字体、`.tint` 和外层最小高度协调密度；系统可能采用用户的强调色、焦点环与不同的 glyph/边框/圆角。29 pt 是选择控件外层的布局下限，checkbox 使用系统自然高度；不拉伸系统 glyph，也不承诺与旧自绘控件像素一致。系统负责 disabled 渲染，不再对整组选择控件额外降低透明度。

`HubAppearanceModifier` 为窗口安装 `HubControlTheme`。普通 `Button` 和 `TextField` 保持既有样式；主题中的 `HubCheckboxStyle` 内部显式使用 `.toggleStyle(.checkbox)`，避免递归。Picker 内部恢复 `.buttonStyle(.automatic)`，不继承普通操作按钮绘制。

| 用途 | 入口 | RR-10 内部实现与约定 |
| --- | --- | --- |
| 单行／多行文字字段 | `HubInput(title, text:, prompt:, axis:)` | 保留 HubInputStyle；已有外层标签时设置 `showsTitle: false` |
| 带外部焦点的字段 | `HubField` | 与 HubInput 共用 HubInputStyle，保留外部焦点绑定 |
| 正文编辑 | `HubTextArea(text:, minHeight:)` | 原生文字编辑，保留既有等宽字体、背景、焦点边框 |
| 普通按钮 | `Button` | 根部继承 HubActionButtonStyle 的 secondary 角色 |
| 主操作／危险／弱化操作 | `HubAction`／`HubActionButtonStyle(role:)` | primary、secondary、destructive、quiet 保持不变 |
| 下拉选择 | `HubSelect(title:, selection:, options:)` | `.menu` Picker；系统闭合态、指示器、选中勾和导航；保留泛型与 Optional 绑定；缺失选项显示禁用“请选择”，不自动改绑定；空 options 禁用 |
| 多选 | `Toggle`／`HubCheckboxStyle` | 标准 `.checkbox`，不再使用 Button 模拟勾选和额外的 accessibilityRepresentation |
| 互斥单选 | `HubRadioGroup(title:, selection:, options:)` | `.radioGroup` Picker + `horizontalRadioGroupLayout()`；删除 NSButton 子类绘制及两层手写方向键／焦点路由 |
| 分段选择 | `HubSegmentedControl` | `.segmented` Picker + `.fixedSize(horizontal: true, vertical: true)`；按内容理想宽度，系统负责分段、选中、按压、键盘与可访问角色 |
| 资产上下文 | `HubAssetContextList`／`assetListSelection` | `.inset` List(selection:)；保留 AssetContextRow 的标题、slug、摘要、收藏、Head、时间；系统负责行背景、选中、焦点、上下键与滚动跟随 |
| Source List 导航／其他按钮行 | `HubSelectableRowStyle` | 仅保留非资产 List 的既有按钮视觉；资产上下文不再使用 |
| 工具栏图标 | `HubToolbarButtonStyle` | 保持既有样式 |

## 资产选择与业务边界

List 没有初选时不由应用自动挑选第一项。行不再包 Button，也不再安装 `onMoveCommand`、额外 `focusable` 或 `ScrollViewReader.scrollTo`；Tab、方向键及可视范围由 List 管理。加载、空结果和失败提示覆盖在稳定的 List 上；页脚与“加载更多”、搜索提交、当前已加载页的收藏筛选保持原有业务流程。

显式 `assetListSelection` binding 的 getter 只向 List 投影当前可见的选中 ID；setter 通过 `proposeAssetSelection` 在提交前校验新 ID 仍可见且确实变化。List 给出的 nil（取消行高亮、筛选隐藏或加载期间）不创建新草稿、不清除业务 ID。切回全部时可恢复当前项高亮；请求完成后的缺失 ID 仍由 AssetBrowserModel 原有刷新策略清除。稳定的 Asset ID 用作 row tag，分页追加不以行索引替换选择。

RR-12 已在 `proposeAssetSelection` 赋值之前接入草稿保存、放弃与取消。协调器见 `apps/macos/Sources/AgentHubUI/DraftTransitionCoordinator.swift`，验证记录见 [RR-12](../archive/implementation/validation/rr12.md)。新建草稿和其他业务路由保留原有入口。搜索焦点快捷键、Command-R 与现有命令入口保持；实际原生快捷键验收见下文。

## 页面使用

业务页面继续走 Hub 入口，不直接复制 Picker/Toggle 样式。系统样式只在组件内部选择；菜单命令、系统文件面板继续保持 macOS 语义。已有 Hub 入口的标题、泛型值、绑定和 options 参数保持兼容。

```swift
HubInput("标题", text: $title)
HubSelect(title: "范围", selection: $scope,
          options: [("用户级", "user"), ("项目级", "project")])
Toggle("收藏", isOn: $favorite)
HubRadioGroup(title: "版本策略", selection: $mode,
              options: [("Pinned", .pinned), ("FollowLatest", .followLatest)])
HubAction(title: "保存", label: "保存草稿", enabled: canSave) { save() }
```

## 验证

RR-10 的命令、测试、视觉差异和原生 QA 范围以 [rr10 验证记录](../archive/implementation/validation/rr10.md) 为准。旧实现在 2026-11-23 的窗口检查不证明当前系统 Picker/List 通过 VoiceOver、键盘或 macOS 14 验收；不能仅凭样式源码将 G-07 标为通过。

实现依据：[Apple Picker](https://developer.apple.com/documentation/swiftui/picker)、[横向 radio group](https://developer.apple.com/documentation/swiftui/view/horizontalradiogrouplayout())、[List](https://developer.apple.com/documentation/swiftui/list)。
