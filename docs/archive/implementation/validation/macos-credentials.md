# macOS 凭据修复验证

日期：2026-11-25。范围：本轮 W1；本机资产及完整应用安装的结果见本轮总实施记录。

## 已实现

- 打包 GUI 显式使用当前用户默认的 file-based Keychain；保留可注入 Data Protection 后端。namespace、归一化 service、稳定 account ID 和 Debug/Release 隔离保留；SwiftPM 默认仍不打开正式钥匙串。
- Security 调用仍在串行后台队列内完成 epoch/version 比较与修改。先枚举身份／persistent references 检查重复项，再精确读取唯一项及重新核验 service/account；修改和删除按精确 reference，不进行批量写入或删除。file-based 后端不设置同步、access-group 或 iOS accessible 属性，不修改默认钥匙串、搜索列表或 ACL。
- 错误保留 backend、operation、category、OSStatus；区分交互不可用、系统暂不可用、拒绝授权、取消授权、缺 entitlement、损坏数据和重复项。设置中显示并可复制这些字段与应用 build，不输出凭据、查询字典、服务地址或账户键。
- 私有内存 pending intent 支持“重试保存”：复核同一 PAT 的 `/me`，不调用 login／签发 PAT／注册设备。重复点击合并；已建立的 expectedVersion 不重读覆盖。旧 epoch、退出、切换账户、版本 superseded 不得迟到写回。401 转显式登录。
- 旧后端不自动搬迁或删除。非敏感偏好增加 fileBased-v1 标记；旧偏好没有当前后端项时提示显式登录。退出先持久化禁用自动恢复，再条件清理当前后端，清理失败保留禁用意图。

## 已通过：Core 自动化及专用真实钥匙串

执行 `AGENT_HUB_TEST_REAL_KEYCHAIN=1 swift test --package-path swift/AgentHubCore --scratch-path /tmp/agenthub-credentials-core-build --filter CredentialStoreTests`。

- fake Security 覆盖 namespace／服务／账户隔离、后台执行、CAS、迟到删除、并发单胜者、保存失败保留旧项、不同原始 OSStatus、损坏元数据、重复身份不修改，以及显式 Data Protection 属性。
- 真正的系统 Keychain，使用每轮独立的 `com.ximing.agenthub.validation.<UUID>` namespace：fileBased 添加、读取、重新创建 store 读取、更新、精确删除通过；只清理本次专用随机测试项。
- 三个独立 XCTest 进程，以同一随机测试 namespace 分别执行 write → read → delete，全部通过。进程间仅传递随机 namespace 和 phase；token 只在 Keychain 中，不落入临时文件或日志。
- 相同专用测试项 Data Protection 路径的 add 返回 `backend=dataProtection; operation=add; category=missingEntitlement; OSStatus=-34018`。这是本机未授权测试进程的可复现证据，**不是旧 build 4 用户登录那次错误码**。
- 首次新 shim 实机检查发现 matchAll + returnData 返回 -50；已根据 Apple 官方限制改为分两阶段查询，并复验成功。技术方案 3.1 已补充此事实。

最终源码补验：直接用 `CredentialStore.swift` 与 `KeychainCredentialStore.swift` 编译独立 Swift 6 smoke 程序，使用新的随机验证命名域，在独立进程中执行 write → read → update → read → delete；全部通过。精确 reference 再读返回属性并复核身份的最终代码已覆盖，Data Protection add 再次得到 -34018。此程序不是生产 GUI，不代替应用升级验收。日志 `/tmp/agenthub-keychain-final-source.log`。

相关本机会话日志：`/tmp/agenthub-real-keychain-tests.log`、`/tmp/agenthub-keychain-process-write.log`、`/tmp/agenthub-keychain-process-read.log`、`/tmp/agenthub-keychain-process-delete.log`。日志仅含测试结果和白名单诊断。

## 已通过：临时签名 app A→B 升级

使用正式 `CredentialStore.swift` 与 `KeychainCredentialStore.swift`，以 `swiftc -O -swift-version 6` 编译专用独立 `AgentHubCredentialValidation.app`。namespace 为新随机 `com.ximing.agenthub.validation.<UUID>`，Keychain 使用默认 ACL，不设置允许全部应用，不改系统授权。

- app 构建 1/2 使用相同 bundle identifier／路径，通过更新 Info.plist 的 CFBundleVersion 并重新临时签名产生不同代码签名；两者 `codesign --verify --strict` 均通过。
- A：`CDHash=b5cb07eab8d152a5294ce218dec91b87bd98a690`；B：`CDHash=c67d75c3419360f55a7da958a59e8ae70af9db23`，均为 adhoc。
- 独立进程 A 写入／读取 → 同路径替换 B 读取原项／更新 → 恢复 A 按精确版本删除，本轮每步 exit=0，无需自动操作系统授权。没有以忽略授权、放开 ACL 或重建钥匙串规避验证。
- 日志 `/tmp/agenthub-keychain-upgrade-validation.log`；专用测试项已精确清理。仅临时测试 app 被替换，不涉及 `/Applications/AgentHub.app`、用户凭据或应用数据。

该项证明本机此种临时签名升级下真实 Core 后端的行为；不等于原用户账户在正式 GUI 中已经登录、重启验收。

## GUI／会话自动化

`SessionCredentialTests` 新增显式重试不重签／不注册设备、重试后重启恢复、初次读取失败后建立条件版本、版本冲突不重新基线、重复点击合并、退出迟到重试、账户切换迟到写入、重试 401，以及旧后端显式登录提示。保留既有恢复／退出／换账户竞态测试。

最终凭据专项 `swift test --package-path apps/macos --scratch-path /tmp/agenthub-credentials-build --filter SessionCredentialTests`：23 项全部通过，0 失败。最终 Core 凭据专项：10 项，9 通过，跨进程 opt-in 参数未设置的一项跳过；跨进程三阶段已另行独立执行且全部通过。此前共享工作区整合期间的中间态编译停止不计通过。build 6 最终全 macOS 套件 `swift test --package-path apps/macos --scratch-path /tmp/agenthub-integration-build`：228 项，227 通过、1 个 LiveService 按默认未开启而跳过，0 失败；含最终云端意图冻结及本机定位回归。日志 `/tmp/agenthub-macos-tests-final6.log`。

## 尚未验证，不能声称通过

- 没有读取、删除或修改真实用户登录凭据，未再次触发用户原 build 4 那次登录错误。
- 专用 Keychain、跨进程恢复和临时 app A→B 升级通过不等同于生产 GUI 的真实账户登录；真实账户应用重启、钥匙串锁定／拒绝／取消 UI，以及不同机器上的签名变化授权交互仍需在实际应用中验收。
- 未实测最低 macOS 14；不以当前开发机结果替代。

## build 7 间歇卡顿后的只读审计与密码链修补

2026-11-25 后续反馈：用户报告间歇卡顿；本次不取得 UI 控制权限、不操作用户凭据。父 agent 提供 `/tmp/agenthub-build7-hang-sample.txt` 的 5 秒 sample 供只读审计。

- 采样主线程约 4303/4308 个样本在正常 AppKit／CFRunLoop 事件等待；另 5 个 Swift 异步调用栈含同步 `Data(contentsOf:)`／`Data.write` 文件 I/O。该窗口未捕获 Security 阻塞、死锁或布局忙循环，不能据此判定用户的间歇卡顿已经消失。
- 父 agent 对地址符号化确认这组文件 I/O 来自 `AppModel.runForegroundSync` → `LocalInstallationStore.syncCursor/setSyncCursor/load/save`，另由对应工作包迁出主线程。
- 静态独立发现：`LoginView` 原先在 authenticated 的 SwiftUI onChange 中直接调用旧 `LoginPasswordKeychain.save`，会在主线程同步执行 Security Update／Add。`LoginPasswordKeychain.read` 与 `LocalHubEnv.read` 当前没有运行时调用；不能将未调用的代码当作本次卡顿证据。
- 已将旧密码 service 的 Security read/update/add 放入专用串行后台队列，保留原 `com.ximing.agenthub.login-password` 身份、归一化 service+显示名及可注入 API，不新增自动读取／填入，不读取现有 hub.env，也不扩大密码保存范围。
- LoginView 保存捕获提交的服务／显示名及本次请求 epoch；登录成功后再校验，epoch 或显示名变化会撤销尚未开始的排队意图。读结果在撤销后返回 nil；Update 未找到后若意图已撤销，不继续 Add。已经进入系统 Security 调用的单次操作不能中断，不在主线程等待它。
- 新增 `RememberedLoginPasswordTests`，4/4 通过：慢 Security 读时主 actor 可继续执行、迟到读丢弃、epoch／输入变更使排队保存失效、原 service/account 不变、撤销后不 fallback-add。全部使用内存 fake Security，未读写真实用户密码项。日志 `/tmp/agenthub-remembered-password-tests.log`。
- `HubWindowSize` 有 coordinator target 等值防重入；`HubWindowAppearance` 无条件 dispatch／属性设置是可收敛点，但本次样本没有证明它们构成布局循环。窗口相关优化及整体重构由父 agent 统一完成。

上述为代码修补与自动化证据；不宣称已经在真实 GUI 中复现并证明修复了用户报告的每一种间歇卡顿。
