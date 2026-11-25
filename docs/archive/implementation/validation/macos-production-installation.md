# macOS 正式安装与应用运行期间自动更新

日期：2026-11-25。依据用户已确认的[新产品主线](../../../product-core-workflow.md)及根 AGENTS.md 新授权边界。本记录对应 InstallationModel／InstallationCoordinator；原只读阶段的结果不能替代本节的安装验证。

## 已实现

用户选择服务端资产、Agent、全局／项目范围及自动更新选项后，客户端自动完成：安装协议就绪检查、复用本机设备身份、必要的项目和本机映射、原生 Profile、独立绑定与此 Mac 订阅、精确版本编译、计划、签名下载票据、下载内容校验、Begin、Core 正式安装器、实际文件复核、本机记录和服务端回执。界面不要求用户提供设备／Profile／Binding ID 或手工构造计划，不使用 DeployModel 的 debug／fixture 写入路径。

- 安装前先检查服务端 readiness（含 nativeSkillEntry=native-skill-directory），再进行关系 mutation；缺少新协议或原生目标能力时明确提示升级，保留已有文件。编译只针对选定 Revision，不把 pinned 版本偷偷换成最新 Head。
- 本机项目目录仅本地持久化；服务端项目的恢复标记为不含路径的随机实例标记。相同项目上下文可复用映射。每台 Mac 的关系由真实设备 ID 与本机实例区分。新 native-skill-directory 关系按实际 product／scope 的原生根建组，Claude／AGY 独立目录不会被误算进 Codex／Grok 共享根；旧标签保留原有共享／链接／manifest 语义，新客户端不自动复用旧标签。
- 绑定成功后即时保存其 ID；订阅失败重试时不再 POST 绑定。创建结果未知时保留同一请求／key。提交文件后 Core 的 receiptPending 和冻结回执支持重启补发，不为重试回执重新写文件。
- Core preflight 在创建 Profile／绑定／订阅前拒绝既有外部文件或未明确共享的安装；编译后再次 preflight，防止期间外部修改。账户变化同步撤销写入 admission token；Core 在拿锁、staging 后及原子提交前重复检查。已经开始的原子提交仅完成其捕获的旧归属，不发布到新账户。
- 默认应用运行期间每 30 秒检查当前服务／账户／设备的受管实例。未变化、编译未就绪、断网时保留已有版本；固定版本不自动更新。本机被修改、缺失或不可读时不覆盖并显示条目状态。空清单且无恢复事项时只读返回，不为轮询注册设备或创建关系。
- 已安装列表读取 Core 的实际记录，并逐项后台核验文件与身份；只有 present 状态进入 installedCount。未登录也可查看本机事实；其他账户记录不能启动云端操作或切换其自动更新。
- 安装记录、workflow 元数据、文件校验和自动更新 IO 均不在 MainActor 同步执行；workflow 的后台读改写还跨替换前后的 model 实例串行，避免账户切换时丢失另一意图。密码、PAT、签名下载 URL、资产正文和完整扫描结果不写入 workflow 元数据。

## 自动化与真实服务链路

`InstallationStateTests`：5 项通过，覆盖云端失败不能冒充安装／不写原生目录、不支持类型在 mutation 前失败、准备期并发合并、迟到账户响应及写入 token 撤销、空清单轮询不调用 readiness／不创建关系。日志 `/tmp/agenthub-production-install-unit.log`。

`InstallationLiveTests/testRealHTTPWorkerAndS3InstallUpdateAndPin` 经隔离 harness 实际执行，而非 mock transport：真实 loopback HTTP、独立临时 PostgreSQL、真实 agent-hub-test S3、独立 worker，以及正式 Downloader／ManagedAssetInstaller 和临时 Home／项目目录。

已通过的链路包括：

1. Claude、Grok、Antigravity 全局安装，AGY 实际写入并验证 skills.json 引用；Codex 安装到一个项目。
2. 首次订阅故意返回一次 503；重试后绑定 ID 不变且没有重复 POST。五个独立目标最终共五次绑定创建。
3. 正式发布 v2／v3，经真实上传包、worker 与对象存储后，自动更新实例真实换版，pinned 项目保持初始版本。
4. 重建 InstallationModel 后从本机记录恢复；人为修改 Claude 文件后更新不覆盖，其他实例继续更新。
5. 同一账户的两个独立设备身份、两个临时 Home 互不串目标；退出登录后仍能读取本机记录，所有云端开关禁止。

前两轮完整 Live 测试均为 1 项、0 失败，耗时分别 61.431、61.436 秒。第二轮已经额外确认 durable 和内存 receiptPending 全部清除，HTTP 回执真实接收。日志 `/tmp/agenthub-native-install-e2e.log`、`/tmp/agenthub-native-install-swift.log`；harness 完成后清理其隔离账户、测试对象和临时数据库。最终 native-skill-directory 轮已通过：1 项、0 失败，耗时 71.457 秒；包含同全局 scope 的独立位置固定／跟随策略（Grok 固定 v1 时 Claude／AGY 独立位置更新 v2，互不阻塞），再通过真实自动更新开关切回跟随并更新 Grok。durable 与内存 receiptPending 全清、四目标真实落盘、固定版本、用户修改保护、第二设备身份及退出后的本机查看均通过。绑定创建总计 5 次，注入订阅失败仅 1 次，没有因重试重复创建。

真实链路暴露并修正了项目实例 UUID 大小写问题：Swift 默认大写 UUID，PostgreSQL UUID／UUID 数组规范化为小写，导致原计划输入与数据库本机映射比较失败。客户端新实例和恢复意图规范为小写；服务端在计划摘要前规范化输入，并兼容旧存量 UUID 的大小写等价比较，属主及设备／项目权限条件保持严格。

## 验收边界

临时 Home／项目目录的正式 IO 通过，不等于在真实用户 Agent 目录安装已通过。两个设备身份在同一物理 Mac 的隔离验证不等于双物理 Mac 验收；没有运行 Agent 或资产脚本，也不把静态原生能力、文件存在、Agent 运行验证混为一件事。

生产服务的新 readiness、原生 roots 与精确编译 API 尚需正式服务升级；本次测试成功不宣称用户当前生产服务已经支持。应用最终构建、安装版本和实机交互观察由[总实施记录](macos-credentials-global-agents.md)单独汇总。

Codex／Grok 全局共享同一 .agents/skills 实体时，第二产品已有入口采用保守冲突提示，可在本机资产／Agent 读取关系中查看；本期不因同名／同摘要制造第二所有权记录。没有自动安装或卸载外部资产，没有删除既有 baseline、日志或恢复资料。


## 后续服务端发布

2026-11-25，用户授权后生产 API／worker 已发布 `5ed9479`，配套新安装协议可用，详见[生产发布及数据保全证据](production-installation-release-2026-11-25.md)。本机应用保持 0.1.0 (9)，GUI 验收状态不变。
