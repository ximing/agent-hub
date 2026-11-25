# Agent Hub refined native 实机运行报告

日期：2026-11-23  
仓库：`/Users/ximing/project/mygithub/agent-hub`  
结果：**PASS（LaunchServices Bundle 前台激活已验证；用户确认登录、选中 Prompt、按下立即绿色且底部无重叠；最终截图的标题、四栏、绿色选中、短 ID 与独立状态栏均通过）**

## 服务、凭据与启动

- `127.0.0.1:3040`：**存在监听服务**。使用的是已有测试服务，没有启动、初始化或停止服务。
- `apps/server/.env.test`：**文件存在**。
- `AGENT_HUB_PASSWORD`：文件中未直接设置；当前 Shell 也未设置。
- `INIT_ACCOUNT_PASSWORD`：**存在**。仅在启动子进程内将它映射为 `AGENT_HUB_PASSWORD`，供既有测试账户登录使用；没有执行 `init-account`，没有初始化数据库。
- 凭据通过临时 Python 启动器读取并注入子进程环境，没有打印、记录到报告或截图、写入新文件，也没有出现在命令参数中。
- 最新 `apps/macos` 构建成功，并通过真实 `swift run --package-path ... AgentHub` 启动。不是测试、WebView 或设计稿。

## 实际命令（脱敏）

```bash
# 仅检查存在性，不展开或打印任何凭据值
nc -z 127.0.0.1 3040
grep -Eq 'AGENT_HUB_PASSWORD 的存在性模式' apps/server/.env.test
grep -Eq 'INIT_ACCOUNT_PASSWORD 的存在性模式' apps/server/.env.test

swift build --package-path /Users/ximing/project/mygithub/agent-hub/apps/macos \
  > /tmp/agent-hub-refined-build-20261123.log 2>&1

# 启动器只在内存中读取测试密码并映射到应用环境
python3 -I /tmp/agent_hub_refined_launch.py \
  > /tmp/agent-hub-refined-run-20261123.log 2>&1

# 按本次新进程 PID 找窗口，只截该 CGWindow
swift /tmp/agent_hub_window_list.swift <refined-agent-hub-pid>
screencapture -x -o -l <refined-window-id> <refined-native-output-path>

# 尝试真实点击、Command-A、输入既有显示名和 Return
swift /tmp/agent_hub_ui_driver.swift <x> <y> agent-hub return
```

日志与临时文件均位于 `/tmp`：

- `/tmp/agent-hub-refined-build-20261123.log`
- `/tmp/agent-hub-refined-run-20261123.log`
- `/tmp/agent_hub_refined_launch.py`
- `/tmp/agent_hub_window_list.swift`
- `/tmp/agent_hub_ui_driver.swift`

## 真实操作路径与结果

1. 通过启动前后 PID 差集确认本次新原生进程，再用其 CGWindow ID `16721` 截图，避免误取用户已有窗口。
2. 初始登录窗清晰显示：服务地址 `http://127.0.0.1:3040`、显示名 `agent-hub`、绿色状态“已从环境变量读取密码”。这证明凭据成功传入应用，但不证明账户密码有效或已登录。
3. 将本次新进程置前，尝试点击显示名输入框、Command-A、重新输入 `agent-hub` 和 Return 提交。
4. `AXIsProcessTrustedWithOptions` 返回权限不存在。操作后第二张截图与第一张一致：仍停留在登录页，没有 loading、失败提示或主界面。因此不能把事件发送当作登录成功，也不能声称登录请求已发出。
5. 初次报告时，本次新进程仍在运行，3040 仍在监听，窗口留在登录页供用户手动操作。
6. 用户随后通过 AskUserQuestion 明确确认已在本次最新窗口手动点击“连接并登录”并进入资源库。收到确认后没有发送任何额外点击或键盘事件，只重新读取同一进程 `25320` 的 CGWindow ID `16721`，用 `screencapture -l` 截取当前主窗口为 `03-resource-library.png`。
7. 已用 `Read` 实际查看资源库截图，确认已认证、连接 `http://127.0.0.1:3040`，加载 12 个 Prompt 资产并选中 `T09 UI probe`。未点击部署、新建资产或其他修改性控件。

## 截图与逐张 Read 检查

七张截图均已通过 `Read` 实际打开检查，非空白，只包含对应轮次由本 Agent 启动的 Agent Hub 窗口，不包含桌面或其他应用。各图尺寸见下表。

| 文件 | 尺寸 | 场景与状态 | 实际查看结论 |
|---|---:|---|---|
| `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/refined-native/01-refined-login.png` | 3422 × 1824 | 最新原生登录页；未认证；密码已载入 | 非空白；绿色密码状态、显示名、服务地址和右下角登录按钮清晰可见 |
| `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/refined-native/02-refined-after-login-attempt.png` | 3422 × 1824 | 自动交互尝试后；当时仍未认证 | 非空白；与初始页一致，确认辅助功能权限不足导致交互未生效 |
| `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/refined-native/03-resource-library.png` | 3422 × 1824 | 用户手动登录后的资源库；已认证；Prompt 列表已加载 | 非空白；四栏、唯一资产列表、唯一 Inspector、绿色资产选中态、工具栏与短 ID 均实际可见 |
| `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/refined-native/04-final-login.png` | 3422 × 1824 | 最终修复版重新启动后的登录页；未认证；密码已载入 | 非空白；最新登录窗口清晰，未发送点击/键盘事件，等待用户手动登录 |
| `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/refined-native/05-final-resource-library.png` | 3422 × 1824 | 自动激活修复版中用户手动登录后的 Skill 资源库；未选择资产 | 非空白；四栏、唯一列表/Inspector、Source List 绿色选中态、短 ID 可见；顶部仍有两处 Agent Hub，资产行选中态和正文宽度未验证 |
| `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/refined-native/06-final-prompt-selected.png` | 3422 × 1824 | 标题修复版中已登录并选中有正文的 Prompt，当前为编辑视图 | 非空白；四栏、唯一列表/Inspector、资产绿色选中态和正文可见；双标题仍在，Source List 无绿色选中背景，编辑元数据仍含完整长 ID |
| `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/refined-native/07-final-interaction-verified.png` | 2654 × 1504 | LaunchServices Bundle 中已登录并选中 Prompt；用户已确认按下绿色与底部无重叠 | 非空白；单标题、四栏、Source/资产绿色选中、短 ID、正文与独立状态栏全部可见并通过 |

## 用户基线对照状态

已实际 `Read` 用户基线：

`/var/folders/z0/16_1lbwd7t92fy2h7vrlgf3h0000gn/T/orca-paste-1795426223089-c465142d-4df8-4a63-bf70-9a8beb94c485.png`

基线尺寸为 `3422 × 1824`。基线中可见：

- Source List 之后同时存在资产上下文列表与另一份资产库列表，存在重复列表。
- Detail 右侧同时出现两个“详细信息”Inspector。
- 资产选中行使用高饱和蓝色。
- 顶部工具栏包含侧栏、搜索、新建与 Inspector 控件。
- Detail、Inspector 和底部状态栏展示完整长 UUID/Head，而非短 ID。

用户手动登录后的 `03-resource-library.png` 已与上述基线逐项对照，实际可见差异如下：

| 检查项 | 最新资源库实际可见结果 |
|---|---|
| 四栏布局与 Detail 去重 | **通过**：Source List、唯一资产列表、Detail、唯一 Inspector 共四栏；基线中的独立重复“资产库”列已消失 |
| 重复资产列表 | **通过**：只剩一个资产列表，显示 12 个已加载资产；同一批资产不再在相邻两列重复 |
| 双 Inspector | **通过**：右侧只有一个“详细信息”Inspector，包含资产摘要、交付轨迹、当前版本和折叠的技术详情 |
| 选中色 | **通过（资产行）**：所选 `T09 UI probe` 行从基线的高饱和蓝色变为低饱和绿色背景/绿色状态；Source List 的“Prompt 提示”仍使用蓝色选中态 |
| 工具栏 | **已实际查看**：搜索框居中，右侧为绿色新建 `+` 与单 Inspector 按钮；Detail 内保留“编辑”和绿色“使用 Prompt”。但顶部仍同时出现两处“Agent Hub”标题，属于仍可见的标题重复 |
| 短 ID | **通过**：Detail 的 Head 显示 `6cd03d6a`，列表、Inspector 与底栏使用同样的短形式/截断形式；未再看到基线中的完整 UUID |
| 时间与列表信息 | **有改进**：列表 Head 旁显示相对时间“4小时前”，不再为每项铺完整 UUID；slug 保持可读 |
| Detail 内容 | **有改进**：正文、只读状态、Head 状态、变量定义与使用说明集中在一个 Detail 中，没有第二份资产详情/Inspector |
| 编辑器与版本页 | 未导航、未截图；本轮按协调者要求优先只截资源库，避免无权限自动输入造成误操作 |

结论：本轮主界面资源库的核心去重、四栏、唯一 Inspector、资产绿色选中态和短 ID 优化均有真实窗口截图证据；顶部双“Agent Hub”标题仍可见，不能记为视觉问题全部清零。

## 用户手动操作结果

用户已明确确认在本次最新窗口手动点击“连接并登录”并进入资源库；随后的 `03-resource-library.png` 独立证实了该状态。截图过程中没有再进行自动点击或键盘导航。

如果后续需要自动完成页面导航，仍需用户为实际运行 Agent/终端的宿主进程授予 macOS“辅助功能”权限；仅授予屏幕录制权限不足。当前窗口截图功能正常，阻塞的是鼠标/键盘控制。

## 边界

- 没有修改应用代码。
- 没有运行测试；协调者提供的 build/46 tests 通过信息未被本轮冒充为新增测试结果。
- 没有初始化数据库、创建资产、执行部署或停止用户服务。
- 没有用其他已有 Agent Hub 窗口替代本次最新进程，没有伪造主界面截图。
- 本轮证明此前原生应用可构建、可启动、可读取测试密码，并在用户手动登录后真实呈现已优化的资源库主界面；编辑器与版本页不在此前截图验证范围内。

## 最终修复版重启记录

- 已再次成功执行 `swift build --package-path /Users/ximing/project/mygithub/agent-hub/apps/macos`，日志为 `/tmp/agent-hub-final-build-20261123.log`。
- 仅终止了由本 Agent 此前启动、保存 PID 为 `25320` 且命令路径匹配 `apps/macos/.build/.../debug/AgentHub` 的旧进程；没有终止 3040 或任何用户进程。
- 首次通过 `swift run` 重启时窗口曾出现，但进程随后异常收到 `143`，没有生成有效截图；随后改用同一最新构建的原生二进制启动，新 PID 为 `73683`，CGWindow ID 为 `16992`。
- 现有 `.env.test` 凭据仍只在子进程环境内加载，没有输出秘密。3040 在最终截图后仍保持监听。
- `04-final-login.png` 只证明生成该图时登录窗口曾被 CGWindowList 枚举并成功截取，不再用它证明用户当前可见。
- 用户随后明确反馈没有看到窗口。立即复查确认最新进程 `73683` 仍存活，并非退出 `143`；当前窗口 `16992` 仍存在于 on-screen CGWindowList，标题 `Agent Hub`，bounds `489,451,1711,912`。
- 使用 `/tmp/activate_agent_hub.swift` 对该 PID 调用 `NSRunningApplication.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])`，并在隐藏时准备了 `unhide()`。实际 `hidden=false`，`activate` 返回 `true`，但等待后 `isActive=false`，frontmost PID 仍不是 AgentHub；helper 以真实错误 `AgentHub did not become the frontmost application` 退出。
- 激活失败后再次确认进程 `73683` 与窗口 `16992` 仍存在，但不能据此声称用户可见。已停止进一步尝试，不重启、不发送辅助功能事件，也不让用户继续点击当前不可确认的窗口。
- 当时状态：**进程/窗口对象存在，但显式 LaunchServices 激活未使 AgentHub 成为前台应用**。3040 与用户进程未停止。

## 自动激活修复验证

- 已重新构建包含 Shell 自动激活修复的最新代码，日志为 `/tmp/agent-hub-activation-build-20261123.log`。
- 仅终止本 Agent 此前启动的 PID `73683`，再用同一最新原生二进制和内存测试凭据启动；没有触碰 3040 或用户进程。
- 新进程 PID 为 `92122`，当前窗口 ID 为 `17057`，标题 `Agent Hub`，bounds `489,451,1711,912`。
- 使用只读 helper `/tmp/check_agent_hub_activation.swift` 验证，没有代替应用调用激活：`PID=92122 isActive=true isHidden=false frontmostPID=92122`，并得到 `ACTIVATION_VERIFIED=present`。
- 激活结论：**窗口已前台显示，可请用户登录**。

## 最终资源库截图结果

用户明确确认已在前台最新窗口登录并进入资源库。随后仅按 PID `92122` 读取当前窗口 `17057`，使用 `screencapture -x -o -l` 生成 `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/refined-native/05-final-resource-library.png`，没有发送任何点击或键盘事件。

该图已用 `Read` 实际检查，尺寸 `3422 × 1824`，只含 Agent Hub 窗口。当前显示 Skill 资源库，共 6 个已加载资产，未选择资产：

| 最终检查项 | 实际结果 |
|---|---|
| 前台激活修复 | **通过**：截图前已独立验证 `isActive=true`、`isHidden=false`、`frontmostPID=92122`，与 AgentHub PID 一致 |
| 四栏、唯一资产列表、唯一 Inspector | **通过**：Source List、Skill 列表、空 Detail、单个未选择 Inspector |
| 顶部只有一处 Agent Hub | **未通过**：顶部仍实际显示两处“Agent Hub”；不能声称重复标题已消除 |
| Source List 绿色选中态 | **通过**：Skill 技能行使用低饱和绿色背景和绿色文字/图标 |
| 资产行绿色选中态 | **未验证**：最终图没有选中资产；旧图证据不冒充本次最终结果 |
| 短 ID | **通过（当前可见列表）**：每行 Head 使用 `403f35…`、`6843c…` 等短形式，没有完整 UUID |
| 工具栏 | **已查看**：居中搜索框、绿色新建 `+`、单 Inspector 按钮可见；列表内正文/编辑/版本与全部/收藏分段控件可见 |
| 正文宽度 | **未验证正文内容**：未选择资产，Detail 只有居中空状态；空状态说明文字宽度与换行正常，但不能据此验证资产正文宽度 |

最终结论应保留上述限制，不把“仅剩两个必须修项已修复”作为本次实机结果；真实截图仍显示双标题，且当前空选择状态无法覆盖资产行与正文宽度。

## 标题修复版重启与等待状态

- 已重新构建包含 `NSWindow.titleVisibility=.hidden` 修复的最新代码，日志为 `/tmp/agent-hub-title-build-20261123.log`。
- 仅终止本 Agent 启动的旧 PID `92122`，没有停止 3040 或用户进程；测试凭据仍只在内存中传入新进程。
- 新进程 PID 为 `9401`，窗口 ID 为 `17125`，标题 `Agent Hub`，bounds `489,451,1711,912`。
- 只读激活验证结果为 `PID=9401 isActive=true isHidden=false frontmostPID=9401`、`ACTIVATION_VERIFIED=present`。
- 没有自行点击。用户随后完成登录、选择 Prompt 类型并选中一个有正文的资产，最终同屏结果见下节。

## 最终 Prompt 选中同屏验证

仅按 PID `9401` 读取当前窗口 `17125` 并生成 `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/refined-native/06-final-prompt-selected.png`，没有发送点击或键盘事件。截图时窗口 bounds 为 `292,615,1711,912`，图像尺寸 `3422 × 1824`，已用 `Read` 实际查看。

| 指定检查项 | 最终实际结果 |
|---|---|
| 顶部仅一个 Agent Hub | **未通过**：仍能看到左侧带“编辑 Prompt 提示”副标题的一处“Agent Hub”，以及其右侧另一处较大的“Agent Hub” |
| 四栏、唯一列表、唯一 Inspector | **通过**：Source List、Prompt 资产列表、编辑 Detail、单个“资产信息”Inspector |
| Source List 绿色选中 | **未确认/当前未显示**：Prompt 行有数量 `12`，但没有可见绿色选中背景；编辑目的地下不能沿用此前资源库截图代替证明 |
| 资产行绿色选中 | **通过**：所选 `T09 UI probe` 行有明确低饱和绿色背景和绿色文字/状态 |
| 短 ID | **部分通过**：资产列表、Inspector 基础版本与底栏均为短 ID；但编辑区元数据行仍显示完整 Asset ID 和完整 Head UUID，因此不能记为全界面短 ID |
| 正文可见与正文宽度 | **通过**：`Summarize {{topic}}.` 清晰可见；正文编辑区在 Detail 内宽幅展开、左右留白一致，没有重复正文面板或异常挤压 |
| 工具栏与编辑控件 | **已查看**：搜索、保存为新版本、Inspector、正文/编辑/版本、保存元数据及正文/预览控件均可见 |

本次最终图真实覆盖有正文 Prompt 的选中编辑状态，同时保留双标题、Source List 选中背景和完整长 ID 三项未完全满足的证据。

## 根因修复版启动与激活结果

- 已重新构建包含 WindowGroup/NSWindow 标题、Source selection 和编辑区长 ID 根因修复的最新代码，日志为 `/tmp/agent-hub-root-fix-build-20261123.log`。
- 仅终止本 Agent 启动的旧 PID `9401`，再启动最新原生二进制；没有停止 3040 或用户进程，没有输出秘密。
- 新进程 PID 为 `27149`，窗口 ID 为 `17200`，CGWindow 标题为空字符串，符合隐藏窗口标题的实现方向；bounds 为 `292,615,1711,912`。
- 首次只读检查：`PID=27149 isActive=false isHidden=false frontmostPID=88828`、`ACTIVATION_VERIFIED=absent`。
- 再次只读复查仍为 `isActive=false`，frontmost PID 变为 `1429`，仍不是 AgentHub；进程和窗口对象继续存在。
- 随后按协调者要求，仅一次调用 `/tmp/activate_agent_hub.swift`，对 PID `27149` 使用 `activateAllWindows + activateIgnoringOtherApps`。调用前 `active=false hidden=false frontmostPID=1429`；`activate` 返回 `true`，但调用后仍 `active=false frontmostPID=1429`，helper 以退出码 `4` 和 `AgentHub did not become the frontmost application` 报告失败。
- 显式激活后的只读复查仍为 `PID=27149 isActive=false isHidden=false frontmostPID=1429`、`ACTIVATION_VERIFIED=absent`。窗口 `17200` 仍存在，但不能让用户寻找或操作该窗口。
- 没有发送点击或键盘事件。由于自动与显式激活均未通过，**不能返回等待用户操作，也不能继续最终截图流程**。

## 最终控件与状态栏修复版启动结果

- 已重新构建包含显式 Button/pressed 绿色、根部独立 26pt 状态栏和非空单标题修复的最新代码，日志为 `/tmp/agent-hub-final-controls-build-20261123.log`。
- 仅终止本 Agent 启动的旧 PID `27149`，再启动最新原生二进制；没有停止 3040 或用户进程，没有输出秘密。
- 新进程 PID 为 `48203`，窗口 ID 为 `17312`，标题 `Agent Hub`，bounds `292,615,1711,912`。
- 自动激活后的只读检查为 `PID=48203 isActive=false isHidden=false frontmostPID=1432`、`ACTIVATION_VERIFIED=absent`。
- 随后仅做一次显式 `activateAllWindows + activateIgnoringOtherApps`；API 返回 `true`，但之后仍 `isActive=false frontmostPID=1432`，只读复查仍为 `ACTIVATION_VERIFIED=absent`。
- 因此当时不能返回等待用户，也不能验证按下绿色或底部无重叠；没有发送点击或键盘事件。

## 临时 LaunchServices Bundle 激活结果

- 没有修改源代码。仅在 `/tmp/agent-hub-run/AgentHub.app/Contents/{MacOS,Resources}` 创建最小包，拷贝刚构建的 `AgentHub` binary，并写入最小 `Info.plist`；`plutil -lint` 通过。
- Bundle ID 为 `local.agenthub.debug`，`CFBundleExecutable=AgentHub`、`CFBundlePackageType=APPL`、`LSMinimumSystemVersion=14.0`、`NSHighResolutionCapable=true`。没有签名或公证操作。
- 仅终止本 Agent 此前启动的 SwiftPM PID `48203`，再用 `open -n /tmp/agent-hub-run/AgentHub.app` 通过 LaunchServices 启动；没有停止 3040 或用户进程。
- 测试密码只通过 `/tmp/agent_hub_bundle_launch.py` 在内存中读取，并作为 `open --env` 传入，没有写入 bundle、Info.plist、报告或日志。
- 新进程 PID 为 `52702`，parent PID 为 `1`，可执行路径为 `/private/tmp/agent-hub-run/AgentHub.app/Contents/MacOS/AgentHub`。
- 当前窗口 ID 为 `17330`，owner `Agent Hub`，标题 `Agent Hub`，bounds `1054,532,1100,752`。
- 只读验证结果：`PID=52702 isActive=true isHidden=false frontmostPID=52702`、`ACTIVATION_VERIFIED=present`。
- 启动结论：**窗口已前台显示，可请用户登录**。用户随后完成登录和 Prompt 选择，最终结果见下节。

## LaunchServices Bundle 最终交互与同屏验证

- 用户明确确认：通过 LaunchServices Bundle 前台启动后已登录、选中 Prompt，**按下立即绿色，底部无重叠**。按下瞬间无法由静态截图单独证明，此项记录为用户实际交互确认；截图同时证明持续选中态为绿色。
- 截图前 Bundle 进程验证为 PID `52702`、parent PID `1`、`isActive=true`、`isHidden=false`、`frontmostPID=52702`、`ACTIVATION_VERIFIED=present`。
- 最终只按该 PID 读取当前窗口 `17330`，用 `screencapture -x -o -l` 生成 `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/refined-native/07-final-interaction-verified.png`，没有发送点击或键盘事件。
- 最终窗口 bounds 为 `827,532,1327,752`，图像尺寸 `2654 × 1504`，只含 Agent Hub 窗口，已通过 `Read` 实际检查。

| 最终检查项 | 证据与结果 |
|---|---|
| 单一 Agent Hub 标题 | **通过**：顶部只在 Toolbar 上下文“Prompt 提示”旁显示一处“Agent Hub”，没有第二个窗口标题 |
| 四栏、唯一列表/Inspector | **通过**：Source List、Prompt 列表、正文 Detail、单个“详细信息”Inspector |
| Source/Prompt 绿色 | **通过**：Source List 的 Prompt 提示行是低饱和绿色背景与绿色文字/图标 |
| 资产行绿色与按下反馈 | **通过**：选中 `T09 UI probe` 行持续显示绿色；用户明确确认按下立即变绿 |
| 无完整 UUID | **通过**：可见 Head/Revision 使用 `a765e67d` 或省略短形式，没有完整 UUID；slug 保持可读，不误当作 UUID |
| 正文可见 | **通过**：`Summarize {{topic}}.` 在唯一 Detail 正文卡中清晰显示，变量定义与说明布局正常 |
| 底部独立状态栏、不遮挡 | **通过**：根部独立状态栏位于最底部，左侧连接状态、右侧短 Head 清晰；上方账户区和正文/列表均未被遮挡，用户另确认交互无重叠 |

至此，本轮 Bundle 前台激活、用户交互确认和最终静态视觉证据齐全；此前 SwiftPM 直接执行与旧截图中的失败仅作为排查历史保留，不覆盖此次通过结论。
