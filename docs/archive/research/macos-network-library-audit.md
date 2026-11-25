# macOS 网络、API 与下载链路深度复用盘点

时点说明：这是 2026-11-23 的盘点快照。下文行号和「未实施」对应当时的树。服务端与 RR 交付已落地，见 [交付汇总](../implementation/macos-reuse-result.md)。Sparkle（RR-16）与 Helper/通知（RR-17）仍未做。

实施后路径说明：RR-15A 已将视图移至 `AgentHubAppUI`，下列源码链接已同步到当前目录；能力描述与行号仍为盘点时快照，当前实现以[实施台账](../implementation/macos-reuse-status.md)为准。

核查日期：2026-11-23。基于当前工作区源码与上游官方资料。范围包含 Mac App 与共用 Swift Core 的网络入口，服务端仅用于核对上传/下载契约；未修改代码、安装依赖、访问真实业务服务或运行候选 POC。

## 1. 结论与应立即复用的部分

**继续以 URLSession 为底座，先复用项目已有 HTTPTransport 与无磁盘缓存配置，并补齐有界读取和任务取消；不建议现在全面换成第三方网络层。** 当前 HTTPTransport 只有 29 行、HubAPIClient 681 行、LiveHubAPI 所在文件 237 行，大量内容是资源路由、协议校验和业务错误，而非自研连接、TLS 或 HTTP 引擎。这些行数不能全部算成引入 Alamofire 后可删除的代码。

明确值得推进的遗漏有四项：

1. 调试部署下载使用 `URLSession.shared`，没有复用已存在的 ephemeral 配置和可注入传输边界。正式下载能力应先统一接线，不能沿用该捷径。
2. GitHub 导入另建全局 URLSession，未复用 HTTPTransport；下载整份 Data 后才检查 1 MiB 限额，应复用系统异步字节流或 delegate 的接收控制，限制实际读取量。
3. API 和导入错误把取消与底层错误统一转成字符串，应保留系统取消语义；请求过期结果保护已经存在，但还没有等价的网络取消和可管理任务生命周期。
4. `LiveHubAPI.artifactURL` 丢弃下载票据的 `digest`、`expiresAt`，正式化时应保留完整票据、使用 CryptoKit 校验并处理到期；这是业务下载适配，网络库不会自动补上。

**Alamofire 是有条件的成熟候选**：当上传/下载进度、multipart、请求拦截与集中重试确实增多时再评估。**Moya 暂不采用**，当前已有类型化 Client、协议接缝与可注入测试，再套一层收益不足。**Swift OpenAPI Generator 是契约治理方向的候选**，但仓库尚无完整 OpenAPI 文档，先建立规格与兼容 fixture，不能把 codegen 当作立即替换客户端的捷径。

## 2. 覆盖范围与源码证据

行号为本次工作区快照；已有未提交修改作为事实读取，未改动这些文件。用 `rg` 检索了 `apps/macos/Sources` 与 `swift/AgentHubCore/Sources` 中的 URLSession、URLRequest、URLComponents、HTTPURLResponse、Authorization、下载、重试与取消入口，再读取以下实现。

| 已审查文件/符号 | 位置 | 覆盖内容 |
|---|---|---|
| [HTTPTransport.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/HTTPTransport.swift)，`HTTPTransport`、`URLSessionHTTPTransport.send` | 5–27 行 | 可注入传输、系统 async API、HTTP 响应检查、错误转换 |
| [HubAPIClient.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/HubAPIClient.swift)，`Path`、`ephemeralSession`、各路由、`perform` | 4–67、75–96、99–527、530–680 行 | 路由、query、JSON、header、Bearer、幂等键、错误 envelope、URL 构造 |
| [HubRequests.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/HubRequests.swift)，`ArtifactDownload`、receipt body | 454–458、772 行起 | 下载票据、幂等回执与业务契约 |
| [HubClientError.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/HubClientError.swift) | 4–40 行 | 错误码保留、409 与传输错误分类 |
| [HubAPI.swift](../../../apps/macos/Sources/AgentHubUI/HubAPI.swift)，`HubAPI`、`LiveHubAPI` | 7–58、61–237 行 | UI 协议、Core 转发、session 构造；artifactURL 186–191 行 |
| [Models.swift](../../../apps/macos/Sources/AgentHubUI/Models.swift)，Session、Browser、Revision、Deploy | 48–87、135–249、471–575、858–1088 行 | PAT 登录、请求序号防旧响应、调试下载、固定次数 job 轮询 |
| [MainView.swift](../../../apps/macos/Sources/AgentHubAppUI/MainView.swift) | 17–25、153–165、1105–1107 行 | 非持有 Task 启动列表请求、视图 task 与切换入口 |
| [SkillPackage.swift](../../../swift/AgentHubCore/Sources/AgentHubCore/SkillPackage.swift)，GitHub importer/source、githubGET | 6–9、134–142、218–337、747–797 行 | URL 解析、树遍历、串行 blob 下载、大小限制、独立 ephemeral 会话与错误处理 |
| [Failure.swift](../../../apps/macos/Sources/AgentHubUI/Failure.swift)，`HubFailureMap.present` | 16–40 行 | 用户错误展示，传输与默认错误映射 |
| [HubAPIClientTests.swift](../../../swift/AgentHubCore/Tests/AgentHubCoreTests/HubAPIClientTests.swift) | 560–608、864–961 行 | URLProtocol 注入、ScriptTransport、请求捕获与错误 fixture |
| [上传路由](../../../apps/server/src/uploads/upload.routes.ts)、[revision service](../../../apps/server/src/revisions/revision.service.ts) | 14–32、180–202 行 | 上传创建/查询/finalize；artifact 票据包含 url/digest/expiresAt |

对 `packages`、`apps/server` 和文档检索未发现既有 OpenAPI/Swagger 规格或生成接入；这表示本次审查范围内没有可立即交给生成器的正式规格，不是断言服务端不能导出规格。

## 3. 逐项复用台账

分类：**已复用**＝已有成熟底座；**应复用**＝现有代码有明确接线/重复实现或约束缺口；**候选**＝需求或契约条件成立后再做；**业务保留**＝库不能替代。P0 为正式下载/发布前处理，P1 为近期改进，P2 为条件性扩展。人日包含局部集成与验证，互相重叠，不能相加当承诺。

| ID | 现状与定位 | 判定、方案及可以省掉的实现 | 不能省掉的部分／风险 | 优先级、估算与验收 |
|---|---|---|---|---|
| N-01 | HTTPTransport:16–27、HubAPIClient:86–96 已用 URLSession async 与 ephemeral | **已复用，保留**。HTTP 连接、TLS、代理与基础传输不必再实现 | 仍需 HTTP 状态/契约错误映射；29 行适配不是网络引擎 | 保留；不为此新增依赖 |
| N-02 | Models:1029–1034 调试部署直接 `URLSession.shared.data(from:)` | **应复用**现有无缓存配置及 transport 注入；将正式下载放入受控 Core 服务 | 当前属于调试/验收沙盒路径，不能把它描述成已上线的正式部署漏洞；shared 不应成为正式底座 | P0，0.5–1 人日；注入测试确认无磁盘 cache/Cookie、非 2xx、取消和无 Bearer |
| N-03 | SkillPackage:761–783 独立全局 session 和 send/catch，HubAPIClient 另有同类底座 | **应复用** HTTPTransport/统一 session 工厂，但按用途创建不带 Hub PAT 的实例 | 不把 GitHub 与 Hub 业务错误强塞成相同 envelope；不能把 Hub Authorization 默认扩散到第三方域名 | P1，0.5–1.5 人日；GitHub HTTP 真传输可注入，原有 GitHubRepositorySource 高层 fake 继续保留 |
| N-04 | SkillPackage:325–330 完整 `data(for:)` 返回后才检查单文件 1 MiB | **应复用** `URLSession.bytes(for:)` 或接收 delegate 做有界消费；系统已提供逐步接收能力 | Content-Length 缺失/不可信，必须按实际读取量计数；系统不自动应用 SkillPackageLimits | P0，1–2 人日；无长度、超限、分块、取消；超限后停止传输而非仅拒绝已收完数据 |
| N-05 | HTTPTransport:25–26、HubAPIClient:569–570、SkillPackage:781–782 将任意 Error 转字符串 | **应复用**系统 `CancellationError` / `URLError.cancelled` 分类，贯穿 UI 与 importer | 任务取消不是服务器 mutation 回滚，也不能显示为成功；仍需业务状态整理 | P1，0.5–1 人日；取消不弹“未知失败”、不发布过期结果，不丢网络错误类型 |
| N-06 | Models:159、185–235 与 revision requestID 已防旧结果；MainView 多处不持有 Task | **部分已复用、应补齐**结构化并发/持有任务取消，可按查询身份采用 `.task(id:)` 或模型 Task handle | 保留 requestID/查询匹配作为正确性保护；取消仅节约资源，不能代替防陈旧响应 | P1，1–2 人日；快速切换 kind/query/revision，旧响应不覆盖，旧网络任务可取消 |
| N-07 | HubAPIClient:175–201、250–259、590–605 使用 URLQueryItem/URLComponents | **已复用，保留**系统 URL 编码，不需自写百分号编码器 | ID 语义及资源路径验证仍是业务契约，库的 encoder 不自动符合它 | 保留；特殊字符与 baseURL 路径前缀 fixture |
| N-08 | HubAPIClient:99–527 手写资源方法，HubAPI.swift 再逐个转发 | **候选** OpenAPI codegen 可减少 route/body/response 样板与漂移 | 无正式 OpenAPI；UI protocol 的 @MainActor/test seam 仍有意义；类型生成不能直接删掉 PreservedValue/契约校验 | P2；规格+试点 3–6 人日，全量另估；先选列表/详情/错误路径对照 fixture |
| N-09 | HubAPIClient:583–586、630–649，Contract 自定义 Codable | **已复用，保留** JSONEncoder/Decoder；无须增加 SwiftyJSON 等动态 JSON 层 | 必须保留显式 null、未知字符串枚举、十进制字符串、请求拒绝未知键等项目规则；普通 Codable/codegen 都不自动保证全部 | 保留；现有跨语言 fixtures 是迁移准入门槛 |
| N-10 | HubAPIClient:530–535、558–560、begin/receipt 必需幂等键；没有自动重试层 | **业务保留＋条件候选**。若需要集中重试，可用 Alamofire RequestInterceptor/RetryPolicy 或小型 async 策略层 | 不对 POST/PATCH、发布、begin、receipt 盲重试；必须稳定复用相同 body/key，409/STALE_PLAN 不通用重放；不可重新执行文件写入 | P1 先定义策略0.5–1人日；实现1–2人日；超时后服务器已成功、429、503、重放冲突专项验证 |
| N-11 | HubAPIClient:608–627 手写 Bearer/header/segment 校验 | **业务保留**；Alamofire adapter、OpenAPI middleware 可承载统一加头 | PAT 不是 OAuth refresh token；库不能发明刷新接口、账号隔离、设备归属和权限策略；不要为了自动 refresh 改协议 | 保留；服务地址改变不带旧凭据，外部下载不加 Hub PAT |
| N-12 | LiveHubAPI.artifactURL:186–191 将票据缩成 URL，HubRequests:454–458 有 digest/expiresAt | **应复用**完整票据和现有 CryptoKit 能力，经薄下载服务校验摘要/到期 | URLSession/Alamofire 下载成功不证明 artifact 与计划一致；摘要比对仍需绑定当前计划 | P0，1–2 人日，结合 N-02/04；过期票据重新获取、摘要错误拒绝、签名 URL 不进入日志 |
| N-13 | HubAPIClient:92 只显式 request timeout；GitHub session 未统一超时；票据仅 `URL(string:)` 检查 | **应统一复用** URLSessionConfiguration 的请求/资源超时、delegate 重定向控制和用途隔离 | HTTPS/开发地址、允许域名与到期政策是应用决策；不能未经需求直接禁止合法对象存储地址或假称现有重定向必然泄漏 | P1，0.5–1.5人日，与下载合并；慢速/超时、重定向、无效scheme、第三方域认证头隔离 |
| N-14 | Server uploads:14–32 已有创建/查询/finalize；Swift HubAPIClient 无这些方法及 PUT 传输流程 | **候选、能力缺口**。用 URLSession upload API 或 Alamofire upload，不自写 HTTP/multipart 引擎；预签名 PUT 本身通常不需 multipart | 库不能补 create→上传→finalize→Job→revision 状态机、内容摘要与原字节契约；这是尚未接线能力，不是已经存在的自研上传实现 | P2，网络与状态机3–5人日，归档/发布另估；精确字节、失败重试、到期、重复 finalize、进度与取消 |
| N-15 | SkillPackage:300–319 读 GitHub tree、768–797 仅读错误 message/status | **候选**先保留 HTTPURLResponse 的 rate-limit/Retry-After 信息，用系统时间/策略层处理 | 单纯加 GitHub SDK 不解决树截断、匿名访问限流和ref解析；认证若增加必须是单独凭据域 | P1，0.5–1人日；429/403限流与权限错误分开，遵守服务器等待，取消可结束等待 |
| N-16 | SkillPackage:268–292 顺序下载最多200文件 | **候选**系统 throwing task group/并发限额，减少串行等待 | 包大小总预算、结果顺序、限流与首错取消需统一；无限并发会放大问题，先测真实等待占比 | P2，1–2人日；小并发上限、整体8MiB预算、稳定排序、取消、GitHub限流 |
| N-17 | Models.waitForJob:1078–1088 固定12次、一秒 sleep | **应复用**标准 Clock/Duration 与可注入等待时钟；可共享业务 poll helper | 网络库的“重试请求”不是“轮询直到Job终态”；unknown状态、总deadline、取消由业务决定 | P1，0.5–1人日；用虚拟时钟测超时/取消、终态/非终态，不依赖真实sleep |
| N-18 | 无 URLSessionTaskMetrics delegate，错误中不保留 request ID/部分响应元信息 | **候选**系统 TaskMetrics + 受控响应上下文；Alamofire EventMonitor 也可承载 | 只在排查需要时补采集；URL/token/正文和签名 query 需脱敏；活动记录不应变成原始网络日志 | P2，0.5–1.5人日；可关联服务器request ID、区分DNS/连接/传输，不导出敏感值 |
| N-19 | HubAPIClientTests 已有 ScriptTransport/URLProtocol 注入与请求断言 | **已复用，保留**；N-03统一后让GitHub和下载也使用同一测试层 | Moya有stub不构成强制迁移理由；mock通过不代表签名URL或真实TLS环境已验收 | 保留；扩展取消、流量限额、重定向、超时场景 |
| N-20 | SkillPackage:306–319 tree先完整下载并decode，再在257–263行筛出包文件并限制数量 | **应复用**与N-04相同的有界接收机制，为树元数据单独设置预算 | 包内200文件/8MiB不能限制整仓tree响应大小；树预算不能直接误用单个Skill文件1MiB上限 | P1，合入N-04估算；大仓、truncated、超元数据预算，失败需准确说明 |
| N-21 | 当前网络链路无NWPathMonitor/Reachability，也无图片加载pipeline | **暂不需要**第三方可达性库、Nuke/Kingfisher；如以后需要网络状态提示优先系统Network框架 | NWPathMonitor只反映路径状态，不能证明Hub服务实际可达；不要用可达性预判替代真实请求/错误处理 | 不安排引库；图片需求或离线提示成立后重评 |

N-04 的系统方案在 macOS 12 起可用，符合项目 macOS 14 底线；`bytes(for:)` 提供异步序列，不自动设置上限。[Apple bytes 文档](https://developer.apple.com/documentation/foundation/urlsession/bytes(for:delegate:))。ephemeral 不持久化 session cache、Cookie、凭据，但显式下载到文件仍会写磁盘；因此“禁止隐式业务缓存”和“事务临时文件”需要分开定义。[Apple ephemeral 文档](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/ephemeral)。性能诊断可复用 [URLSessionTaskMetrics](https://developer.apple.com/documentation/foundation/urlsessiontaskmetrics)，不需要先购买/搭建监控服务。

## 4. 网络库对比与准入条件

版本来自核查日 GitHub 官方 latest-release API，日期统一写 UTC 发布日；稳定 tag 的 manifest 和许可证已读取。发布/HEAD 活动只作维护信号，不代表质量保证。未在项目安装、resolve、构建候选；“静态匹配”与“Swift 6 language mode/严格并发集成已通过”不同。

| 方案 | 精确版本、平台/工具链、许可及依赖 | 可替代范围 | 本项目决策 |
|---|---|---|---|
| Foundation URLSession | 随Apple SDK，macOS 14覆盖本轮所需API；无SPM外包，遵循SDK条款 | async请求、上传、流式接收、下载、缓存策略、delegate、metrics | **首选并继续使用**；优先消除现有三条网络路径策略不一致 |
| Alamofire | **5.12.2，2026-09-10 UTC**，MIT、SPM；此tag根manifest为tools6.4/macOS12，但另有 `Package@swift-6.2.swift`（以及6.0/6.1等），6.2变体为tools6.2、macOS10.13、language mode `.v5`；未声明其他包依赖 | 参数编码、response validation、upload/download/进度、interceptor/retrier、事件监控等；可替换部分transport配套 | **条件候选，当前不全量迁移**。本机文档记录Swift6.2.1，应核对实际采用的版本化manifest；不能只读根文件就判不兼容，也不能把可读manifest等同Swift6模式已验收 |
| Moya | **15.0.3，2022-08-12**，MIT、tools5.3、macOS10.12、SPM；核心Moya依赖Alamofire；manifest另声明ReactiveSwift/RxSwift供可选products使用 | TargetType、endpoint映射、plugins、stub；较少手写URLRequest组织 | **暂不采用**。当前已有类型化HubAPIClient、HubAPI协议和fake；仍要写Target、response映射及async适配。不能把可选响应式products说成所有代码都会被链接，也需计入SPM解析/维护面 |
| Swift OpenAPI Generator | **1.14.4，2026-11-05**，Apache-2.0、tools6.2、生成器运行macOS10.15+；构建工具依赖Algorithms、OpenAPIKit、Yams、ArgumentParser等 | 根据OpenAPI文档生成类型、client接口与序列化/路由样板 | **契约先行的中期候选**。构建依赖不等于全部随App链接；首要成本是正式规格与现有DTO语义对齐，不是执行插件 |
| Swift OpenAPI Runtime | **1.13.4，2026-11-03**，Apache-2.0、tools6.2、macOS10.15+；依赖swift-http-types | 生成代码共用的HTTP body/转换/middleware接口 | 与Generator配套，不是单独替换HTTPTransport的便捷网络库；版本组合需锁定验证 |
| Swift OpenAPI URLSession | **1.4.0，2026-10-22**，Apache-2.0、tools6.1、macOS10.15+；运行目标依赖Runtime、HTTPTypes、Collections/Deque；NIO为测试依赖 | 给生成client提供URLSession transport | 若选codegen采用它并注入自定义session配置，仍保留无缓存/鉴权隔离；不用默认配置推定满足项目约束 |

Alamofire 已有成熟重试与验证接口，能减少相关样板，但其通用 RetryPolicy 的方法/状态范围不等于本项目业务可重放范围。[官方 RequestInterceptor](https://alamofire.github.io/Alamofire/Protocols/RequestInterceptor.html)。默认响应日志或cURL描述也不能直接开启，必须去掉PAT、正文与预签名URL信息。

候选精确来源：Alamofire [release](https://github.com/Alamofire/Alamofire/releases/tag/5.12.2)、[6.2 manifest](https://github.com/Alamofire/Alamofire/blob/5.12.2/Package%40swift-6.2.swift)、[根manifest](https://github.com/Alamofire/Alamofire/blob/5.12.2/Package.swift)、[LICENSE](https://github.com/Alamofire/Alamofire/blob/5.12.2/LICENSE)；Moya [release](https://github.com/Moya/Moya/releases/tag/15.0.3)、[manifest](https://github.com/Moya/Moya/blob/15.0.3/Package.swift)、[License](https://github.com/Moya/Moya/blob/15.0.3/License.md)；Generator [release](https://github.com/apple/swift-openapi-generator/releases/tag/1.14.4)、[manifest](https://github.com/apple/swift-openapi-generator/blob/1.14.4/Package.swift)、[LICENSE](https://github.com/apple/swift-openapi-generator/blob/1.14.4/LICENSE.txt)；Runtime [release](https://github.com/apple/swift-openapi-runtime/releases/tag/1.13.4)、[manifest](https://github.com/apple/swift-openapi-runtime/blob/1.13.4/Package.swift)；URLSession transport [release](https://github.com/apple/swift-openapi-urlsession/releases/tag/1.4.0)、[manifest](https://github.com/apple/swift-openapi-urlsession/blob/1.4.0/Package.swift)。

另外筛过 [Get](https://github.com/kean/Get)（轻量async Web API client）和 [Nuke](https://github.com/kean/Nuke)（图片加载）：Get与当前client功能重叠，Nuke不匹配现有以正文/文件包为主的界面，均不进入首轮引入名单。这两项的latest API请求遇到匿名限流，未继续重试，**未形成精确版本准入结论**，不能按上表已核验程度对待。

当前也没有Kingfisher/第三方Reachability接线需求；未对它们进行版本级选型，不把“未引入图片/可达性库”当作遗漏缺陷。系统路径状态只适合辅助提示，服务是否可用仍以实际请求结果为准。[Apple NWPathMonitor](https://developer.apple.com/documentation/network/nwpathmonitor)

## 5. 建议推进方式与验收

第一批做 **N-02/03/04/05/12/13** 的小范围统一，估算合计约3–5人日（共享下载与错误适配，不是逐项相加）。统一的是基础传输策略与可注入性，不是将Hub API和GitHub业务合并。第二批处理任务取消、Clock注入与只读重试策略，再按真实需求决定Alamofire/codegen；没有已确认需求时不增加multipart、图片pipeline或另一套响应式网络架构。

后续验收至少包括：

- 三条网络路径的cache/Cookie/凭据策略一致可解释；Hub PAT仅给Hub服务，外部对象下载与GitHub导入不附带它。
- 大小上限按读取中的实际字节执行；缺Content-Length、错误Content-Length、chunked、长时间无数据、取消、错误摘要均覆盖；有界读取不能把所有内容先收进Data。
- 取消能传至底层任务，UI不会将取消计作成功或弹通用未知失败；requestID旧结果保护保留。
- GET的超时/429/503与mutation的不确定提交结果分开；begin/receipt重试复用稳定body/key且不重做本地文件写入。
- 下载票据到期、重定向、摘要不符及新旧计划切换均有明确结果；重取票据不意味着重新授权旧计划。
- 保留显式null、未知enum、十进制字符串和错误码的跨语言fixture；codegen/Moya映射必须通过这些约束，而不是改fixture迁就生成器。
- 在macOS14与当前开发系统、项目Swift语言配置下构建并验证；此次资料检查未完成上述集成验收。

## 6. 证据限制

Context7一次resolve返回 `fetch failed`，已回退到Apple官方Markdown文档、上游tag源码和发行记录。本轮五个主候选的官方API元数据请求成功；Get/Nuke请求遭匿名API限流后停止，未使用缓存搜索摘要补版本。最新发行时间按API `published_at`，可能与维护者release正文的本地日期相差一天；稳定tag与HEAD分开记录。未对真实网络环境、候选编译、严格并发、包体积或性能作通过性结论。
