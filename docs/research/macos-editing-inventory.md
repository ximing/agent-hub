# macOS 编辑、预览与版本差异组件盘点

时点说明：这是 2026-11-23 的盘点快照。下文行号和「未实施」对应当时的树。服务端与 RR 交付已落地，见 [交付汇总](../implementation/macos-reuse-result.md)。Sparkle（RR-16）与 Helper/通知（RR-17）仍未做。

核查日期：2026-11-23。范围：当前工作区源码及上游官方文档、仓库、发布记录。本轮只做静态盘点和在线核查，没有安装候选、编译集成或运行性能实验。成本为熟悉 SwiftUI 的开发者人日估算，不含产品交互重新设计。

## 结论

现有编辑器已经复用系统 `TextEditor`，继续保留 `HubTextArea` 作为薄封装。需要查找替换、精确选择区或更强撤销控制时，优先评估 `NSTextView` 桥接；只有明确需要代码编辑功能时，再验证专项库。

优先值得替换的是自写差异算法内核：保留现有 `TextDiff.Line`、行号和末尾换行语义，评估 Swift 标准库 `difference(from:)`，同时增加离开视图计算、缓存和规模限制。标准库最坏时间仍可能是 O(n×m)，不能把换算法等同于消除卡顿。

Markdown 渲染与编辑是两件事。当前“预览”是原文只读视图。需要完整块级 Markdown 时，可把 MarkdownUI 2.4.1 作为 macOS 14 下的过渡候选，但它已进入维护模式；其后继 Textual 0.5.0 要求 macOS 15，不能直接接入当前最低 macOS 14 的产品。[MarkdownUI 声明](https://github.com/gonzalezreal/swift-markdown-ui)、[Textual 0.5.0 manifest](https://github.com/gonzalezreal/textual/blob/0.5.0/Package.swift)。

## 当前实现与维护边界

下表行号对应核查时工作区；这些文件包含已有用户修改。本报告没有调整它们。

| 位置 | 已有能力 | 边界与建议 |
|---|---|---|
| `apps/macos/Package.swift:1–14` | Swift tools 6.0、macOS 14、仅本地 AgentHubCore 依赖 | 候选须满足 macOS 14；tools-version 与 Swift 6 严格并发兼容是不同证据 |
| `apps/macos/Sources/AgentHubApp/HubControls.swift:219–239`，`HubTextArea` | 原生 `TextEditor`，等宽字体、主题、焦点边框、禁用态 | 是轻量样式封装，不是重写文本引擎；保留入口，方便以后替换内部实现 |
| `apps/macos/Sources/AgentHubApp/Screens/AssetEditorView.swift:283–310` | Prompt 在正文/预览间切换；编辑共用 `HubTextArea` | 预览使用 `Text(editor.body)`，未解析完整 Markdown；不要把它称为 Markdown 渲染器 |
| `apps/macos/Sources/AgentHubApp/Screens/SkillPackageEditorView.swift:57–154` | 扁平相对路径文件列表、frontmatter 字段/正文、校验结果、选中文件编辑 | “目录预览”是草稿内容查看；没有代码高亮、折叠、行号和 Markdown 排版 |
| `apps/macos/Sources/AgentHubApp/Screens/AssetLibraryView.swift:413–434` | 原文选择、复制、主题 | 原文查看有价值；新增富文本模式时应保留复制原始正文能力 |
| `apps/macos/Sources/AgentHubUI/PromptText.swift:32–70` | 占位符发现、必填项、一次字面替换，插入值不递归解析 | 属于业务语义，保留；模板引擎可能引入不同转义和执行语义，不能随编辑器一起替换 |
| `apps/macos/Sources/AgentHubUI/SkillPackageEditing.swift:6–89,176–217,238起` | 调 Core API；仅在明确未实现错误时回退；路径/大小/内容约束及 frontmatter 子集解析 | 文本控件不提供这些能力。Core 已有实现，回退是否仍必要可另做清理，不与组件迁移混做 |
| `apps/macos/Sources/AgentHubUI/TextDiff.swift:64–145` | 逐行 LCS；空行、行号、末尾 LF、相同分支先删除的确定性输出 | 时间和矩阵空间 O(n×m)，适合短正文；优先评估标准库算法并保留业务表示 |
| `apps/macos/Sources/AgentHubApp/Screens/RevisionHistoryView.swift:375–451,679起` | 同步构造 diff；计数、行号、增删底色、逐行无障碍文本，`LazyVStack` 展示 | 算法在 View 构建路径中执行；懒加载行视图不减少前置 diff 计算成本；显示层继续保留 |
| 同上 `:622–645`，`readableBody` | Skill 按相对路径排序，把内联文本以路径标题拼接后比较；显示遗漏文件提示 | 不是逐文件/元数据/二进制比较，重命名也不是独立操作；替换算法不会补齐这些语义 |

现有 `TextDiffTests.swift:5–93` 已覆盖空文本、内空行、末尾换行、增删统计和重复行 tie-break。换算法后需要区分必须保持的内容语义与允许改变的等价编辑路径，不能仅按新增删除计数判断成功。

`SkillPackageLimits` 在 `swift/AgentHubCore/Sources/AgentHubCore/SkillPackage.swift:6–9` 允许单文件 1 MiB、包 8 MiB、200 文件。字节上限不足以约束行数乘积：两侧各 10,000 行时，现矩阵约 `(10001×10001×8)` 字节，即约 800 MB（64 位 Int 的理论估算，不是测量，尚未计字符串/结果）。

## 系统方案

| 方案 | 能复用什么 | 不会自动解决什么 | 判断 |
|---|---|---|---|
| SwiftUI `TextEditor` | 系统多行编辑、选区和基础文字交互；当前已使用 | 当前封装没有查找替换/行号/高亮；新 SDK 示例的选择区 API 不能假设 macOS 14 可用 | 保留作基础编辑入口 |
| AppKit `NSTextView` + `NSViewRepresentable` | 系统文本架构、`NSTextFinder`、UndoManager、细粒度编辑控制 | SwiftUI 双向绑定、焦点、marked text、更新回环仍需薄适配 | 功能升级时第一顺位；不自行实现文字布局引擎 |
| 标准库 `CollectionDifference` / `difference(from:)` | 有序集合增删差异，无额外第三方依赖 | 不提供 unified diff UI、行号、hunk、newline标记、缓存与取消 | 推荐替换算法内核的首个验证对象 |

Apple 官方说明见 [TextEditor](https://developer.apple.com/documentation/swiftui/texteditor)、[NSTextView](https://developer.apple.com/documentation/appkit/nstextview)。`difference(from:)` 自 Swift 5.1 提供，官方文档给出的最坏复杂度仍为 O(n×m)；当前 Swift 主分支实现采用线性空间 Myers，但这不是所有已发工具链的内存保证，实际应核对项目工具链并测量。[SE-0240](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0240-ordered-collection-diffing.md)、[标准库源码](https://github.com/swiftlang/swift/blob/main/stdlib/public/core/Diffing.swift)。

## 三条第三方候选路线

发布信息来自核查日 GitHub 官方 API 的 `releases/latest`；版本是候选基线，不是安装建议。另查看当前 main 的 manifest 与 README，以辨认发布版本之后的方向。下面所列 tag manifest 已逐项读取，不能用 main 的当前状态替代锁定版本核验。

| 路线 | 版本、平台与许可证 | 维护/能力证据 | 适配成本与结论 |
|---|---|---|---|
| CodeEditTextView | 最新发布 0.12.1，2025-07-30；tag manifest 为 macOS 13、tools 5.9、SPM；MIT | 仓库未归档，最近 push 2026-10-17。提供专项代码文本视图；README 明示只适合特定场景，不与系统文字能力等价 | 须适配 NSView/SwiftUI、主题、焦点/Undo、绑定；manifest 还有 TextStory、Collections 和 SwiftLint 构建插件。作为代码文件编辑的第二顺位候选，暂不全局替换 Prompt 编辑器 |
| STTextView | 最新发布 2.4.1，2026-09-08；tag manifest 为 macOS 14、tools 5.9、SPM，含 SwiftUI 包装；GPLv3 / 商业许可 | 仓库未归档，最近 push 2026-10-06。TextKit 2、行号、查找替换、撤销、插件化语法高亮；高亮不等于全部内建 | 功能贴合，但作者许可证要求直接影响分发选择，不能当 MIT 组件直接引入；采用资格确定后才值得验证。Swift 6 严格并发与中文输入仍未实测 |
| MarkdownUI → Textual 渲染路线 | MarkdownUI 2.4.1，2024-10-13：macOS 12、tools 5.6、SPM、MIT；Textual 0.5.0，2026-06-15：macOS 15、tools 6.0、SPM、MIT | MarkdownUI 当前 README 明确维护模式，新开发转向 Textual。两者用于显示，不是可编辑 Markdown 文档引擎 | macOS 14 需要完整 Markdown 时，MarkdownUI 可做薄封装过渡；Textual 暂缓。不能仅为这一个组件提升产品最低系统 |

来源：[CodeEditTextView README](https://github.com/CodeEditApp/CodeEditTextView)、[0.12.1 manifest](https://github.com/CodeEditApp/CodeEditTextView/blob/0.12.1/Package.swift)、[发布记录](https://github.com/CodeEditApp/CodeEditTextView/releases/tag/0.12.1)；[STTextView README](https://github.com/krzyzanowskim/STTextView)、[2.4.1 manifest](https://github.com/krzyzanowskim/STTextView/blob/2.4.1/Package.swift)、[2.4.1 许可证](https://github.com/krzyzanowskim/STTextView/blob/2.4.1/LICENSE.md)、[发布记录](https://github.com/krzyzanowskim/STTextView/releases/tag/2.4.1)；[MarkdownUI 2.4.1 manifest](https://github.com/gonzalezreal/swift-markdown-ui/blob/2.4.1/Package.swift)、[发布记录](https://github.com/gonzalezreal/swift-markdown-ui/releases/tag/2.4.1)；[Textual README](https://github.com/gonzalezreal/textual)、[0.5.0 manifest](https://github.com/gonzalezreal/textual/blob/0.5.0/Package.swift)、[发布记录](https://github.com/gonzalezreal/textual/releases/tag/0.5.0)。维护 push 日期由各仓库 [CodeEditTextView API](https://api.github.com/repos/CodeEditApp/CodeEditTextView)、[STTextView API](https://api.github.com/repos/krzyzanowskim/STTextView)、[Textual API](https://api.github.com/repos/gonzalezreal/textual)、[MarkdownUI API](https://api.github.com/repos/gonzalezreal/swift-markdown-ui) 核查。push 日期只作维护活动信号，不代表最新发布或质量保证。

## 推荐顺序与迁移范围

| 优先级 | 决策 | 涉及范围 | 估算 |
|---|---|---|---|
| P1 | 验证标准库 diff 内核；保留 `TextDiff.Line` 及 SwiftUI diff 展示 | TextDiff、相关测试、RevisionHistory 的计算位置；补按 revision pair 缓存、过期任务结果丢弃、规模保护。标准库同步函数本身不支持细粒度协作取消，取消 Task 不等于中断计算 | 2–4 人日 |
| P2 | 保留 `HubTextArea`；有查找替换需求后验证 NSTextView 桥接 | HubControls 内部实现、菜单命令与焦点，不改 AssetEditorModel/包校验语义 | 2–4 人日 |
| P2（需求成立时） | 富文本预览独立封装；macOS 14 可验证 MarkdownUI 过渡 | AssetEditor、SkillPackageEditor、AssetLibrary 的预览入口及主题；原文编辑/复制入口保留 | 1–3 人日 |
| P3 | 代码文件试用 CodeEditTextView；STTextView 保留为许可证条件候选 | 先限 Skill 的 `.sh/.py/.js/.json`；高亮需额外核查组件/语法资源，不能假设引入即具备 | 单候选验证 2–3 人日，产品化另估 |
| 暂缓 | Textual；完整 IDE 级编辑器、三方合并、代码执行 | 最低系统或业务需求尚不成立 | 不排实施 |

这些人日存在重叠，不宜简单相加。不建议为保持微小外观差异重新实现 IME、排版、撤销或搜索引擎。

## 后续验收方案（本轮未执行）

1. **中文输入与编辑**：拼音/双拼候选期切换、连续组合输入、选中替换、粘贴多行、emoji、组合字符、混合 RTL；SwiftUI 状态刷新不得截断 marked text 或跳光标。
2. **撤销与状态**：逐次编辑的撤销/重做、切换文件和预览、保存后再撤销；不要重建视图导致 Undo 栈丢失，文件切换后的 Undo 不应串到另一文件。
3. **数据一致性**：编辑/预览/复制往返保留原始 UTF-8 文本；Prompt 占位符仍一次字面替换；Skill 路径、大小、可执行位和 frontmatter 约束保持。外链和远程图片行为应明确，并验证不会因打开预览意外加载私有资源。
4. **规模**：短正文、1 MiB 单文件、包总计8 MiB；diff 覆盖 1k/10k/50k 行、重复行、全不同、仅末尾换行变化。记录峰值内存、首屏时间和切换版本时主线程响应；超限时有明确降级，取消/切换后不发布旧结果。
5. **差异语义**：空与仅换行、重复行、LF 元数据、Unicode；校验重建新文本正确。若标准库给出不同但等价的编辑路径，需明确接受规则，而不是默默删除 tie-break 测试。
6. **视觉和无障碍**：macOS 14 与当前目标系统、浅深色、缩放、长行滚动、Tab/快捷键、VoiceOver 行号和增删含义。Markdown 覆盖表格、围栏代码、嵌套列表、链接、超长段落及复制。
7. **依赖兼容**：精确 tag 和传递依赖锁定后，在项目 Swift 6 配置构建；tools 5.9 可被 Swift 6 工具链读取，不能据此声称 Swift 6 language mode / strict concurrency 已验证。检查插件构建要求与包体积。

Context7 本次解析请求因 `fetch failed` 未返回资料，已回退官方仓库、Apple 文档与 Swift 官方源码；无兼容性实测结论。
