# macOS 凭据与本机资产／Agent 双视角实施及安装记录

> 此记录描述 build 4–8 的凭据与只读盘点阶段。用户后续确认的真实安装／自动更新目标见[产品主线](../../../product-core-workflow.md)，后续 build 9 的[正式安装与自动更新记录](macos-core-installation-workflow.md)另记；本页的“无安装按钮／正式不落盘”不代表新目标的最终行为。


2026-11-25。依据：[需求](../../../macos-credentials-global-agents-requirements.md)、[技术方案](../../plans/macos-credentials-global-agents-plan.md)。开发机 macOS 15.6 / arm64、Xcode 26.1.1 / Swift 6.2.1，Node 22.22.1 / pnpm 10.30.3。实现、自动化、系统 API 实测与原生界面验收分别记录，未把构建成功当作真实账户登录或界面验收通过。

## 已实现的用户行为

- 启动进入“本机资产”，未登录仍能使用“本机资产”和“Agents”。原服务端资源库明确标为“云端资产库”，并保留云端项目、绑定、编辑、导入及部署入口的认证边界。
- build 7 按用户纠正取消前置目录向导：打开直接读取自有安装记录与已有项目映射，自动只读检查已知 Agent 资产目录／必要配置。已有记录先呈现，再后台核验；缺失或未定位记录直接出现在主列表独立分区，不计入已安装。自定义 Home／项目及额外链接目标在可选“发现设置”中添加；不会自动沿链接越界。仅保存定位、明确排除与设置，不保存资产正文或扫描数据库。
- 两视角使用一个进程生命周期的 LocalInventoryModel 和不可变 Core 快照。资产列表直接展示名称、类型、实体路径、关联 Agent／读取规则状态、范围、来源和异常；Agent 列表直接展示原生读取入口、实体位置、配置槽与来源范围。资产与 Agent 互跳使用 instanceID／exposureID，同一实例返回保留筛选；删除位置不会跳到同名副本。
- 刷新支持按根进度、取消、覆盖诊断与历史异常。部分扫描保留旧观察但标记待重新确认、不计入本轮已确认位置；越界目标保留待授权入口。Skill 包内 scripts／references 不额外计资产，详情可列包内相对文件名而不执行文件。复制路径及 Finder 定位区分入口与实体。
- 独立只读授权不持有部署写事务、不改变 RealAgentGuard、DeploymentCore.apply 或 CLI deploy apply。没有安装／卸载按钮；绑定与订阅不生成本机实例，也不更改本机计数。
- 打包应用采用 fileBased 系统 Keychain，保留 service/account、Debug/Release、epoch/version。保存失败仍可使用当前会话，设置中保留原始 OSStatus、后端和操作分类；显式重试复用同一 PAT。退出先禁用恢复，旧后端与不可读项不自动删除。详见[凭据记录](macos-credentials.md)。
- 云端补账户绑定列表、筛选／稳定分页、条件删除、创建幂等、订阅启停及目标／版本策略管理。创建成功而订阅失败只重试订阅；自动 Head 变化不改变原意图或幂等键；不确定 mutation 先 GET 确认。详见[云端记录](macos-cloud-bindings.md)。

## 核实后修正的方案

1. fileBased Security 查询不能同时 matchAll 与 returnData，真实测试返回 -50；改为先枚举属性／精确引用排除歧义，再精确读单项并复核身份。
2. 旧 InstallRecord 没有 service/account/device/assetId，也没有可信 owner→binding 映射。只显示“历史管理记录／归属未验证”，不把历史 owner、同名或摘要转成当前账户所有权。可定位的缺失历史单列，不进入已安装计数；歧义项目或 profile 定位不猜测。
3. 原资产元数据 PATCH／DELETE 不追加 sync，不能保证绑定列表过滤的 snapshotCursor 变化检测；改为在同事务追加 asset sync event。
4. Antigravity 全局共享目录须有 manifest 读取边，不因目录相同就增加 reader。Grok 兼容来源受配置、环境和远端覆盖影响，没有实际证据时保持 unknown。
5. 新 reader 对已列子项消失、元数据被替换、预算／取消、历史根分类补充明确结果；用户父目录软链接的外部目标仍需独立授权，仅校验并规范系统 /var、/tmp、/etc 别名。详见[Core 记录](macos-local-inventory.md)。

## 自动化结果

最终生产代码无新增依赖，既有中文 description 未加引号修复及其夹具／回归保持。

| 检查 | 结果 | 本机日志 |
|---|---|---|
| Compiler typecheck + tests | 48 通过，含中文 YAML／编译回归 | `/tmp/agenthub-compiler-tests.log` |
| DTO typecheck + tests | 149 通过，新增管理页／未知值／空订阅契约 | 专项详情见云端记录 |
| Swift Contract | 19 通过，共享 fixtures 解码 | 见云端记录 |
| Server typecheck + 全部显式无桶测试文件 | 19 文件、84 通过；明确排除 upload.integration.test.ts，真实隔离测试 PostgreSQL | `/tmp/agenthub-cloud-server-all.log` |
| Swift Core build 8 全套 | 217 项，213 通过、4 个显式 live 默认跳过、0 失败 | `/tmp/agenthub-core-tests-build8.log` |
| FileBackend | 25 通过 | 见 Core 记录 |
| Swift CLI | 25 通过，正式 apply 继续拒绝 | 见 Core 记录 |
| macOS build 8 全套 | 242 项，241 通过、1 个 LiveService 默认跳过、0 失败 | `/tmp/agenthub-macos-tests-build8.log` |
| 发行脚本 | 9 通过 | `/tmp/agenthub-release-tests.log` |
| git diff --check | 通过 | 本轮最终检查 |

Core inventory 最终专项 28 项包括：无 Hub 资产、共享实体／独立副本、项目／profile、断链／循环／越界、权限、损坏元数据、预算、取消、旧观察保留、精确进度、扫描中消失／替换、祖先链接授权、历史清单及部署边界。UI model 覆盖同快照、计数、原路径入口、双向定位及筛选恢复、重启重新发现、撤销授权拒绝迟到扫描、云端失败／退出不清本机事实；原生鼠标／键盘交互不在这些单测范围内。

## build 7 默认进入即可查看

用户指出 build 6 “先选目录”不符合直接查看本机资产／已有安装记录的入口目标。需求 R-D01 与方案 §5.2／5.5／6.3 已先修正，然后实施：

- 新增 Core InventoryStartupCatalog，只读取标准 Agent 位置、精确自有 checkouts／install-manifest 文件及已有本机映射，不搜调试沙盒或 fixture。
- build 6 首次未选择范围的空配置一次迁移为自动发现；新版明确关闭的入口保持关闭，不反复弹窗或重新启用。自定义配置／项目一旦通过添加选定，不再要求重复选择其原生资产子目录。
- 主列表先展示已有记录；未知、歧义、不安全定位保留为待确认记录，不读取其任意目标。没有清单也照常列出实际文件。刷新能发现启动后新增的自有记录或已有映射。
- 新增 5 个 model 回归，与已有 6 项共 11 项通过：首次无需选择、旧空配置迁移、明确关闭保留、自动显示新安装记录、已有项目映射无需重选。Core startup 9 项与 inventory 28 项显式 live 共 37 项通过。
- 真实无需选择启动盘点：4 profiles、18 个标准根、28 实体；12 完整、6 部分。自有 install-manifest.json 与 checkouts.json 当前不存在，installations.json 只含设备身份。因此不能声称当前已保存真实 Hub 安装历史，也不会把云端绑定或设备注册冒充安装记录。

## build 8 间歇卡顿修正

用户报告有时界面卡死。真实 build 7 采样未捕获持续死锁，但确认前台同步游标读写；静态核实启动 catalog 读文件及旧“记住密码”Security 也在主线程。已改为后台串行／后台任务，补取消与账户切换保护；相同游标不重写，列表改用后台构造的双向索引和筛选复用，大包文件行惰性展开。慢操作时 MainActor heartbeat 自动化通过。完整证据及未复现边界见[响应性排查记录](macos-ui-responsiveness.md)。

## 已执行的系统实测

### 系统 Keychain（专用项）

- 使用随机测试 namespace 和精确专用项，真实跨进程保存／恢复／更新／删除通过；没有凭据写入文件或日志，也没有操作用户真实项来凑结果。
- 独立临时签名 app A→B 使用不同 CDHash、相同路径与 namespace、默认 ACL，A 保存后 B 读取／更新通过，测试项已精确清理。
- 专用未授权进程 Data Protection add 得到 OSStatus -34018；它证明本机后端差异，不是旧 build 4 登录那次原始状态码。
- 真实账户在正式 GUI 登录、重启恢复，以及锁定／拒绝／取消系统授权，仍未实机验收。

### 真实本机有限只读发现

显式 opt-in 运行 Core reader，只读 catalog 的 18 个已知资产目录／必要配置；不执行 Agent，不创建样本到用户目录，不自动授权外部链接，也不输出名称、绝对路径、正文或完整扫描结果。

| 聚合事实 | 观察值 |
|---|---:|
| profiles | 4 |
| 本轮确认实体／资产 | 28／28 |
| 多 profile 入口的同一实体 | 19 |
| 同名独立实体组 | 7 |
| 读取候选入口 | 91 |
| 待授权／未解析入口 | 38 |
| root 完整／部分 | 12／6 |
| 实际 Agent 运行验证 | 0 |

这是有限授权范围的文件与物理共享证据，不是全机完整安装数，也不表示所有候选 Agent 实际加载。详细错误及预算证据见 Core 记录。

## 构建与安装

- 开始读取 `/Applications/AgentHub.app`：0.1.0 (4)。
- 仓库 `release.py preflight` 通过；Developer ID Application 可用身份为 0，不执行签名导出、上传或公证。
- `release.py archive --unsigned --version 0.1.0 --build 5 --architectures universal` 与 `verify --stage local` 完成。产物 `/tmp/agenthub-archive-20261125-inventory-5/AgentHub.xcarchive/Products/Applications/AgentHub.app`；实际 arm64 + x86_64，两切片最低 macOS 14.0，本地化资源齐全。
- 正常 AppleEvent quit 旧进程后只替换应用包，安装 build 5 并 `open` 启动，随后检查到进程存活；没有强杀、备份旧包或清理支持数据。
- build 6 `release.py archive --unsigned --version 0.1.0 --build 6 --architectures universal` 与 `verify --stage local` 完成，实际 arm64 + x86_64、两切片最低 macOS 14.0、两种本地化资源齐全。Archive：`/tmp/agenthub-archive-20261125-inventory-6/AgentHub.xcarchive`；本地检查：`/tmp/agenthub-inspect-20261125-inventory-6`。
- 正常退出 build 5 后直接替换为 `/Applications/AgentHub.app` **0.1.0 (6)**，已启动并检查到进程持续存活，安装 executable 与 build 6 Archive 逐字节摘要一致。安装证据 `/tmp/agenthub-install-build6.json`。
- 本次入口修正的最终版本为 **0.1.0 (7)**：Universal archive 与 `verify --stage local` 完成；`/tmp/agenthub-archive-20261125-inventory-7/AgentHub.xcarchive`、`/tmp/agenthub-inspect-20261125-inventory-7` 保留发行证据。正常退出 build 6，只替换 `/Applications/AgentHub.app` 后启动，进程存活，executable 摘要与 Archive 一致。`/tmp/agenthub-install-build7.json` 记录版本递增和本轮自有状态摘要不变。只读核对真实应用的 inventory 偏好，确认启动模式已初始化、18 个标准入口自动启用、4 个 profiles；未导出其他偏好或凭据。该项证明应用启动配置接通，不替代实际界面点击验收。
- 最新修正安装为 **0.1.0 (8)**：`/tmp/agenthub-archive-20261125-inventory-8/AgentHub.xcarchive` 与 `/tmp/agenthub-inspect-20261125-inventory-8` 完成；正常退出 build 7 后替换同一应用包并启动，摘要及本轮自有状态核对通过。启动后 6 秒线程采样未见主线程文件／Security 等待，但没有原生操作复现，不声称全部间歇卡死已消除。
- 安装前后核对 AgentHub Application Support 的 installations／checkouts／install-manifest／journal 四个已知定位的存在性、大小与摘要，结果一致；不改设备身份、映射、baseline、清单、恢复日志、真实用户凭据或资产。只有应用包被替换，没有保留旧包备份。

本地 unsigned 流程的检查状态是 USER_TRUST_READY，**不是可分发公证包**：链接器 adhoc 签名、没有 app resource seal，`codesign --verify --strict --deep` 为 1，Gatekeeper 不接受（`distributable=false`）。保留原始检查证据，不将返回成功的 local 检查声称为 Developer ID／公证通过。临时专用 Keychain A/B app 的严格验签通过也不替代此发行状态。

## 尚未通过的验收与阻塞

- 用户明确选择本次不授予 Orca Computer Use 系统权限。原生界面点击／截图、键盘和读屏、实际复制／Finder 定位，以及正式应用内授权交互、资产→Agent→资产跳转都未实机验收。已完成代码和 model 自动化，但不标 A-P03 原生界面通过。
- 未再次使用用户真实凭据登录；原 build 4 当次失败 OSStatus 未采集。A-C01／A-C04 的真实账户正式应用重启升级流程不以专用测试项或进程存活替代。
- 云端 API 已实现且通过真实测试库验证，未发布生产服务端、未更改用户真实云端关系。旧服务端提示升级／网络失败降级已由 model 测试覆盖，未在用户真实旧服务端交互验收。
- 当前旧清单不足以证明当前账户云端归属，保持未验证而不自动纳管；没有伪造可信 Hub 清单样本。完整受管／手工／其他工具的可控组合由临时目录测试覆盖，真实本机扫描不修改用户布局。
- macOS 14、其他机器／文件系统、Agent 实际加载和读取优先级仍未实测。未知规则、版本、候选／停用／条件语义按证据显示，不标运行可用。
