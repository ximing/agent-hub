> **历史文档，归档于 2026-11-25。** 这不是当前产品要求，也不是续作入口。当前边界见 [产品主线](../../product-core-workflow.md)、[技术方案](../../architecture.md) 和 [开发指南](../../development.md)。正文里的「不落盘」「目录尚未创建」「现在开始实现」「正式部署门禁保持关闭」是编写当时的记录，不要照做。

# macOS 组件复用实施台账

更新：2026-11-24。Owner：主Agent。Run：`run_beaf6b836a2f`。

依据：[技术方案](../plans/macos-reuse-architecture.md)、[工作包与64项映射](../plans/macos-reuse-migration-plan.md)。当前工作区已有用户未提交变更，本轮保留它们，不执行批量回滚、自动提交或生产部署。正式apply门禁保持关闭。

本轮工程交付及本机自动集成检查完成：[最终交付汇总](macos-reuse-result.md)、[整轮验证](validation/final-integration.md)。五Swift包405项（404通过、1live跳过），DTO140、Compiler20、Server临时PG keyless64项全部通过，无未解决自动检查失败。原生/mac14/真实Keychain验收及发行外部条件仍按下表待补；RR-16/17未实施。

## 基线与环境

- Apple Swift 6.2.1，Xcode 26.1.1 (17B100)，Node 22.22.1；新增`.xcode-version`并让CI选择对应Xcode。
- 实施前五包基线：Contract 7、FileBackend 16、Core 47、CLI 7、Mac 60（1项live跳过），共137项，0失败。日志保存于本机`/tmp/agent-hub-rr-baseline-*.log`。
- CI补充`swift test --package-path apps/macos`，没有配置live服务凭据。以上为本地基线和CI配置检查，不代表远端Actions已执行。
- CI Xcode路径按核查日[官方macos-15镜像清单](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-Readme.md)提供的26.1.1设置；未来镜像移除该版本应明确失败并审查升级，不静默换工具链。

## 实施状态

状态仅由主Agent基于实际代码与证据更新；Worker报告不直接等同验收通过。

| 工作包 | 状态 | 文件Owner / 证据 |
|---|---|---|
| RR-00 | DONE | 主Agent；五包基线通过，CI补Mac包与固定Xcode；远端CI未执行 |
| RR-01 | DONE（开发机） | 主Agent已检查唯一canonical与兼容转发；Contract16/Core56/DTO122及DTO typecheck通过；[证据](validation/rr01.json) |
| RR-02 | DONE（开发机） | 主Agent检查Core校验修正与UI委托；Core56、Mac67含1live跳过；[行为矩阵与证据](validation/rr02.md)；Owner已释放 |
| RR-03 | DONE（开发机） | 主Agent检查delegate限额/单终态/重定向与取消；Core90/0，最终Mac94含1live skip/0失败；[证据](validation/rr03.md)，Owner释放 |
| RR-04 | DONE（开发机） | 主Agent审查精确属主票据/冻结owner映射/单次typed消费/内容摘要与限额；DTO140、Server专项17、Contract19、Core专项25均通过；[证据](validation/rr04.md)；PG/S3集成及mac14未验，正式apply关闭，Owner释放 |
| RR-05 | DONE（开发机） | 主Agent审查Task slot/request身份/注入/独立Prompt reader；模型相关69项、最终Mac135含1live skip，0失败；[证据](validation/rr05.md)；Owner释放，精确草稿保护续由RR-12 |
| RR-06 | DONE（开发机） | 主Agent审查fd增量/EINTR/offset/调用方close与事务取消；51项相关测试通过，新增16项；[证据](validation/rr06.md) |
| RR-07 | DONE（开发机） | 主Agent检查typed命令与薄兼容层；精确ArgumentParser1.8.2、899对照无差异、CLI14项通过；[证据](../../../swift/AgentHubCLI/RR-07-validation.txt) |
| RR-08 | DONE（开发机） | 主Agent审查封闭事件字段/OSLog/实际调用及CLI typed兼容修复；Core定向71、完整CLI23含899对照均通过；[证据](validation/rr08.md)；Owner释放 |
| RR-09 | DONE（开发机）/ NATIVE_PENDING | 主Agent审查标准库diff、单运行槽/取消token、阈值/LRU及版本页task接线；Mac96含1live skip、0失败，27项diff相关用例；[证据](validation/rr09.md)；mac14/VoiceOver待验 |
| RR-10 | CODE_DONE / NATIVE_PENDING | 主Agent审查原生Picker/Toggle/List及选择前接缝；Mac96含1live skip、0失败，选择边界7项通过；[证据](validation/rr10.md)；锁屏与mac14原生验收待补，Owner释放 |
| RR-11 | CODE_DONE / NATIVE_PENDING | 主Agent审查三用途面板/实际读取scope/共享日期与低收益保留；专项18/Mac190含1live skip均0失败，App及Xcode Debug universal构建通过；[证据](validation/rr11.md)；真实面板/G07/mac14待验，Owner释放 |
| RR-12 | CODE_DONE / NATIVE_PENDING | 主Agent审查精确快照/完整保存、单待决及AppKit关闭终止/单Window；专项33、Mac172含1live skip均0失败，App与Xcode Debug universal构建通过；[证据](validation/rr12.md)；G07实际GUI/mac14待验，Owner释放 |
| RR-13 | CODE_DONE / NATIVE_PENDING | 主Agent审查串行epoch+版本CAS/恢复与退出意图/账户模型失效与diff身份；Core专项6/Mac172含1live skip通过，Release未签名universal构建通过；[证据](validation/rr13.md)；真实Keychain与稳定签名跨重启/G08待验，Owner释放 |
| RR-14T | DONE（开发机） | 主Agent审查全叶子校验、UTF8跨度/精确值和严格输入；采用TOMLDecoder0.4.5，POC3、Core148、CLI23通过，UI target编译通过；[证据](validation/rr14t.md)；依赖锁Owner释放 |
| RR-14Y | DONE（拒绝采用） | 主Agent审查77语料/公共API缺口；Yams6.2.2未过alias/tag检查时机与旧字段一致性，生产保持原单parser；POC7/Core34/UI19通过；[证据](validation/rr14y.md) |
| RR-15A | CODE_DONE / NATIVE_PENDING | 主Agent检查AppUI产品、两薄入口与身份；Swift build/test67含1skip、Xcode Debug真实构建通过；锁屏未验Finder/Commands/Settings，macOS14实机待验；[证据](validation/rr15a.md)；Owner释放 |
| RR-15B | CODE_DONE / EXTERNAL_PENDING | 主Agent审查Xcode Manual Release/空权限/显式发行脚本；8项门禁与真实unsigned universal Archive检查通过；Developer ID有效身份0、strict验签exit1/Gatekeeper exit3，未上传公证；[证据](validation/rr15b.md)；Owner释放 |
| RR-16 | CONDITION_NOT_MET / 未实施 | 依计划须RR-15B签名公证及更新验收条件成立；当前无Developer ID，未加Sparkle或伪造appcast/升级结果 |
| RR-17 | CONDITION_NOT_MET / 未实施 | 依计划须正式发行与后台业务能力门禁；当前正式apply仍关闭，未加Helper/通知占位或假注册状态 |

## 调度规则

代码Worker使用Orca orchestration在当前工作区工作，必须限定文件Owner。一个文件同一时间只由一个Worker修改；共享接口先报告，再接下游。依赖锁只有一个写入者。主Agent维护本台账、CI及集成检查，使用Worker证据并针对缺口补充验证。

第一批集成：RR-01曾在RR-02修改中间态遇到2个新增断言失败，主Agent核对RR-02最终修复后通知重跑，Core56项全部通过，未忽略失败。DONE（开发机）表示源码审查及本机相关检查通过；当前宿主macOS15.6，macOS14实机与远端CI仍是发行矩阵待验项。

第二批：RR-06通过专项与文件机制回归；RR-15A完成结构/编译，14个纯移动源码与迁移前工作区逐字节一致。后续视图Owner路径为`apps/macos/Sources/AgentHubAppUI`。当时原生操作因`screen_locked`无法观察，保持NATIVE_PENDING；不解锁或把进程启动当作界面验收。RR-03此阶段尚未完成，其最终结果见下一条。

第三批集成：RR-03最后Mac检查曾被RR-09 continuation/deinit和RR-10 Binding中间态阻塞；主Agent逐项协调Owner修正后，网络Worker最终Mac94项通过。其报告包含Core90项及真实loopback限额/取消/重定向证据；网络接口已释放供RR-04/RR-05接线。RR-09/RR-10仍在完善自身验收，不提前标完成。

RR-09随后完成：Mac整包96项（1live跳过）/0失败、独立diff检查与SwiftPM App编译通过；保持原行模型/LF/原文重建，用单运行和可替换pending槽避免取消后同步任务堆积。调试单次1万行局部修改17.793ms仅为实测样本，不作SLA；原生布局和mac14仍待验。RR-04/RR-05及RR-10继续运行。

RR-10随后完成：主Agent检查了原生选择控件及List显式setter，代码和自动检查通过；真实键盘/VoiceOver/深浅色、滚动与mac14验收仍待完成。RR-12已接手AppUI草稿/关闭协调；RR-04、RR-05、RR-08继续分别实现产物验证、读取与时间注入、日志白名单。

RR-12接线发现主编辑器与AssetLibraryView编辑sheet共用editor，需要稳定草稿会话身份、精确快照、显式放弃与完整保存凭证；主Agent已协调RR-05唯一模型Owner决定补接口或完成后移交，RR-12先做独立协调器。RR-05测试被RR-08的DeploymentCore新增switch中间态缺分支阻塞，已交RR-08修复；未忽略失败或跨Owner修改。

上述DeploymentCore编译阻塞已修复：`.disabled`日志记为refused/disabled，不改变门禁与恢复。RR-08报告网络/Deployment定向46项通过（`/tmp/agent-hub-rr08-core-initial.log`），已通知RR-05重跑其被阻检查；RR-08整体仍在进行，不提前验收。

RR-05已选择完成当前验证后将AssetEditorModel移交RR-12，不在读取任务中混入草稿状态机。RR-12已收到移交安排，当前继续新Coordinator/AppUI，收到明确释放通知前不写编辑器文件。

RR-04完成独立产物验证与跨端契约专项，未触碰正式apply；服务端仅Fastify注入/SQL构造mock，不作PG/S3集成通过声明。RR-14T已开始候选库隔离验证。RR-08检查发现typed网络错误透传后CLI旧catch未覆盖，原NETWORK/exit6误报VALIDATION/exit2；主Agent授权其最小修复Run/CLIFailure映射并重跑，当前不标通过。RR-12还发现PromptUse读取会刷新共享editor而覆盖dirty草稿，已交RR-05改为独立读取并补回归。

RR-05已确认保持PromptUse构造API、创建同session独立reader以修复共享草稿覆盖；修正前全Mac133项（1live skip）/0失败，修正后专项和全量仍待回报，编辑器Owner尚未释放。

RR-05最终完成：独立Prompt reader回归及模型69项、Mac135项（1live skip）均0失败；已正式移交AssetEditorModel给RR-12。RR-08完成CLI typed transport最小兼容修复及真实进程输出验证，最终CLI23项/Core定向71项通过。RR-13接Session/Keychain/Settings，App构造与草稿处置由RR-12按接口接线，互不并写；RR-14T/14Y分别隔离验证解析候选，生产依赖锁只由RR-14T写入。

RR-14T回报隔离语料与12项新preset测试通过，正跑集成；新UTF8保全实现暴露旧测试直接在无末尾LF内容后追加key、产生非法TOML。主Agent已核对并授权仅修用户追加fixture为显式换行，保留原无尾LF输入及baseline恢复断言，并补非法未托管TOML不落盘回归；不得为迁就测试改回自动补尾LF。尚未验收RR-14T。

RR-14T随后用真实fixture复现既有DeploymentCore两处宽松UTF8解码会把未托管注释中的非法字节替换后写回；新增回归5断言失败，不能忽略。主Agent已核对并授权仅upsertPreset/restorePreset改严格解码，失败保留原文件与baseline；RR-08已释放该文件，正式门禁及journal协议不变，最终回归待报。

解析专项最终完成：RR-14T采用固定TOMLDecoder0.4.5，严格UTF8及非法TOML不写盘/恢复材料保留回归纳入最终Core148项，CLI23项均通过；RR-14Y按77份语料和公开API证据拒绝生产采用Yams，保持原单parser。RR-12最终专项33/Mac172（1live skip）均0失败，单Window/AppKit委托与编辑器完整保存已审查，实际GUI仍待验。RR-11获授权将Skill目录真实消费者接统一服务，并在RR-12释放MainView后收敛时间；RevisionHistory两日期函数由RR-13接线或释放，避免并写。RR-15B仅发行工程与本地Archive，不上传公证或发布。

RR-13最终完成代码与自动验证：单GUI写入者的Keychain队列内重复核验epoch/版本，偏好仅非敏感账户选择和禁止恢复意图；Session/API与各账户模型在新epoch重建，旧结果不发布到新会话，diff任务身份包括epoch。主Agent已审查实现与专项证据；实际Keychain授权/稳定签名重启、原生SwiftUI调度/mac14仍NATIVE_PENDING。其Projects/RevisionHistory日期与Settings小接缝均释放给RR-11。

RR-11最终完成并释放Owner：目录选择取消无副作用、实际异步读取期间scope成对释放、Main/Revision日期消费者已统一，搜索/空态因收益不足明确保留。已派整轮只读集成验证Worker `ctx_cd902432f129` / task `task_2c59bba91718`，跑五Swift包与DTO/Compiler/Server相关检查；Server全量仅在可用的一次性本地PG条件下执行，不接已有DB/S3。RR-15B继续独立发行工程，整体尚未完成最终集成验收。

RR-15B完成本地发行工程：Release unsigned Archive `/private/tmp/agent-hub-rr15b-20261124-archive-02/AgentHub.xcarchive`真实构建arm64/x86_64、资源和每切片minos14通过。有效codesigning身份聚合2、其中Developer ID Application为0；实际严格验签exit1、Gatekeeper exit3，明确不能发行。Developer ID导出、公证/staple/升级保身份及原生验收待外部条件；没有上传或发布。按方案RR-16/17保持准入未满足，不作为已实现功能。

整轮集成最终完成：五Swift包各执行一次完整套件，Contract19/FileBackend25/Core148/CLI23/Mac190共405项、0失败、1live skip；DTO140/Compiler20与Server临时PG16的64项keyless全量均通过，artifact17项包含于64项不重复累计。两个本次PG容器已清理；14处迁移失效链接由主Agent修复，最终静态复验通过，既有Markdown双空格换行保留。源码/测试/锁检查前后279文件摘要不变，验证Worker未改业务。所有Worker均已交还Owner；剩余native与发行条件未被自动检查解除。

不读取真实用户Agent配置，不操作生产库/桶，不保存真实账户PAT来证明测试成功。所有故障注入只用临时目录，live测试保持opt-in。发行和后台能力依赖外部条件时明确记录条件，不把实现骨架标成通过。
