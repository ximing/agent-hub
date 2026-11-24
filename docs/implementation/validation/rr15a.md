# RR-15A：可导入 AppUI、Xcode 薄壳与稳定身份

日期：2026-11-23。Run：`run_beaf6b836a2f`。任务：`task_ac2602918fce`。

结构拆分、SwiftPM 开发入口、原生 Xcode App target、共享 scheme 和 Debug 真实构建已完成。原生交互 smoke 因当前 Mac 锁屏未能观察；Finder 启动、Commands/Settings 的界面交互以及 macOS 14 实机仍需补验。签名、公证及发行验收属于 RR-15B，未在此宣称通过。

## 变更与移动映射

新增 `AgentHubAppUI` target 和同名 library product，依赖既有 `AgentHubUI` / `AgentHubCore`。`AgentHubUI` 继续承接模型，本任务未编辑其文件，也未编辑 Core、Contract、CLI、FileBackend、其他 Package、CI 或主台账。

所有移动均以开始任务时的**工作区内容**为源，不以 HEAD 覆盖用户修改。移动前读取、保存并校验了 15 个文件的 SHA-256；快照留在 `/tmp/agent-hub-rr15a-before/`。其中以下 14 个文件在新路径与移动前逐字节一致：

| 原路径（相对 `apps/macos/Sources/AgentHubApp/`） | 新路径（相对 `apps/macos/Sources/AgentHubAppUI/`） |
|---|---|
| `HubComponents.swift` | `HubComponents.swift` |
| `HubControls.swift`（原本未跟踪） | `HubControls.swift` |
| `HubStyle.swift` | `HubStyle.swift` |
| `MainView.swift` | `MainView.swift` |
| `Screens/ActivityView.swift` | `Screens/ActivityView.swift` |
| `Screens/AssetEditorView.swift` | `Screens/AssetEditorView.swift` |
| `Screens/AssetLibraryView.swift` | `Screens/AssetLibraryView.swift` |
| `Screens/DeploymentView.swift` | `Screens/DeploymentView.swift` |
| `Screens/ImportView.swift` | `Screens/ImportView.swift` |
| `Screens/LoginView.swift` | `Screens/LoginView.swift` |
| `Screens/ProjectsView.swift` | `Screens/ProjectsView.swift` |
| `Screens/RevisionHistoryView.swift` | `Screens/RevisionHistoryView.swift` |
| `Screens/SettingsView.swift` | `Screens/SettingsView.swift` |
| `Screens/SkillPackageEditorView.swift` | `Screens/SkillPackageEditorView.swift` |

原 `AgentHubApp/AgentHubApp.swift` 的现有内容移入 `AgentHubAppUI/AgentHubApplication.swift`。仅移除 `@main`，将 App 类型改名为 `AgentHubApplication`，公开其类型、无参初始化器和 `body`，并将相同的主窗口标题接到 package 的本地化资源；视图、状态、命令和设置仍为内部类型。两个 10 行入口分别位于：

- SwiftPM：`Sources/AgentHubApp/AgentHubApp.swift`，`AgentHubDevelopmentMain.main()`。
- Xcode：`XcodeApp/AgentHubMacApp.swift`，`AgentHubMacMain.main()`。

二者均只 `import AgentHubAppUI` 并调用 `AgentHubApplication.main()`；共享 App 持有既有模型装配、主场景、Commands、Settings。Xcode 的 Sources phase 仅编译后一个入口，通过本地 Package 的 **library product** 链接 AppUI，没有导入 executable target 或复制视图源码。

`HubCommands` 与快照逐字一致：12 个 Button 声明，其中一个遍历四种资产，展开后为 15 个业务命令；另保留系统 Settings 场景。四栏 `HSplitView` 所在 `MainView.swift` 逐字节保留。既有 `WindowGroup` 也保留，单主 `Window`、草稿处置、关闭及 Cmd-Q 协调由 RR-12 一起实施；本任务不提前宣称其已完成。

资源为 `Resources/{en,zh-Hans}.lproj/AgentHubAppUI.strings`，通过 `Bundle.module` 读取 `appTitle = Agent Hub`，呈现文字保持原值。原有品牌图形与 SF Symbols 无外部图片资源。整个依赖图只有原有本地 Packages，无需新增 `Package.resolved`，没有新增第三方工具或 bundle 脚本。

## Xcode 项目与身份

- Project：`apps/macos/AgentHub.xcodeproj`。
- Native App target：`AgentHub`。
- 共享 scheme：`AgentHubMac`，Run/Analyze 使用 Debug，Profile/Archive 使用 Release。
- 本地 Package 引用为项目所在目录 `.`，product 为 `AgentHubAppUI`。
- SwiftPM 自动 scheme 仍叫 `AgentHub`，因此使用明确不同的原生 scheme 名以避免歧义。

仓库未发现既有 `CFBundleIdentifier` 或 `PRODUCT_BUNDLE_IDENTIFIER`，本任务固定以下选择，后续版本保持身份：

| 配置 | Bundle identifier | 产物 / 显示名称 | 版本 / build | 最低系统 |
|---|---|---|---|---|
| Debug | `com.ximing.agenthub.dev` | `AgentHubDev.app` / Agent Hub Dev | `0.1.0` / `1` | macOS `14.0` |
| Release | `com.ximing.agenthub` | `AgentHub.app` / Agent Hub | `0.1.0` / `1` | macOS `14.0` |

两个配置使用不同的 bundle 身份及默认偏好域，为 RR-13 的服务/账户凭据命名域提供固定应用身份；尚未实现 Keychain 持久化或共享访问组。SwiftPM 的 `swift run --package-path apps/macos AgentHub` 保持**无 app bundle 的开发入口**，不作为正式身份、Keychain 或发行验收入口。

`Info.plist` 由 Xcode 根据构建设置展开。Package 明确 `.v6`，项目 `SWIFT_VERSION = 6.0`；工具链基线是 Swift 6.2.1 / Xcode 26.1.1。App 使用既有文件/网络能力，未启用 App Sandbox；正式 hardened runtime 与签名有效性需 RR-15B 实际验收。

## 构建与测试证据

实际主机：arm64，macOS 15.6 (`24G84`)。`swift --version` 为 Apple Swift 6.2.1 (`swiftlang-6.2.1.4.8`)，`xcodebuild -version` 为 Xcode 26.1.1 (`17B100`)；SDK 为 macOS 26.1。这些证据不代表在 macOS 14 实机运行。

从仓库根目录执行的最终验收命令：

```sh
swift build --package-path apps/macos
swift test --package-path apps/macos
xcodebuild -list -project apps/macos/AgentHub.xcodeproj
xcodebuild -project apps/macos/AgentHub.xcodeproj -scheme AgentHubMac -configuration Debug -showBuildSettings CODE_SIGNING_ALLOWED=NO
xcodebuild -project apps/macos/AgentHub.xcodeproj -scheme AgentHubMac -configuration Release -showBuildSettings CODE_SIGNING_ALLOWED=NO
xcodebuild -project apps/macos/AgentHub.xcodeproj -scheme AgentHubMac -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/agent-hub-rr15a-derived-data CODE_SIGNING_ALLOWED=NO build
```

| 检查 | 实际结果 / 日志 |
|---|---|
| SwiftPM build | 退出 0；最终 `Build complete! (9.67s)`；`/tmp/agent-hub-rr15a-swift-build-final.log` |
| SwiftPM test | 退出 0；67 tests，1 skipped，0 failures；`/tmp/agent-hub-rr15a-swift-test-final.log` |
| Xcode list | 退出 0；target `AgentHub`、Debug/Release、共享 `AgentHubMac`；`/tmp/agent-hub-rr15a-xcode-list.log` |
| Debug/Release settings | 均退出 0，身份/版本/系统下限与上表一致；`/tmp/agent-hub-rr15a-xcode-{debug,release}-settings.log` |
| Xcode Debug build | 退出 0，`BUILD SUCCEEDED`；`/tmp/agent-hub-rr15a-xcode-debug-build-retry.log` |
| plist / 工程语法 | `plutil -lint` 对 project.pbxproj 和 Info.plist 均为 OK |
| 工作区保全 | 14 个纯移动文件 SHA-256 一致；共享 Commands 文本一致；本任务路径 `git diff --check` 通过 |

上述 build/test/list/settings 验收命令共执行 **10 次**：Swift build ×2、Swift test ×2、Xcode list ×2、showBuildSettings ×2、Debug build ×2。首次 Xcode build 恰逢其他 worker 提取 Core 的 `GitHubHTTPError`，图规划时尚未包含新文件，返回退出 65；待文件出现后重新构建通过，未修改该 owner 的文件。首轮失败日志保留在 `/tmp/agent-hub-rr15a-xcode-debug-build.log`。最终 SwiftPM build/test 在新文件落地后重跑通过。没有新增第三方 UI 测试库；独立 Xcode target 的实际编译提供公开 library 入口可消费的证据。

Debug 产物为 `/tmp/agent-hub-rr15a-derived-data/Build/Products/Debug/AgentHubDev.app`。读取其 **实际** `Contents/Info.plist` 得到：

```text
CFBundleIdentifier = com.ximing.agenthub.dev
CFBundleDisplayName = Agent Hub Dev
CFBundleShortVersionString = 0.1.0
CFBundleVersion = 1
CFBundleExecutable = AgentHubDev
LSMinimumSystemVersion = 14.0
```

`otool -l Contents/MacOS/AgentHubDev` 的 `LC_BUILD_VERSION` 为 `minos 14.0 / sdk 26.1`。`AgentHubDev.LinkFileList` 包含薄入口以及 `AgentHubAppUI.o`、`AgentHubUI.o`、`AgentHubCore.o`、`AgentHubContract.o`、`FileBackend.o`、`FileBackendC.o`；没有 `AgentHubApp` executable 对象。AppUI 等 package 静态链接进入 Xcode 的 Debug dylib，`otool -L AgentHubDev.debug.dylib` 可见 SwiftUI/AppKit/Foundation/CryptoKit 等系统依赖，没有新增外部运行库。

资源实际位于 `Contents/Resources/AgentHubMac_AgentHubAppUI.bundle/Contents/Resources/{en,zh-Hans}.lproj/AgentHubAppUI.strings`；`plutil -p` 读到 `appTitle = Agent Hub`。Xcode 自动生成的 `resource_bundle_accessor.swift` 优先从 `Bundle.main.resourceURL` 找 bundle，构建日志包含 package resource bundle 的复制步骤。

构建采用 `CODE_SIGNING_ALLOWED=NO`。只读 `codesign -dv --verbose=4` 显示 linker 产生的 `adhoc,linker-signed`、`TeamIdentifier=not set`、`Info.plist=not bound`、`Sealed Resources=none`；此处的 CodeDirectory identifier 为 `AgentHubDev`，不等同于已签名的发行身份。没有 Developer ID、Gatekeeper 或公证通过证据。AppIntents metadata 提示无对应 framework，跳过提取，不影响本次 build。

## 原生 smoke 与未验证项

已先读取 Orca orchestration / orca-cli 技能并使用可用电脑接口。仅通过开发产物路径尝试启动 `com.ximing.agenthub.dev`，进程确实启动：`sample` 报告 identifier 为该开发 ID，版本 `0.1.0 (1)`，调用栈经薄入口进入 `SwiftUI.App.main()` 和 AppKit run loop；报告在 `/tmp/agent-hub-rr15a-native-sample.txt`。

电脑接口返回 `cgWindowNotFound`；进一步由 Orca `computer list-windows` / `get-app-state --no-screenshot` 确认原因是 **`screen_locked`**。未尝试解锁或绕过系统限制；AX 结果保留在 `/tmp/agent-hub-rr15a-native-ax-login.json`。仅启动了开发进程，未登录、未点击业务保存、未写真实 Agent 配置，并已结束本任务启动的进程；未操作已有的其他 AgentHub 实例。没有取得可用界面截图，不能宣称 Finder 启动、菜单操作或 Settings 交互已验证。

待补验：解锁后从 Finder 打开 Debug bundle，检查登录窗口、资源标题、15 个业务命令的存在与禁用态、Cmd-comma Settings；不登录、不保存用户数据。另需 macOS 14 原生交互实测；Release 目前验证了 settings，未做 Release/Archive 真实构建；Developer ID、有效签名、资源封印、公证和升级保身份交给 RR-15B。Keychain、视觉/列表、目录面板公共能力、草稿转场与窗口终止由后续任务验收。

## 后续文件所有权

RR-15A 完成后释放 App 目录给 RR-10/11/12。后续视图变更应落在 `Sources/AgentHubAppUI/**`，命令/根场景在 `AgentHubApplication.swift`；两个 executable 入口保持薄壳。回退结构时应逆向移动当前工作区文件并保留之后的用户变更，不能用 HEAD 覆盖。未提交、未 reset/revert、未批量格式化，未写主台账。
