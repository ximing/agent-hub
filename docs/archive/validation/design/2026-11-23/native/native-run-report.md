# Agent Hub 原生 macOS 实机运行报告

日期：2026-11-23  
仓库：`/Users/ximing/project/mygithub/agent-hub`  
结果：**BLOCKED（真实原生登录窗口已启动并截图；登录与登录后页面未执行）**

## 启动方式与前置检查

- 已按 `run` skill 先检查仓库及父目录 `.claude/skills`，没有发现项目启动技能；随后遵循 `docs/running.md` 和 `apps/macos/Package.swift`。
- 启动的是实际 SwiftPM 可执行产品 `AgentHub`，不是测试、WebView 或设计稿。
- `127.0.0.1:3040`：**存在监听服务**；对 `/` 的未认证 HTTP 请求返回 `404`。这只证明端口有 HTTP 服务响应，不把它当作完整健康检查。
- `AGENT_HUB_PASSWORD`：**不存在于当前 Shell 启动环境，已检查的本地常规配置来源也未发现可用设置**。只做了存在性判断，没有打印、展开或写入任何密码/token。
- 未启动或初始化新服务，未停止已有 3040 服务。

## 实际执行命令（脱敏）

```bash
# 构建；首次误加位置参数 AgentHub 被 SwiftPM 拒绝，改用以下正确命令后成功
swift build --package-path /Users/ximing/project/mygithub/agent-hub/apps/macos

# 真实启动，日志只放 /tmp
swift run --package-path /Users/ximing/project/mygithub/agent-hub/apps/macos AgentHub \
  > /tmp/agent-hub-native-run-20261123.log 2>&1

# 服务检查
nc -z 127.0.0.1 3040
curl --silent --show-error --output /dev/null --write-out '%{http_code}' \
  --max-time 5 http://127.0.0.1:3040/

# 使用 CGWindowList 按本次新进程 PID 定位窗口，再用窗口 ID 截图
swift /tmp/agent_hub_window_list.swift <new-agent-hub-pid>
screencapture -x -o -l <new-agent-hub-window-id> <native-output-path>

# 将本次新进程窗口置前；未操作或终止已有进程
osascript -e 'tell application "System Events" to set frontmost of (first process whose unix id is <new-agent-hub-pid>) to true'

# 尝试真实鼠标/键盘驱动；未传入任何密码
swift /tmp/agent_hub_ui_driver.swift <x> <y> agent-hub-native-validation return
```

构建日志：`/tmp/agent-hub-native-build-20261123.log`。  
运行日志：`/tmp/agent-hub-native-run-20261123.log`。  
临时窗口与事件脚本：`/tmp/agent_hub_window_list.swift`、`/tmp/agent_hub_ui_driver.swift`。

## 操作路径与真实结果

1. 原生构建成功，`swift run ... AgentHub` 成功启动本次新进程。
2. 检测到机器上原已有一个 `AgentHub` 进程；通过新进程 PID 与其 CGWindow ID 重新定位。最初误取旧窗口的截图已删除，旧进程未停止，旧窗口内容没有作为本次验证结果保留。
3. 本次新窗口成功置前，显示真实 `LoginView`：标题“连接到你的 Agent Hub”、服务地址 `http://127.0.0.1:3040`、显示名 `agent-hub`，并明确提示“未设置 AGENT_HUB_PASSWORD。登录不会发送。”
4. 尝试点击显示名输入框，发送 Command-A、删除、输入 `agent-hub-native-validation` 和 Return。System Events 辅助访问返回 `-1719`，`AXIsProcessTrustedWithOptions` 也报告权限不存在；事件发送后画面与表单完全未变。因此**不能声称点击/键盘交互或按钮提交成功**，也没有伪造提交后的校验错误。
5. 因密码不可用，登录状态保持未认证。资源库主界面、编辑器、版本页均**未到达、未截图**。
6. 截图与首次复查时，本次新进程仍运行并停留在真实登录窗口，3040 服务也仍在监听；未停止已有服务或已有应用进程。
7. **后续状态更新**：报告完成后收到后台 `swift run` 任务以 `143` 退出的系统通知。再次复查时，本次新应用进程已停止，3040 端口也不再监听。期间没有执行停止服务或停止应用的命令，也没有按阻塞要求重新启动任何服务。

## 截图文件与逐张查看记录

两张图都已用 `Read` 实际打开检查，均非空白，且只包含本次新启动的 Agent Hub 窗口及其标题栏/内容，不包含整个桌面或其他应用窗口。窗口逻辑尺寸为 `1214 × 732`，Retina 图像尺寸为 `2428 × 1464`。

| 文件 | 尺寸 | 场景 | 启动/登录状态 | 实际查看结论 |
|---|---:|---|---|---|
| `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/native/01-login-window.png` | 2428 × 1464 | 初始原生登录窗口 | 原生进程已启动；未认证 | 非空白；品牌区、服务地址、显示名输入框、登录按钮及密码缺失警告均清晰可见 |
| `/Users/ximing/project/mygithub/agent-hub/docs/archive/validation/design/2026-11-23/native/02-login-password-unavailable.png` | 2428 × 1464 | 交互尝试后的登录窗口 | 原生进程已启动；未认证；密码不可用 | 非空白；与初始状态一致，证明权限不足时事件未生效，不能记为交互或登录成功 |

## 限制与边界

- **凭据阻塞**：没有可用 `AGENT_HUB_PASSWORD`，应用自身提示不会发送登录，因此无法合法进入主界面。
- **权限阻塞**：当前自动化进程没有 macOS 辅助功能权限，未能完成有效点击/键盘驱动；没有把事件 API 的调用返回当作界面响应。
- 没有运行 `LiveServiceTests` 或任何其他测试。
- 没有初始化/迁移数据库，没有创建资产，没有执行部署，没有修改应用代码。
- 此次只是未签名的开发进程运行，不代表签名、Hardened Runtime、公证或 DMG 分发验证。
- 后续可把“原生窗口枚举、按 PID 截图、辅助功能权限预检和凭据存在性预检”通过 `/run-skill-generator` 沉淀为项目启动技能，避免重复排查。
