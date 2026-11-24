# macOS 系统集成成熟方案盘点

时点说明：这是 2026-11-23 的盘点快照。下文行号和「未实施」对应当时的树。服务端与 RR 交付已落地，见 [交付汇总](../implementation/macos-reuse-result.md)。Sparkle（RR-16）与 Helper/通知（RR-17）仍未做。

核查日期：2026-11-23。范围：凭据与会话恢复、App 自身更新、登录启动与后台 Helper、通知，以及现有网络和本地部署基础。只做源码与官方资料调研，未安装依赖、运行集成 POC、修改应用代码或访问真实凭据。

## 结论

当前最值得补齐的是 **Keychain 会话恢复**：优先用 Apple Security 的 Keychain Services，加一层面向 PAT 的小接口；将 KeychainAccess 保留为候选。**系统通知、登录项注册直接复用 Apple 框架**，不另外寻找通用封装。**应用自动更新优先 Sparkle 2**，但应排在签名 `.app`、分发链路就绪之后。

这些方案解决的是系统能力，账户归属、PAT 生命周期、部署互斥、冲突处理和恢复仍由本项目负责。现有 URLSession、Swift actor、DeploymentCore 与 FileBackend 已经构成可复用底座，没有证据支持为引库而替换网络或部署架构。

## 1. 现状与代码证据

以下行号对应本次读取的工作区版本；源码仍可能随开发变化。

| 能力 | 当前实现与证据 | 缺口和应保留的边界 |
|---|---|---|
| 构建与平台 | `apps/macos/Package.swift:1–14`：tools version 6.0、macOS 14、仅依赖本地 AgentHubCore，产物为 SwiftPM executable | 不能将 `swift run` 等同完整签名 `.app`；第三方包的 tools version 不代表 Swift 6 language mode/严格并发已验证 |
| 登录与 PAT | `apps/macos/Sources/AgentHubUI/Models.swift:26–87`：密码作为参数传入；短期登录 token 换 PAT，再用 PAT 请求 `/me`；PAT 仅存在客户端内存 | 无启动恢复、注销/清理、凭据替换事务；签发时 `deviceId: nil`（第 72 行），本机与设备归属不能凭假设绑定 |
| 凭据持久化 | `swift/AgentHubCore/Sources/AgentHubCore/HubAPIClient.swift:69–79` 明确客户端不写 Keychain；`Screens/SettingsView.swift:196–204` 显示尚未接入 | 存储接口不能自行补全 PAT 列表、吊销和设备管理 API |
| 地址隔离 | `apps/macos/Sources/AgentHubApp/AgentHubApp.swift:6–20`：连接地址进程内固定；密码来自环境变量；`Screens/SettingsView.swift:95–119`：新地址重启生效 | 恢复凭据必须按规范化服务地址与账户隔离，不能把旧服务 PAT 自动带到新服务 |
| 网络 | `apps/macos/Sources/AgentHubUI/HubAPI.swift:60–69` 使用 `HubAPIClient.ephemeralSession()`；`swift/AgentHubCore/Sources/AgentHubCore/HubAPIClient.swift:85–96` 禁磁盘 URLCache/Cookie；`HTTPTransport.swift:3–27` 已有可注入传输边界 | 保留 URLSession 与现有测试接缝；暂无引入第三方 HTTP 客户端的必要 |
| 通知 | `apps/macos/Sources/AgentHubApp/Screens/SettingsView.swift:85–89` 明示不发送系统通知 | 需接部署/编译真实事件、权限、去重和点击后导航；显示通知不等于任务后台执行 |
| 后台与登录项 | `Screens/SettingsView.swift:260–268` 明示未接入 SMAppService；App 入口仅有 WindowGroup、Settings、Commands（`AgentHubApp.swift:66–80`） | 需新 Helper 产物及其 bundle 布局、系统授权状态、凭据策略和跨进程调度 |
| 部署本地状态 | `swift/AgentHubCore/Sources/AgentHubCore/LocalStateStore.swift:110–113`：actor 管理记录，仅进程内串行；`DeploymentCore.swift:44–52`：部署另取 DeploymentLock | 不能因新增 Helper 就让两个进程各写一套状态；继续共用部署锁、日志和 FileBackend 原语 |
| 应用更新与分发 | `docs/running.md:3`、`:54` 明确没有签名、公证、DMG；`docs/architecture.md:68–70` 是 Developer ID 分发及可选 Helper 的设计 | 尚无 App updater；`apps/macos/Sources/AgentHubApp/HubComponents.swift:120` 的 `HubSparkle: Shape` 仅为绘图，与 Sparkle 更新框架无关 |
| 快捷键 | `AgentHubApp.swift:84–190` 已用 Commands 与 keyboardShortcut 实现应用内操作 | 保留系统方案。未发现跨应用全局快捷键需求，本轮不为此增加库 |

## 2. 候选对比与维护证据

“可用于 Swift 6 工具链”和“已通过 Swift 6 language mode / 严格并发集成”不同。本轮只核查上游资料，后者均未实测。Apple 系统框架随 SDK/系统提供，无 SPM 依赖；使用对应 SDK 条款，不将其标为 MIT 开源库。

| 方案 | 可复用能力 | 平台、接入和维护证据 | 限制与本项目判断 |
|---|---|---|---|
| Apple Security / Keychain Services | PAT 的增、读、改、删与系统访问控制 | `SecItemAdd` 自 macOS 10.6 可用，覆盖项目 macOS 14；SDK 直接导入。见 [Keychain Services](https://developer.apple.com/documentation/security/keychain-services)、[SecItemAdd](https://developer.apple.com/documentation/security/secitemadd(_:_:)) | **推荐薄封装**。存储本身成熟；仍需定义 endpoint/account/device 命名、OSStatus 映射、恢复与退出流程，不自写加密存储 |
| KeychainAccess | Swift 语义包装 Keychain、access group 等 | 官方 GitHub API 本次返回 latest release 为 [v4.2.2](https://github.com/kishikawakatsumi/KeychainAccess/releases/tag/v4.2.2)，发布 2021-03-01；master [e0c7eeb](https://github.com/kishikawakatsumi/KeychainAccess/commit/e0c7eebc5a4465a3c4680764f26b7a61f567cdaf) 提交于 2023-11-12。该 tag 的 [Swift 5.3 manifest](https://github.com/kishikawakatsumi/KeychainAccess/blob/v4.2.2/Package%40swift-5.3.swift) 声明 macOS 10.10、SPM 源码包；[许可证声明 MIT](https://github.com/kishikawakatsumi/KeychainAccess/blob/v4.2.2/LICENSE) | **候选，暂不首选**。发布节奏较慢，不直接据此断言已弃用；Swift 6 严格并发支持未核实。当前只需 PAT 小接口，引库收益有限；若后续访问控制需求扩大可重评 |
| Sparkle 2 | 检查、下载、校验与安装 App 自身更新，已有更新 UI | latest stable [2.10.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1)，发布 2026-10-25，commit `ab7d712`；该版 [manifest](https://github.com/sparkle-project/Sparkle/blob/2.10.1/Package.swift) tools 5.5、macOS 12、SPM binaryTarget。官方 [SwiftUI 程序化接入](https://sparkle-project.org/documentation/programmatic-setup/) 可供后续验证 | **分发阶段推荐采用**。2.x 分支已指向 2.11.0-beta.1，不能直接把分支 HEAD 当稳定版。二进制导入到本项目 Swift 6 工具链、App bundle 复制与签名尚未验证 |
| Apple SMAppService | 注册、注销 bundle 内 LoginItem/LaunchAgent/LaunchDaemon，读取授权状态 | [官方 API](https://developer.apple.com/documentation/servicemanagement/smappservice) 自 macOS 13 提供；覆盖项目基线；系统 SDK | **直接采用，业务层薄封装**。只开机启动主程序可评估 mainApp；独立后台执行需专门 Helper。它不提供业务任务队列、30–60 秒轮询、同步恢复或文件冲突处理 |
| Apple UserNotifications | 通知权限、调度、响应点击、读取系统设置 | [UNUserNotificationCenter](https://developer.apple.com/documentation/usernotifications/unusernotificationcenter) 自 macOS 10.14；[授权文档](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications) 要求按用户上下文申请并重新检查授权 | **直接采用，保留事件适配层**。当前只需本地事件通知，不要求额外 APNs 服务；不能保证通知展示时刻，业务正确性不能依赖展示成功 |

许可证这里只记录上游声明。Sparkle [2.10.1 LICENSE](https://github.com/sparkle-project/Sparkle/blob/2.10.1/LICENSE) 包含主体许可及多个外部组件条款，交付时应整理对应 notices，不能只把全部二进制简单记为一份 MIT 许可。

## 3. 推荐接入边界

### 3.1 Keychain：薄封装系统 API，保留业务会话状态机

建议后续新增可注入的 `CredentialStore`，只暴露读取、保存、移除本机 PAT 等有限操作。存储键包含明确的服务地址与账户身份；设备归属应来自实际响应及业务注册流程。会话启动先读取凭据并调用 `/me` 校验，通过后才进入 ready，不以“Keychain 里有字符串”判定已登录。

新 PAT 签发、验证、保存失败时需要明确回退，避免静默丢失旧凭据。401/吊销后清理失效凭据与 UI 会话；离线失败需与失效区分。注销的本地清理和服务端吊销是两种结果，应各自报告。是否支持 GUI/CLI/Helper 共享 Keychain，需要在同开发者签名、access group/ACL 与沙盒方案确定后验证，不能由包的 `accessGroup` 参数推断已经可用。

### 3.2 Sparkle：只负责 Agent Hub App 更新

Agent 配置、Skill、Rule 等资产的变更继续走既有 DeploymentCore。Sparkle 对 App 的安装校验不能替代业务部署状态、目标文件身份和恢复机制。

后续应先形成稳定 bundle identifier、版本号、`.app` 打包、Developer ID 签名和公证链路，再接 Sparkle 的 updater、appcast 与菜单入口。[官方接入文档](https://sparkle-project.org/documentation/) 要求正确嵌入 framework，特别提醒自定义打包保留权限和符号链接，并涉及 Hardened Runtime 的库验证。更新 archive 的 Sparkle EdDSA 签名与 Apple Developer ID 签名、公证是不同环节。

首版架构倾向站外 Developer ID 分发（`docs/architecture.md:68`）。如果以后改沙盒，Sparkle 2 的 [沙盒集成](https://sparkle-project.org/documentation/sandboxing/) 还需 XPC 服务与 entitlements，不能把“支持 App Sandbox”理解为自动满足 Mac App Store 分发要求。Apple 的 [公证流程](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) 仍需独立完成。

### 3.3 Helper 和通知：系统负责生命周期，项目负责一致性

SMAppService 适合替代手动向 `~/Library/LaunchAgents` 写文件和自行管理登录启动；设置显示真实系统注册/授权状态，而不只保存一个布尔开关。后台业务使用现有 Swift core 和同一跨进程部署锁，处理退出、升级、崩溃与重复启动。LocalStateStore 的 actor 不能承担跨进程互斥。

UserNotifications 前增加轻量事件到通知的适配层，按业务事件 ID 去重，正文只放概括和任务 ID；点击后导航到活动/恢复页面。用户关闭系统通知时，活动页仍完整显示结果。通知权限不是文件访问授权，Helper 注册也不授予任意目录访问能力。

## 4. 后续迁移顺序、估算与验收门槛

下面是单名熟悉 Swift/macOS 开发者的人日估算，含实现和对应验证，不是本轮已完成工作。证书获取、签名账户开通与跨机器环境等待另计；多个阶段共享基础，数字不可直接相加当承诺。

| 顺序 | 决策与涉及范围 | 估算 | 后续应通过的验收 |
|---|---|---|---|
| P1 | Security 薄封装；修改 SessionModel、应用启动、账户设置；补最小退出/恢复流程 | 2–4 人日；若连同设备绑定、PAT 列表和服务端吊销闭环则约 4–7 人日 | 重启恢复；endpoint/account 隔离；PAT 吊销/过期、离线、钥匙串锁定/拒绝访问、写入失败；注销结果准确；诊断不含 token |
| P2 | `.app` bundle、版本号、签名公证与分发自动化 | 2–4 人日，外部等待另计 | Finder 启动；嵌套代码签名校验；Gatekeeper/公证票据；升级后身份、Keychain 可访问性保持；未取得证书不得宣称通过 |
| P3 | Sparkle 2.10.1 稳定版隔离 POC，然后 updater/appcast/菜单接入 | 基础就绪后 1–3 人日 | 旧版升新版；中断下载；错误 archive 签名；离线；版本条件；安装位置；升级前未保存草稿与运行任务处理；至少在 macOS 14 和当前开发系统验证 |
| P4 | UserNotifications；设置、业务事件与导航适配 | 1–2 人日，前提是存在可靠事件来源 | 授权/拒绝/后续关闭；前台/后台；重复事件去重；点击定位活动；任务失败与通知展示失败分开；敏感正文不出通知 |
| P5 | SMAppService 独立 Helper 和后台轮询，继续共用部署核心 | 4–7 人日，依赖 bundle、凭据与事件基础 | 注册/等待批准/禁用/卸载；注销登录、重启、升级；GUI/CLI/Helper 并发锁冲突；崩溃后的 journal 恢复；关闭后台后不继续执行新任务 |

直接采用：UserNotifications、SMAppService、后续分发阶段的 Sparkle。保留薄封装：Keychain 与业务事件、注册状态适配。继续自研：PAT 生命周期与设备归属、部署协调和恢复。暂缓：KeychainAccess、全局快捷键库、第三方 HTTP 库，以及没有后台真实执行闭环时的“自动部署”开关。

## 5. 证据强度与未验证项

- 本轮读取当前源码、Apple 官方文档、上游 tag manifest/许可证和 GitHub 公共 API；没有下载库构建或运行应用，所以兼容性结论仅为“资料可行”。
- Context7 一次 resolve 请求返回 `fetch failed`，未继续消耗重试，资料回退到 Apple 与上游仓库。
- 上游维护时间来自本次 [KeychainAccess latest release API](https://api.github.com/repos/kishikawakatsumi/KeychainAccess/releases/latest)、[master commit API](https://api.github.com/repos/kishikawakatsumi/KeychainAccess/commits/master)、[Sparkle latest release API](https://api.github.com/repos/sparkle-project/Sparkle/releases/latest)。记录 tag/commit 以区分稳定版与分支快照，不代表已为项目锁定依赖。
- 第三方 Swift 6 并发兼容、签名后的 GUI/CLI/Helper 凭据共享、Sparkle binaryTarget 在实际 Swift 6.2.1/Xcode 组合中的集成、沙盒后目标目录访问，均需后续独立 POC。
