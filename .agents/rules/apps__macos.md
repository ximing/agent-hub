---
trigger: model_decision
description: "apps/macos。与 apps/macos/AGENTS.md 相同；那份文件已在上下文中时不要再读这一份。"
---

<!-- progressive-disclosure: generated from apps/macos/AGENTS.md -->

# apps/macos

## 这个目录负责什么

- 原生 SwiftUI macOS 应用，包含 SwiftPM 工程（`Package.swift`）和 Xcode 发行工程（`AgentHub.xcodeproj`）。

## 约束

- 遵守三层 target 划分：`Sources/AgentHubUI/` 放与视图解耦的模型、状态机和安装协调器（仅依赖 `AgentHubCore`，在 `Tests/AgentHubUITests` 无实时服务单测）；`Sources/AgentHubAppUI/` 放 SwiftUI 场景、`AgentHubApplication`、`Screens/`、组件与 `Resources/` 本地化。
- `Sources/AgentHubApp/AgentHubApp.swift` 与 `XcodeApp/AgentHubMacApp.swift` 保持为仅调用 `AgentHubApplication.main()` 的薄入口，不要在入口重复写 Scene、Commands 或 Settings（`tools/macos-release/release.py preflight` 会静态校验）。
- 维护双构建一致：`swift run --package-path apps/macos` 用于无 bundle 本地开发，`AgentHub.xcodeproj`（`AgentHubMac` scheme）用于 Debug（`com.ximing.agenthub.dev` / `AgentHubDev.app`）和 Release（`com.ximing.agenthub` / `AgentHub.app`）。增删 target 或资源时两处同步，Release 保持 Manual signing、空 `XcodeApp/Release.entitlements`，不向工程提交 Team ID 或签名身份。
- 从 Finder 启动的应用不能假设存在 shell `PATH`、`CODEX_HOME` 或 `CLAUDE_CONFIG_DIR`；路径解析和目录授权通过 `AgentHubCore` 与显式目录选择（`DirectorySelectionService`）完成。
- 发现、计划校验、下载验签、锁与落盘全部委托给 `AgentHubCore`，不在 App target 另写一套；保持在线最小缓存定位，不建完整本地资产库，保留未保存草稿关闭提示（`DraftCloseLifecycle` / `DraftTransitionCoordinator`）。
