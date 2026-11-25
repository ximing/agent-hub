# macOS 安装身份与同步游标后台 IO 修正

日期：2026-11-25。目标构建：build 8。状态：实现及自动化通过，最终安装和交互观察由[总记录](macos-credentials-global-agents.md)汇总。

## 观察与实现

build 7 的采样发现 MainActor 仍同步读取／写入 LocalInstallationStore（会话恢复、设备身份记录、前台同步 cursor）；采样大部分时间处于 idle，没有捕获持续 hang，不能据此断言全部间歇性卡死的根因。

新增 Core `LocalInstallationRepository` actor。GUI 的 SessionModel 与 AppModel 共用该实例，将现有同步 store 的读取、JSON 编解码、load/modify/save 和文件写入放到串行后台执行器。CLI 的同步 store API、既有 installations.json 格式与 service/account 隔离规则保持；没有迁移、删除或重建设备身份。

- 恢复登录及解析此 Mac 设备时，后台读取／记录后再次验证 sessionEpoch，再更新 GUI；原设备仍存在时继续复用，不重复注册。
- 前台同步每个 await 后检查 sessionEpoch、API 对象身份、服务、账户及任务取消状态。写入使用捕获的服务／账户，不能借迟到响应推进新账户游标或刷新新账户资产。
- cursor 未变化时不请求写入；actor 内部再做 load/compare/save，未变化则不重写文件。设备记录和 cursor 更新在同一 actor 中无交错 suspension，避免 GUI 并发 load-modify-save 丢失其他记录。
- 每个会话持有独立 admission token；退出／切换时同步撤销，不在主线程等待 IO。actor 执行排队操作前再次检查，旧 token 的 queued 写被拒绝。已经进入磁盘写入的操作可能完成捕获的旧账户记录；不声称可撤销系统已经开始的 IO，亦不声称为跨进程 CAS。

## 自动化通过

Core 专项 `LocalInstallationRepositoryTests|LocalInstallationStoreTests` 共 6 项：

- 人为阻塞仓库 IO 时断言执行线程不是主线程，同时 MainActor heartbeat 正常执行。
- 相同 cursor 返回未变，文件 inode 与字节均保持，设备身份保留。
- 40 个并发设备／cursor 更新后，20 个账户的身份与游标全部保留。
- 同步撤销访问 token 后，排队写入不能推进 cursor。
- 原 store 的账户／服务隔离、缺失文件及损坏 JSON 回归保持。

GUI 专项 `InstallationIOTests|SessionCredentialTests|BindingSubscribeTests` 共 36 项：新增 3 项确认前台相同 cursor 不重写、旧同步响应晚于账户切换时不推进任一账户且不刷新新账户资源、会话取消后的旧访问 token 拒绝写入；原凭据 23 项和绑定订阅 10 项保持通过。

日志：`/tmp/agenthub-installation-core.log`、`/tmp/agenthub-installation-ui.log`。测试只使用临时目录及 fake API，没有读取或修改真实用户凭据、设备映射文件或资产。没有为本次修正运行生产服务变更或修改 Server。

## 仍需实机确认

自动化证明上述已识别的安装状态 IO 不再占用 MainActor，并覆盖迟到响应隔离；不能替代 build 8 安装后的连续交互观察，也不能证明所有可能的系统授权对话框或其他 UI 卡顿均已消除。
