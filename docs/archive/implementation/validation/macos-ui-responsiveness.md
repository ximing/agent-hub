# macOS 间歇卡顿排查与 build 8 修正

2026-11-25。用户反馈有时界面卡死，具体操作和持续时间尚未收到补充。本轮先对运行的 build 7 做只读进程采样，保留应用、凭据、安装记录、设备身份和用户资产，不强制退出来凑结果。用户此前不授予原生界面控制权限，本轮没有再次请求或绕过。

## 实际采样与结论边界

`sample 52377 5 -file /tmp/agenthub-build7-hang-sample.txt` 对真实 `/Applications/AgentHub.app` 0.1.0 (7) 采样 5 秒。约 4303/4308 个主线程样本位于 NSApplication 事件循环／mach_msg2_trap，其余 5 个是 Swift 异步栈中的短暂文件 I/O。没有捕获持续主线程死锁、Security 等待或窗口布局循环；不能据此否定用户的间歇卡顿。

用 build 7 Archive 的 dSYM 和实际 load address 符号化，确认这些主线程 I/O 对应：

- `AppModel.runForegroundSync()` → `LocalInstallationStore.syncCursor`／`setSyncCursor`。
- `LocalInstallationStore.load()` 的 `Data(contentsOf:)`。
- `LocalInstallationStore.save()` 的 `Data.write(..., .atomic)`／rename。

采样文件只用于本机诊断，没有导出用户凭据或本机资产正文／完整清单。实际捕获的少量文件操作不能单独证明它就是持续卡死的唯一原因。

## 已实施

### 主线程只处理状态与显示

- `LocalInventoryModel.init` 只根据偏好与纯目录 catalog 建立初始界面，不再同步读取 checkouts／install-manifest。启动记录加载、授权对象准备、完整发现及索引构造均在后台；刷新先显示忙状态再挂起等待。取消准备立即解除忙状态，generation 拒绝迟到目录与快照。
- GUI 的设备身份及同步游标统一经 `LocalInstallationRepository` 后台串行 actor；同一模型共享仓库，避免并行 load-modify-save 丢记录。相同 cursor 不再重写文件。每个 await 后核验账户／服务／API／epoch；账户切换撤销排队访问。已经开始的旧写入最多完成其捕获的旧账户，不声称跨进程 CAS 或能撤回正在进行的系统调用。CLI 同步 store API 和文件格式保留。
- 原“记住密码”独立服务的 Security read/update/add 移入后台串行队列；LoginView 不再在 authenticated 的 onChange 内同步保存。捕获实际提交身份并复核 epoch，输入／账户变化撤销排队保存，避免迟到结果进入另一账户。未新增自动读取密码或读取旧环境文件。

### 发现预算与列表更新

- Core 逐组件打开、目录枚举、元数据逐块读前后，以及解析结束均复核同一根的时间预算。超时保留 limitReached／partial 和旧观察 stale，不宣称完整或删除。单次内核 open/read/readdir 仍不能被 Task.cancel 硬中断；后台隔离保证这些阻塞不占 MainActor，不把协作预算称为内核硬超时。
- 新增一次线性构造的 `LocalInventoryIndex`，按资产、实例和 profile 直接索引所有读取边；同名仅作候选标记，不合并所有权。后台构造后与同一快照一起在 MainActor 发布。
- GUI 行和详情不再逐项遍历整个实例／读取者数组；资产与 Agent 筛选投影按快照版本和筛选值复用，进度更新不反复重建相同结果。新快照、查询、上下文变化均失效缓存。
- 包内文件列表改为可展开并惰性创建行，避免选择大型 Skill 时立即建立最多上万条文字视图。所有文件仍可查看，不执行文件。

## 自动化与只读系统验证

| 检查 | 结果 | 日志 |
|---|---|---|
| LocalInventoryModelTests | 13 通过，含慢启动时 MainActor heartbeat、取消拒绝迟到 catalog、筛选／上下文／快照失效 | `/tmp/agenthub-hang-inventory-ui-tests.log` |
| 记住密码 DI 专项 | 4 通过，慢 Security／撤销／原 service 与 account／不自动 fallback add | `/tmp/agenthub-remembered-password-tests.log` |
| 安装状态 Core／GUI 专项 | 6／36 通过，含阻塞 IO 时主线程响应、cursor 不重写、并发不丢账户、旧 lease／响应隔离 | `/tmp/agenthub-installation-core.log`、`/tmp/agenthub-installation-ui.log` |
| reader + startup + index 显式 live | 45/45 通过，包含慢块预算、挂起读取时主线程响应、取消、多位置／共享／独立副本索引 | `/tmp/agent-hub-inventory-index-live-validation.log` |
| 完整 macOS | 242 项，241 通过、1 个 LiveService 默认跳过、0 失败 | `/tmp/agenthub-macos-tests-build8.log` |
| 完整 Core | 217 项，213 通过、4 个 opt-in 默认跳过、0 失败 | `/tmp/agenthub-core-tests-build8.log` |

真实有限本机只读发现仍为 28 实体、91 候选入口、19 个有多 profile 入口的实体；12 根完整、6 根部分。未知版本、越界目标及运行状态保持未验证；没有创建或改变真实用户布局。真实密码服务没有被用于自动化测试。

## 发行与实机界面

build 8 已按仓库流程完成 Universal Archive 与 `verify --stage local`，实际 arm64 + x86_64、两切片最低 macOS 14.0。Archive `/tmp/agenthub-archive-20261125-inventory-8/AgentHub.xcarchive`；本地检查 `/tmp/agenthub-inspect-20261125-inventory-8`。正常退出 build 7 后，只替换 `/Applications/AgentHub.app`，安装并启动 **0.1.0 (8)**；安装 executable 与 Archive 摘要一致，核对的 installations／checkouts／install-manifest／journal 定位存在性与内容摘要保持不变。证据 `/tmp/agenthub-install-build8.json`。没有清理数据、部署 baseline、用户资产或凭据。

启动后对真实 build 8 进程再采样 6 秒，`/tmp/agenthub-build8-runtime-sample.txt` 的主线程样本处于事件等待，未观察到先前的同步文件／Security 帧；采样结束进程仍存活。没有执行原生界面操作复现，该短窗口不能证明任意操作下不再卡顿。

应用包继续采用仓库 unsigned 本地流程，状态 USER_TRUST_READY，`distributable=false`；没有 Developer ID、公证或完整资源封印，不据此声称 Gatekeeper 分发验收通过。

本轮通过实际线程采样确认了主线程同步文件读写，并修复了数条明确可能阻塞 UI 的路径；慢操作自动化证明修复后的 MainActor 可运行。由于当次持续卡死未捕获、没有原生点击复现，仍不能标记“所有间歇卡死实机已消除”。后续若再复现，应针对卡住时的栈和具体操作继续归因，不把进程存活或单测通过替代复现验收。
