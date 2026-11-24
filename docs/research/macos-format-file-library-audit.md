# macOS 格式、文件与进程能力深度复用盘点

时点说明：这是 2026-11-23 的盘点快照。下文行号和「未实施」对应当时的树。服务端与 RR 交付已落地，见 [交付汇总](../implementation/macos-reuse-result.md)。Sparkle（RR-16）与 Helper/通知（RR-17）仍未做。

核查日期：2026-11-23。范围：当前 Swift/macOS 源码、官方框架文档及候选包的稳定 tag。只做源码与资料盘点，未安装依赖、构建候选、跑性能实验或操作真实配置。本文的人日为单名熟悉代码的 Swift 工程师估算，含局部适配与回归，不是工期承诺。

## 结论

本领域最明确的遗漏首先是**本项目已有实现没有完全收敛复用**：UI 还保留 Core API 未完成时期的编辑和 frontmatter 回退；Core 与 Contract 各维护一份 owner-set canonical 算法。优先收敛这两类重复，比先引入通用解析包更直接。

外部能力方面，**CryptoKit 的增量 SHA-256 应用于现有文件摘要路径**，可避免“整文件读入 Data 再 hash”；**建议优先验证成熟 TOML 解析器能否进入配置编辑的验证链路**，避免把手写逐行识别误当作完整 TOML 解析。当前受限补丁仍可对无法处理的语法明确拒绝，不因本报告直接强制引入某个包。Yams 值得验证，但需要保留当前受限 frontmatter 方言的检查，不应把接受任意 YAML 当成无条件升级。

当前生产源码没有 ZIP 解包或启动子进程的实现，不能将 ZIPFoundation、Apple Archive、swift-subprocess 的缺席一概算作“该复用却没复用”。它们是将来需求成立后的候选。FileBackend 的 dirfd、身份复核、排他发布和 journal 则应继续保留；通用文件 API 不是等价替代。

## 1. 审阅范围与边界

路径均相对仓库根目录，行号对应本次工作区，不代表已提交版本。未读取用户 Keychain、真实 Agent 配置或服务凭据。

| 文件/范围 | 审阅内容 | 覆盖程度与边界 |
|---|---|---|
| `swift/AgentHubCore/Sources/AgentHubCore/SkillPackage.swift`（1175 行） | 导入模型、限额、目录读取、编辑 API、frontmatter 全部解析辅助、MIME 推断 | 阅读公开入口及解析/目录读取的完整相关实现；GitHub HTTP 行为交由网络专项 |
| `apps/macos/Sources/AgentHubUI/SkillPackageEditing.swift`（563 行） | Core 调用、字符串判断回退、编辑副本、路径/限额验证、第二套 frontmatter parser | 阅读入口、回退及 parser 结构与关键解析分支；不把整文件均计为可删除 |
| `swift/AgentHubCore/Sources/AgentHubCore/PresetEditor.swift`（307 行） | snapshot/update/restore、逐行 table/key 定位、引号转义 | 全文件阅读；重点为 TOML 语义与保留非托管内容的边界 |
| `swift/AgentHubCore/Sources/AgentHubCore/SkillsManifestEditor.swift`（87 行） | JSON 保留未知键、entries 添加/移除、路径词法归一化 | 全文件阅读；不将格式重排与 JSON 语义丢失混为一谈 |
| `swift/AgentHubCore/Sources/AgentHubCore/Discovery.swift`（303 行） | root 布局/身份、lstat、不跟随链接、扫描和摘要 | 阅读布局/身份与全部扫描/读取入口；没有生产 CLI 探测进程 |
| `swift/AgentHubCore/Sources/AgentHubCore/Support.swift`（258 行） | CryptoKit、时间、路径、原子状态文件和 flock | 全文件阅读；状态存储的领域模型由基础设施专项补充 |
| `swift/AgentHubCore/Sources/AgentHubCore/OwnerSetCanonical.swift`（72 行） | UTF-16 排序、JSON 字符串转义和摘要 | 全文件，与 Contract 版本逐项对照 |
| `swift/AgentHubCore/Sources/AgentHubCore/OwnershipStore.swift`（244 行） | baseline/preimage/pending 的 Codable 与 AtomicStateFile 调用 | 阅读存取及序列化控制点；不把替换数据库当作本领域结论 |
| `swift/AgentHubContract/Sources/AgentHubContract/Decoding.swift`、`Primitives.swift`、`Dispatch.swift`、`OwnerSetDigest.swift` | required/null/unknown enum、原始标量验证、JSONValue、canonical 与 fixture dispatch | 阅读相关实现；Content/Deployment/Encoding/Resources 仅抽查 Codable 入口、owner-set 校验和编码风格，没有声称逐行审完所有模型 |
| `swift/FileBackend/Sources/FileBackend/{POSIX,AnchoredRoot,Advance,Models,Probes}.swift` | openat/dirfd、路径限制、hashFile、readAll、日志、冲突与恢复 | 阅读 syscall 封装及关键安全/读写/发布/恢复控制点；没有重跑探针或认证文件系统保证 |
| `swift/*/Sources`、`apps/macos/Sources` 的搜索 | `Process(`、`executableURL`、ZIP/Archive/tar、SHA256、JSONSerialization、未实现字符串 | 未发现生产进程启动或 ZIP 处理；测试内 Process 不作为产品层重造轮子 |

## 2. 源码逐项决策表

分类：**应收敛**＝已有内部能力应统一调用；**应复用**＝已有明确职责可交给成熟底座；**候选验证**＝需求/语义约束须先证明；**已复用**＝继续使用；**保留业务实现**＝组件不能承接核心语义；**暂不需要**＝当前没有对应产品职责。

| ID / 分类 | 源码证据与当前行为 | 推荐及能省掉的工作 | 必须保留／迁移风险 | 优先级、估算与验收 |
|---|---|---|---|---|
| F-01 **应收敛** | `SkillPackageEditing.swift:7–12,33–88,110–217,240起`：Core parser 返回特定错误文字才调用 UI parser；编辑 API 抛 transport 消息含 `not implemented` 才走 UI 回退。Core `SkillPackage.swift:354–393,395–497` 已有实际实现，生产 Core 未发现这些占位抛错 | 统一到 `SkillFrontmatterParser` / `SkillPackageEditor`，删除经确认已不可达的兼容回退；减少第二套 parser、编辑、路径及限额逻辑的维护 | 不能直接删除 UI 的展示诊断和 `issues` 业务检查。两套实现的路径/替换验证并不完全相同，应先决定 Core 的最终契约，再迁移测试；不能把删除回退等同修复全部验证缺口 | P0，1–2 人日。对照 frontmatter、增删改、可执行位、大小/路径错误；移除字符串探测并确认 UI 只调用 Core |
| F-02 **应收敛** | Core `OwnerSetCanonical.swift:28–71` 与 Contract `OwnerSetDigest.swift:5–61` 同时维护 UTF-16 比较、JSON 字符串转义和 LF 拼接；`DeploymentCore.swift:286–294` 与 Contract `Deployment.swift:231` 分别计算 | 在低层 Contract 暴露稳定的 canonical facade，Core 映射成员后复用；减少两份协议算法漂移 | Contract 当前 helper 为 internal，需要设计 API；不改变 wire shape、不改成 locale 排序、Unicode 规范化或任意 JSONEncoder 输出；不要为此新增另一层相互依赖 | P0，0.5–1.5 人日。沿用跨语言 fixture，并加 supplementary Unicode、控制字符、斜杠、重排成员、generation/revision/semantics 变化 |
| F-03 **应复用** | `Discovery.swift:257–268,286–302` 先将文件完整读入 Data 再 SHA；FileBackend `AnchoredRoot.swift:569–573,1124起` 同样 `FileDigest.sha256(readAll(fd))`。扫描条数限额不等于单文件字节上限 | 利用已引入的 CryptoKit `SHA256.update` / `finalize` 做增量摘要；共享适合各层的 fd 摘要 helper，省掉为 hash 暂存整文件的内存成本 | 保留 descriptor 生命周期、EINTR、O_NOFOLLOW、身份与调用方限额；不把 fd 读取换成按路径重开。内容确实需要返回 Data 时保留读取；不是把所有 readAll 都替换 | P1，1–2 人日。分块边界、空文件、读错、较大文件内存、摘要一致及并发外写现有语义。未实测性能收益 |
| F-04 **应验证复用** | `PresetEditor.swift:98–135,240–292` 用 section/header 和 `=` 扫描、仅双引号字符串与小部分转义模拟 TOML 语义；不是完整 TOML parser | 首选验证 TOMLDecoder 作输入/输出语义校验，或 TOMLKit 解析验证；让成熟解析器负责完整语法/重复定义诊断，减少继续扩写手工 TOML 语法的压力 | 不可整文件 decode/encode 覆盖：必须保留不受管键、注释和原有布局。现 patch 定位仍需处理明确支持的子集，遇多行/quoted-key/inline-table 等无法安全定位的合法形式应拒绝；只有解析验证并不证明 patch 位置正确 | P1，2–4 人日验证及受限补丁接线。前后 parse；只修改目标 slot 两键；覆盖注释、转义、多行、quoted/dotted keys、重复表/键、非托管段落字节保留与恢复 |
| F-05 **候选验证** | Core `SkillPackage.swift:799–1175` 自写 frontmatter 语法、scalar/string/list/block 支持；对 CR/NUL、重复键、部分 flow/tag/alias 及非预期类型做限制。UI 尚有第二套 | 将 Yams 作为 lexer/parser 候选，只解析 head，继续产出 `SkillFrontmatter`；可省掉通用 YAML 引号、block、结构解析和语法错误定位代码 | 本项目接受的是受限方言。不得直接 `load` 成 Any 后接受全部 YAML，或任意重编码正文。需保留重复键、文档数、键/类型、原始语法禁用、资源上限与原始 body；Node 已解析并折叠 alias 后未必能还原原始语法，必须核查如何在适当阶段拒绝 | P2，2–4 人日语义对照；迁移另估。先完成 F-01，只保留一个权威 parser；旧合法/非法语料全跑，YAML1.1/1.2布尔、tag/anchor/merge、Unicode、block chomp 是门槛 |
| F-06 **应收敛／系统候选** | UI `SkillPackageEditing.swift:91–101` 与 Core `SkillPackage.swift:590–607` 各维护扩展名到 MIME 的 switch，UI 这份仅供回退使用 | F-01 后移除回退的 MIME 副本；如新增文件类型需要自动识别，再使用系统 UTType 的 `preferredMIMEType` 作 fallback | 现有明确 MIME 可能是业务契约，不因操作系统数据库返回不同别名就改变上传内容；未知类型的“text/plain”与允许二进制是独立决定 | P2，0.25–0.5 人日清理，UTType扩展另估。跨系统输出、未知扩展名、已有md/sh/py/js/json的固定值 |
| F-07 **已复用** | `SkillsManifestEditor.swift:51–85` 已用 Foundation JSONSerialization，保留未知对象键后只改 entries，输出 sortedKeys；`OwnershipStore.swift:230–243` 用 JSONDecoder/Encoder | 保留 Foundation；没有必要引入 SwiftyJSON/通用 AnyCodable 来替代仅87行的领域操作 | entries 歧义、路径归一化、未知字段与基线恢复是业务；JSON 重排已存在，格式无损需求若新增需单独设计，JSON 库名称不会自动保证 | 保持现状；保格式需求成立后另估 |
| F-08 **保留业务实现** | Contract `Decoding.swift:18–121`、`Primitives.swift:7–160,225起`：请求拒未知字段/枚举、响应保留未知字符串、required-nullable、十进制字符串、路径与日期词法验证；外层实际使用 Codable | 保留 Codable 底座与这些适配；不以“字段多”作为换库理由；若用代码生成，必须证明全部契约能力 | 通用默认 Codable 合成/AnyCodable/UUID/Date 不能直接代替严格输入语义；尤其 Id版本限制、前导零、null与缺失、未知枚举保真和大整数不转number | 业务保留；与网络/OpenAPI专项协作评估生成能力，不在本轮承诺删掉手写协议 |
| F-09 **已复用／保留业务实现** | Core `Support.swift:5–47`、FileBackend `POSIX.swift:6–10`、Contract `OwnerSetDigest.swift` 已用 CryptoKit；HubTime 已用 ISO8601DateFormatter | 保留系统 CryptoKit/Foundation。F-02收敛canonical，F-03复用增量API；几行hex包装不用强行跨所有低层包提公共库 | `ContentDigest.preset/treeHashes` 的canonical字节是项目协议；自定义规范不是自己实现SHA-256。日期“是否接受”与Date“如何转换”不同，不能仅用宽松formatter替换Contract词法校验 | 保持现状；收敛与增量摘要成本见F-02/F-03 |
| F-10 **保留业务实现** | `Discovery.swift:200–303`、`SkillPackage.swift:619–707` 的明确root扫描、lstat、不跟随symlink、大小与文件数限制；FileBackend记录root/inode及父链 | Foundation已经承接目录列举；保留必要的fd/身份检查和领域策略，不引入通用Files库代替 | `URL.standardizedFileURL`/`resolvingSymlinksInPath`只是路径处理，不是访问授权或抗TOCTOU证明。列表扫描与部署读写的威胁模型也不同，不能用一个“统一便利文件API”抹平 | 保持现状；扫描性能优化按需另估 |
| F-11 **保留业务实现** | `Support.swift:131–208` 的AtomicStateFile、`:219–258` flock；FileBackend `AnchoredRoot.swift:692–797`、`Advance.swift` 的保全→复核→排他发布→恢复 | 保留POSIX底座与FileBackend协议；上层继续复用现有实现 | `Data.write(.atomic)`、FileManager.replaceItem、NSFileCoordinator、数据库事务都不提供该整套保证；actor只管进程内，不能替代flock。不要把“写文件代码多”当作应该引库的证据 | 保持现状；协议或平台变更需独立验证 |
| F-12 **暂不需要** | `SkillPackage.swift:166–216,251–294` 读取目录或GitHub tree/blob，文件逐项校验；生产源码未发现 ZIP/tar 解包 | 需要导入/导出ZIP时采用 ZIPFoundation；自有Apple Archive格式才评估Apple Archive，避免自写ZIP格式或shell解包 | 这是新增能力，不是当前自研替换。ZIP路径穿越、symlink、重复entry、压缩炸弹/解压总量及执行位要在隔离staging校验；归档库不能直接写入Agent目录，也不能替代FileBackend | 需求成立后另估，不安排本轮迁移 |
| F-13 **暂不需要** | `Discovery.swift` 当前只是文件发现，不执行Agent二进制；生产源码未发现 `Process()`，仅CLI/FileBackend测试使用 | 简单一次性版本探测可先用Foundation Process；需要长期异步stdin/stdout、取消/进程组再评估swift-subprocess | binary/home/PATH/允许参数/超时/输出限额/无交互策略由业务定义；用参数数组且不source用户shell。新进程库不创造目标CLI能力 | 探测需求成立再排1–2人日验证；本轮不加包、不更改测试工具 |

F-07、F-08、F-09、F-10、F-11为保留项，不是遗漏数量；F-12、F-13也不计为当前应修的缺口。F-01与F-06相互重叠，成本不可相加为承诺。

## 3. 候选库与系统组件核查

最新release/归档状态由本次GitHub官方API读取，固定tag的manifest与许可证另行读取；未仅依赖README的示例安装版本。所有仓库核查时均未归档。平台“资料相符”不代表已在本项目构建、并发检查或运行通过。

| 候选 / 基线 | 平台、工具链与依赖证据 | 维护与许可 | 本项目选型判断 |
|---|---|---|---|
| **Yams 6.2.2** | 基础manifest tools5.7；另有适用于Swift6工具链的`Package@swift-6.0.swift`。两个manifest均无显式platforms，不能凭空写出作者声明的最低macOS。SPM源码，内部CYaml/libyaml，无外部包依赖 | 2026-05-26发布；仓库push 2026-10-13。主体及libyaml均声明MIT；版本化Swift6 manifest是正向信号，仍未验证本项目严格并发接入 | YAML通用语法最贴合的候选；优先Node级解析再业务验证。当前受限方言先保留，完成兼容对照才替换 |
| **dduan/TOMLDecoder 0.4.5** | tools6.0，默认最低macOS10.15；纯Swift decoder，默认无外部包依赖。bench/docs/format环境开关会增加开发依赖；不是TOML writer/CST editor | 2026-07-11发布，仓库push同日；MIT。开启多项upcoming features；未做当前Swift6工具链验证 | TOML语义验证第一顺位候选；无法单独替代保格式的局部patch，不提供整文件无损修改保证 |
| **LebJe/TOMLKit 0.6.0** | Swift6.2工具链会选择`Package@swift-5.5.swift`；macOS10.15；CTOML/toml++、C++17，Checkit测试依赖，条件追加docc插件 | 2024-01-03发布，仓库push 2025-01-18；MIT，vendored toml++应单独保留声明。发布较旧是维护成本信号，不等于已弃用 | 支持parse/serialize，作为需要结构化修改的备选；**Swift的这个TOMLKit不是Python tomlkit，不能把名称当作注释/空白无损往返保证** |
| **ZIPFoundation 0.9.21** | 对Swift5.9–6.3应读`Package@swift-5.9.swift`：tools5.9、macOS10.13、Swift language versions含v5；另有6.4版manifest。Apple平台用Compression，含privacy resource；非Apple平台有zlib | 2026-11-21发布，push同日；MIT。源码SPM，版本化manifest不能忽略 | ZIP需求成立时优先采用；当前不引入。保留隔离解包、限额和落盘业务边界 |
| **swift-subprocess 1.0.2** | tools6.2、macOS13、显式Swift6 language mode，C shims；默认SubprocessFoundation trait；manifest解析依赖swift-system，但目标依赖仅非Apple平台，Apple侧用SDK System。Darwin还需要相应Xcode/SDK | 2026-10-16发布，push 2026-11-19；Apache-2.0。并发原生设计，有输入/输出流及输出限额能力 | 异步CLI探测/运行需求成立再采用；不能只凭本机Swift6.2.1而忽略Xcode/SDK要求，未构建验证 |
| **swift-crypto 5.1.2** | tools6.2，含Crypto/CryptoExtras、条件BoringSSL目标、swift-asn1依赖；Apple平台Crypto通常转系统CryptoKit | 2026-11-19发布，push 2026-11-23；Apache-2.0及vendored组件声明 | 当前macOS原生客户端已用CryptoKit，无需新增；未来Linux复用核心时再评估，不为几行hex包装引入跨平台包 |
| **Apple CryptoKit SHA256** | SDK系统框架，macOS10.15起；既有依赖，无SPM包 | Apple SDK条款；静态hash及增量update/finalize均有官方API | F-03直接可进入实现验证的系统底座 |
| **UniformTypeIdentifiers / UTType** | SDK系统框架，macOS11起，可按扩展名/标识/MIME查类型 | Apple SDK条款 | 扩展MIME发现时有用；先保留已有固定业务映射，避免系统数据库漂移影响契约 |
| **Apple Archive** | SDK系统框架，macOS11起，流式压缩和文件属性支持 | Apple SDK条款 | 自有archive格式候选；不是本项目ZIP互操作需求的等价答案，也不代替目录发布协议 |
| **Foundation Process / JSON / FileManager** | 系统SDK，无额外包；JSON/目录列举已经采用 | Apple SDK条款 | 继续复用；仅在真实能力缺口成立后再叠加专项包 |

维护push日期只表示仓库活动，可能包含文档/CI/分支变化，不代表稳定版功能或维护响应质量。许可证只记录上游声明；正式分发仍需按精确版本和实际链接的依赖整理notices。

## 4. 后续验证顺序与禁止误判

1. **先收敛内部重复（F-01/F-02）**：对照当前Core契约与UI行为；先保留公开入口和业务诊断，再删除旧兼容实现。不要一次清理时顺便扩展Skill/YAML接受范围。
2. **复用系统增量hash（F-03）**：以现有fd读循环接CryptoKit，记录峰值内存与摘要一致性；不能把所有内容读取改成hash-only。
3. **给TOML编辑补成熟解析验证（F-04）**：先验证固定tag及现有配置样例；分别验证输入合法、补丁命中正确、非托管部分保留和输出合法。遇不能可靠定位的语法应返回不支持，不能用成功parse掩盖错误patch。
4. **Yams单独做方言适配（F-05）**：至少覆盖现有CR/NUL限制、重复键、标量类型、block、引用与tag限制、文档数和内存上限；用相同语料比较Core旧parser与候选，记录每个差异是修正还是扩展需求。
5. **ZIP/进程待需求成熟再引入（F-12/F-13）**：没有现有自研代码就不能声称可删除几百行。引入这些包也不减少路径授权、能力发现、资源限制或部署恢复职责。

单独需要关注的保真约束：owner-set canonical要求JS UTF-16排序和固定JSON字符串字节；TOML只改托管slot；manifest需要保留未知语义；FileBackend所有权和inode检查不可被便利API绕过；协议大整数继续用十进制字符串。上述约束来自当前实现与冻结协议，不是某个库能默认提供的功能。

## 5. 官方来源与未验证项

- Yams：[6.2.2 release](https://github.com/jpsim/Yams/releases/tag/6.2.2)、[Swift6 manifest](https://github.com/jpsim/Yams/blob/6.2.2/Package%40swift-6.0.swift)、[Node/解析说明](https://github.com/jpsim/Yams/blob/6.2.2/README.md)、[Parser实现](https://github.com/jpsim/Yams/blob/6.2.2/Sources/Yams/Parser.swift)、[许可证](https://github.com/jpsim/Yams/blob/6.2.2/LICENSE)。
- TOMLDecoder：[0.4.5 release](https://github.com/dduan/TOMLDecoder/releases/tag/0.4.5)、[manifest](https://github.com/dduan/TOMLDecoder/blob/0.4.5/Package.swift)、[README](https://github.com/dduan/TOMLDecoder/blob/0.4.5/README.md)、[许可证](https://github.com/dduan/TOMLDecoder/blob/0.4.5/LICENSE.md)。
- TOMLKit：[0.6.0 release](https://github.com/LebJe/TOMLKit/releases/tag/0.6.0)、[版本化manifest](https://github.com/LebJe/TOMLKit/blob/0.6.0/Package%40swift-5.5.swift)、[README与vendored许可说明](https://github.com/LebJe/TOMLKit/blob/0.6.0/README.md)、[许可证](https://github.com/LebJe/TOMLKit/blob/0.6.0/LICENSE)。
- ZIPFoundation：[0.9.21 release](https://github.com/weichsel/ZIPFoundation/releases/tag/0.9.21)、[适用Swift6.2的manifest](https://github.com/weichsel/ZIPFoundation/blob/0.9.21/Package%40swift-5.9.swift)、[许可证](https://github.com/weichsel/ZIPFoundation/blob/0.9.21/LICENSE)。
- Subprocess：[1.0.2 release](https://github.com/swiftlang/swift-subprocess/releases/tag/1.0.2)、[manifest](https://github.com/swiftlang/swift-subprocess/blob/1.0.2/Package.swift)、[工具链/SDK与API说明](https://github.com/swiftlang/swift-subprocess/blob/1.0.2/README.md)、[许可证](https://github.com/swiftlang/swift-subprocess/blob/1.0.2/LICENSE)。
- Swift Crypto：[5.1.2 release](https://github.com/apple/swift-crypto/releases/tag/5.1.2)、[manifest](https://github.com/apple/swift-crypto/blob/5.1.2/Package.swift)、[README](https://github.com/apple/swift-crypto/blob/5.1.2/README.md)、[许可证](https://github.com/apple/swift-crypto/blob/5.1.2/LICENSE.txt)。
- Apple：[SHA256增量摘要](https://developer.apple.com/documentation/cryptokit/sha256)、[UTType](https://developer.apple.com/documentation/uniformtypeidentifiers/uttype-swift.struct)、[Apple Archive](https://developer.apple.com/documentation/applearchive)、[Process](https://developer.apple.com/documentation/foundation/process)。SDK最低系统信息取官方Markdown文档availability，不取搜索摘要。

Context7一次resolve返回`fetch failed`，已回退上游tag源码/许可证及Apple文档。没有为这些包安装依赖或验证构建，也没有断言所有Swift6严格并发/中文诊断/资源限额均已通过。实际采用时还需固定依赖解析结果，核查传递依赖和工具链，并复核上游是否已有新版本。
