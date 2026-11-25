# macOS 本机只读资产盘点验证

日期：2026-11-25。范围：AgentHubCore 的本机事实模型、有限目录只读发现和共享快照；GUI、凭据及发行验收另见对应记录。本文把已实现、自动化和真实目录验证分别记录。

后续产品纠正：build 7 的本机入口默认读取已知 Agent 位置和已有本机记录，不再要求先打开目录选择器。发现设置只用于补充自定义位置、授权外部链接目标或调整既有范围；不能用它作为已有资产列表的前置门槛。

## 已实现

- 新增 `LocalInventory.swift`：本机 profile、项目上下文、原生输入目录 catalog、资产、实体实例、读取入口、扫描覆盖和历史记录模型。资产与 Agent 投影来自同一个不可变 `LocalInventorySnapshot`；服务端 Binding、assetId 和订阅不参与实体生成或安装计数。
- 新增 `LocalInventoryReader.swift`：独立 `ReadOnlyInventoryAuthorization` 与只读 reader。授权只能授予资产根或必要配置文件，拒绝整个 Home 和 `/`；这个类型不能转换为部署上下文。现有 `AgentDiscovery`、`RealAgentGuard` 和正式 `DeploymentCore.apply` 没有被放宽。
- 文件访问通过 `openat`/`fstatat(AT_SYMLINK_NOFOLLOW)`、逐组件 `O_NOFOLLOW` 和文件身份检查完成。链接逐跳检查循环、最大跳数和授权范围；越界目标没有额外授权时不读取。只读普通文件，FIFO、socket、设备不作为元数据打开。读取前后核对文件身份、长度和时间戳。
- Skill 包遇到 `SKILL.md` 就停止资产递归；scripts/references/嵌套示例仍属于该包。只读取元数据，包内文件清单仅列相对名称，不执行内容、不默认摘要整包，包内软链接不递归遍历。解析失败保留包与诊断，不强迫用户文件符合发布方言。
- 共享关系依赖本轮实际文件系统身份和授权链接解析；同名、同摘要及独立副本不合并，不由此建立所有权。同一个实体保留每个 profile/context 的入口。
- 只识别原生 commands、具有可识别条件 frontmatter 的 Rule 和 `tui.presets.<digit>` 模板槽。不将整个 config.toml 算作 Prompt，不将 `AGENTS.md`/`CLAUDE.md`/`GEMINI.md` 算作条件 Rule。Claude rules 中没有可识别 paths 的配置、Grok 嵌套命令入口保留为待确认 exposure，不计已确认原生资产。
- Antigravity 全局 `.agents/skills` 不是默认读取来源；仅由必要 `skills.json` 的 `entries[].path` 引用生成该关系，目标仍需独立授权。Grok 的 `skills.paths`、ignore、disabled 及 `compat` 声明可只读解释，CLI 环境和远端覆盖未知时仍标未知。
- 扫描默认每根 10,000 节点、单元数据 1 MiB、整轮元数据 32 MiB、每根 10 秒、链接 32 跳，支持取消。超限/权限失败/取消保留上轮条目并标过期，过期项不进入本轮确认数量；完整扫描才可以判定删除。切换视角不触发第二次发现。
- `InventoryScanProgress` 按每根开始/完成报告 generation、rootID、phase、completed/total 和 coverage，包含显式历史清单文件；没有名称、路径和正文。回调在只读 worker 运行，GUI 依据 generation 在 MainActor 接收，迟到事件不能覆盖新扫描。
- 可选历史清单必须由调用者提供精确文件和授权。旧 `InstallRecord` 缺少 service/account/device/assetId 和可认证 owner→Binding 映射，故只能显示“存在历史管理记录／归属未验证”；不产生可信云端关联。无法唯一解释 profile/project 的 logicalRoot 不映射；损坏或未授权清单不会隐藏独立发现的资产，缺失历史单列且不计安装。
- 新增 `InventoryStartupCatalog.make(home:applicationSupport:profiles:projects:checkouts:)`：默认从传入 home 的 `Library/Application Support/AgentHub` 读取精确自有 `checkouts.json` 与 `install-manifest.json`，合并已保存的 profile/项目定位，返回标准输入根、已映射项目、历史来源和诊断。注入临时 home 时所有默认定位都留在临时 home，不回落真实用户状态。没有登录或目录选择也能建立本机只读清单。
- 启动不搜索 Application Support 子树、不读取 fixture/debug-sandbox 清单、不把 `installations.json` 设备身份或云端绑定当资产事实。未知版本、损坏映射、非绝对目录和全盘/Home 项目定位产生诊断。用户可控的状态软链接同样不能自动扩大读取范围。
- 已有安装历史可先以 `roots: []`、精确 `managementSources` 返回快照，随后后台核验已知根。此阶段实例数为 0，记录不会冒充已安装。未知/歧义/不安全历史定位保留 `unconfirmed` 记录，入口指向清单文件，显示受限长度历史定位，不构造或打开其任意路径。

## 自动化

专项命令（独立 scratch，不与其他工作包共用构建目录）：

```sh
swift test --package-path swift/AgentHubCore --scratch-path /tmp/agent-hub-inventory-build --skip-update --filter LocalInventoryTests
```

基础 inventory 28 个专项场景已通过，其中默认 27 个自动化，1 个显式开启的实机只读场景默认跳过。覆盖无 Hub 记录、包聚合/中文 description、共享入口与独立副本、profile/项目隔离、断链/循环/越界链接、元数据软链接/损坏、权限失败、取消/预算、完整刷新删除、原生命令/Rule/preset、manifest 引用、历史清单损坏/归属不明/缺失、歧义映射，以及新增只读授权不能解除真实目录部署守卫。

后续新增 startup 9 项，与 inventory 合计 **37 项显式 live 运行全部通过，0 失败**。默认不打开实机读取时，两项 live 测试跳过。新增覆盖首次默认已知根、已有项目映射直接发现、损坏/未知/非法映射、保存 profile/项目合并、精确自有安装历史先返回且不虚增计数、未知历史保留、不自动载入调试沙盒，以及自有状态软链接目标不自动授权。

```sh
AGENT_HUB_LIVE_INVENTORY=1 swift test --package-path swift/AgentHubCore --scratch-path /tmp/agent-hub-inventory-build --skip-update --filter 'InventoryStartupCatalogTests|LocalInventoryTests'
```

进度完善前的全量回归均通过：Core 188 项、3 项显式实机测试默认跳过；FileBackend 25 项；CLI 25 项，均 0 失败。Core 保留 `testProductEntryRefusesClosedGateWithoutWriting` 等正式 apply 拒绝测试，CLI 保留产品部署入口拒绝，FileBackend 在临时 APFS 根验证 nofollow、exclusive-create、恢复日志与冲突检测。最终进度、竞态和授权边界修复后重新运行 inventory 专项 28 项（包含显式开启的实机读取），0 失败。不能把这些测试声称为发行应用 UI 或真实 Agent 运行验收。

最后新增 8 个确定性场景以内部测试 seam 在“目录已列出／元数据即将打开”制造变化：Skill 元数据消失、已列包消失、command 替换 inode 都标 `changedDuringScan` 和部分结果，不误判为完整扫描或已删除；旧实体保留 stale。preset 到达预算时保留本轮已观察槽，未观察槽保留 stale，并保持 `limitReached` 类别。历史清单取消保留 `canceled` 分类。进度验证包括每根顺序、完整 completed/total、同一 generation、取消和历史清单。

授权边界回归进一步证明：`~/.claude/skills` 的用户可控父目录若是指向其他私有位置的软链接，不会因初始化授权时 realpath 而默许目标。仅核实过的 macOS `/var`、`/tmp`、`/etc` 系统别名规范为 `/private/...`；其他每一跳都需目标范围独立授权。临时根测试证明目标无授权时拒绝、独立授权后可只读发现。

全量命令：

```sh
swift test --package-path swift/AgentHubCore --scratch-path /tmp/agent-hub-inventory-build --skip-update
swift test --package-path swift/FileBackend --scratch-path /tmp/agent-hub-filebackend-validation --skip-update
swift test --package-path swift/AgentHubCLI --scratch-path /tmp/agent-hub-cli-validation --skip-update
```

本机临时日志分别为 `/tmp/agent-hub-core-inventory-validation.log`、`/tmp/agent-hub-filebackend-validation.log`、`/tmp/agent-hub-cli-validation.log`；最后 28 项及实机聚合记录在 `/tmp/agent-hub-inventory-progress-validation.log`。不把临时目录当作提交交付物。

启动补齐的 37 项通过及真实启动聚合记录在 `/tmp/agent-hub-inventory-startup-live-validation.log`；未开启实机的前一轮 startup+inventory 36 项（新增 live-startup 测试前）1 项跳过、0 失败，见 `/tmp/agent-hub-inventory-startup-validation.log`。

## 真实本机有限目录读取

用户本轮明确授权本机只读 inventory 后，运行：

```sh
AGENT_HUB_LIVE_INVENTORY=1 swift test --package-path swift/AgentHubCore --scratch-path /tmp/agent-hub-inventory-build --skip-update --filter LocalInventoryTests
```

本次只使用 catalog 的 18 个已知资产目录/必要配置来源，未给外部链接额外目标授权，未扫描 Home 全树、会话记录或任意磁盘目录，未创建、修改或删除真实用户资产。输出只包含以下聚合数，不输出本机资产名称、路径、正文或全量结果，不向服务器上传。

| 本轮观测 | 结果 |
|---|---:|
| profiles | 4 |
| 已确认实体 / 资产 | 28 / 28 |
| 读取候选入口 | 91 |
| 具有多个 profile 候选入口的共享实体 | 19 |
| 同名但独立实体的组数 | 7 |
| 因越界目标未授权而待确认的入口 | 38 |
| 完整 / 部分根 | 12 / 6 |
| metadataInvalid / missing / unauthorized 诊断 | 41 / 8 / 38 |
| 本次执行 Agent 的运行验证 | 0 |

重复观察得到同样聚合值；数量是本次有限授权根的观测，**不是全机完整安装总数，也不是 91 个入口全部运行可用**。已确认文件位置与物理共享关系可读；profile 版本、运行配置、权限外目标及加载优先级没有被猜测为可用。没有读取不可读旧凭据或更改用户文件来凑样本。

新增真实 startup 验证直接调用默认 `InventoryStartupCatalog.make()`，未经过目录选择器：4 profiles、18 个已知根、0 个 startup 诊断；后台确认 28 个实例，覆盖仍为 12 完整/6 部分。当前本机精确自有位置核对结果为 `installations.json` 存在，`checkouts.json`、`install-manifest.json`、`journal.json` 不存在，所以当前自动历史来源/项目映射/快速历史行均为 0。这不是空目录门槛：标准根内真实资产仍自动列出。没有伪造历史项或拿云端绑定补齐。

代码事实同时核实：正式 `DeploymentCore.apply` 和 CLI 产品入口保持不写盘；当前 GUI 唯一写入 `InstallManifest` 的路径属于 `debug-sandbox/.../state` 实验调用。该位置没有被加入启动 catalog，不能将其输出宣称真实 Agent 已安装。

build 7 的 GUI/model 接线仅做只读代码复核：默认根、build 6 空门槛迁移、显式关闭持久化、新映射/清单刷新、records-first 不计安装、unmatched 历史主列表及独立发现计数均有对应逻辑。此代码复核不等于 GUI 实机交互验收。

## 未验证与边界

- 实机只读测试运行的是 Core 代码；安装应用中的授权交互、双向导航、键盘/读屏、复制路径和 Finder 定位须由集成验收另行记录。
- 用户现有 profile 的准确二进制版本、Grok CLI 环境/远端覆盖、项目信任、覆盖顺序、Agent 是否实际执行或加载资产均未通过本测试验证。未知值保留 unknown，runtimeVerified 为 false。
- 条件 Rule 识别对支持的 frontmatter 形态采取保守判断。原生无条件 instructions、未知/遗留模板和其他未能可靠识别的形式不计入条件 Rule 安装数；不声称发现了所有插件、企业策略、临时命令行来源。
- 不可读或越界目标需用户另行选择授权；没有沿链接自动扩大授权范围。没有创建受管/其他工具资产或真实断链来改变用户目录；这些组合的可控样本由临时目录自动化覆盖。
- 旧 manifest 无账户归属证据，因此本次不声称已有历史项归属于当前 Hub 账户，也没有新增可信云端资产 ID。没有本机文件的云端绑定不会因此进入本机计数。
- 没有在 macOS 14 最低系统、其他磁盘格式、网络文件系统或持续恶意并发改写环境完成真实验收。

## build 8 响应性补齐与索引

用户反馈偶发卡顿后，Core 审计确认：`InventoryStartupCatalog.make` 是同步文件读取/解析接口，GUI 必须把整个调用移到后台，不应在 MainActor 的初始化或刷新中执行；本轮 GUI 异步化、迟到结果防护和安装验收见总记录。Core 的 `reader.scan` 已使用 `Task.detached(.utility)`，不在 UI actor 内做扫描。没有为测试卡顿请求或使用屏幕/辅助功能权限。

Core 补齐以下可测边界：

- 同一根的时间预算覆盖逐组件打开、每轮目录读取、元数据逐块读取前后，以及 Skill/Markdown/TOML/JSON 解析后。慢调用返回时如果已超过预算，结果为 `limitReached`，不继续宣称完整扫描；此前未重新确认的实例仍是 stale，不虚增本轮数量。
- 精确自有状态文件也使用 10 秒协作读取预算。原有 1 MiB 单文件、32 MiB 总元数据、根节点/深度预算、FIFO/socket/device 排除和授权边界均保留。
- 用内部测试 seam 暂停后台 metadata reader，测试的 MainActor continuation 仍可执行，随后取消并释放 worker，结果为 canceled/stale。另以慢读取块和 100 项目录分别验证超时、枚举超限不冒充空且完整清单。
- 授权目录的最长前缀只在构造时排序一次；每次文件打开不再重复排序所有授权根，匹配语义不变。

这些是**协作预算**：已经进入内核的 `open`、`fstat`、`readdir`、`read` 不能被 Swift `Task.cancel` 硬中断，单次库解析也不能被强制抢占。因此不承诺卡住的网络文件系统在 10 秒内返回；保证这些调用留在后台，并在调用返回后检查取消/预算。没有把模拟慢读通过说成所有真实卡顿原因均已定位。

新增独立 `LocalInventoryIndex(snapshot:)`，在后台一次遍历资产、实例和入口，提供 assetsByID、instancesByID、instancesByAsset、exposuresByInstance、exposuresByAsset、exposuresByProfile、confirmedInstanceIDs、duplicateAssetIDs 和 sources。GUI 可随快照一次发布该索引，避免每个列表行及扫描进度变化时重复全量过滤。索引不读取/摘要资产正文，不依赖服务器 ID，不合并同名或独立副本；重复提示只按同类型、原始 UTF-8 名称标候选。sources 保留首次出现顺序。

最新专项为 reader 31 + startup 9 + index 5，共 **45 项**：默认运行 2 个实机用例跳过、0 失败；显式 `AGENT_HUB_LIVE_INVENTORY=1` 运行 **45/45 全部通过**。5 个索引用例覆盖同实体多 Agent 入口、独立同名副本/类型隔离、过期与未解析入口、同资产多位置与来源顺序、Unicode 身份边界。实机聚合仍为 28 实例、91 候选入口、19 个共享实体、7 组同名独立实体、12 完整/6 部分根；当前仍无自有安装清单及项目映射，没有修改用户资产来凑测试。

```sh
AGENT_HUB_LIVE_INVENTORY=1 swift test --package-path swift/AgentHubCore --scratch-path /tmp/agent-hub-inventory-build --skip-update --filter 'InventoryStartupCatalogTests|LocalInventoryTests|LocalInventoryIndexTests'
```

本机证据：`/tmp/agent-hub-inventory-responsiveness-validation.log`、`/tmp/agent-hub-inventory-index-validation.log`、`/tmp/agent-hub-inventory-index-live-validation.log`。这些结果验证 Core、测试中的 UI actor 响应和有限真实目录读取，不替代发行 App 的真实交互卡顿验收。

最终 build 6 集成后的 Core 全量复验：196 项，193 通过、3 个 opt-in 默认跳过、0 失败，日志 `/tmp/agenthub-core-final6.log`。三个 opt-in（真实专用 Keychain、跨进程 Keychain、真实只读发现）均在本轮独立显式执行过；原生界面与真实账户验收仍按总记录保持未验。

build 7 完整 Core 回归：205 项，201 通过、4 个 opt-in 默认跳过、0 失败，日志 `/tmp/agenthub-core-tests-build7.log`。新增默认启动盘点的 live 专项已单独显式通过；完整 GUI model 套件结果见总实施记录。
