# 技术方案一致性评审

日期：2026-11-22。范围：PRD、architecture、compatibility、acceptance、四端专项、shared-skills 与 Inwit 基建参考。三个 SubAgent 分别评审需求覆盖、客户端适配、服务端/Swift 部署协议，主 Agent 交叉核对并去重。下文保留首次评审记录和当时行号；后续修正见末尾映射表。

结论：总体选型与需求一致，但不建议将当前协议直接冻结为实现基线。发现 2 项 P1 与 4 项 P2 设计契约缺口，需补充明确规则及验收。这里描述的是可能由文档歧义造成的实现失败，不是声称已经存在运行中的 bug。本次仅新增评审报告，没有修改被评审方案。

P1 表示应在相关模块实现前解决；P2 表示应在该能力验收前补齐。没有发现 P0 问题。

## R1 · P1 · 共享路径缺少多绑定一致更新协议

定位：[architecture 所有权模型](../architecture.md#7-共享路径覆盖与所有权)，第 168 行；[计划生成](../architecture.md#8-文件写入冲突与恢复)，第 178 行；现有 acceptance 第 61 行仅覆盖相同内容共用与撤销。

当前只定义“相同字节共享、不同字节冲突”，没有规定更新前按物理路径聚合全部 owner 的目标状态。两个 follow-latest 绑定共同使用 revision 1 时，revision 2 发布后若逐绑定规划，新内容会与另一个 owner 的旧内容冲突；若直接覆盖，又可能破坏固定在 revision 1 的绑定。

建议先按设备、安装实例和实际目标路径收集全部有效绑定，解析各自 desired revision/digest。目标一致则生成一次物理变更，同时推进全部 owner；目标不同才返回冲突。计划冻结 owner 集合及其版本，区分 observed digest 与 desired digest。

补充验收：两个 follow-latest 绑定一起升级；固定版本与跟随版本分歧；规划后新增/撤销 owner；同一路径只执行一次更新。

## R2 · P1 · 执行计划缺少授权与目标状态版本校验

定位：[architecture 执行前检查](../architecture.md#8-文件写入冲突与恢复)，第 179 行；数据模型第 78–84 行。

执行前目前只明确检查计划期限、设备身份和 binding enabled。计划生成后，用户可能取消设备订阅、重新映射项目、更改目标 profile/home 或 revision 策略，而 binding 仍启用。文件哈希只证明内容状态；新旧路径不存在文件或恰好同摘要时，它不能证明旧计划仍符合当前分发意图。

建议冻结并校验 binding、DeviceSubscription、DeviceProject 映射、profile、owner 集合的 generation，以及本地授权根身份。应用前在线检查计划是否被取代；变化则重新规划。定义检查通过到本次本地事务完成的边界，以及中途撤销如何在下一次收敛中处理，不承诺跨网络即时原子撤销。

补充验收：计划生成后取消订阅、移动映射、切换 home、修改固定版本、替换 profile；旧计划即使未过期且哈希仍匹配也不能按原意图执行。

## R3 · P2 · 长期撤销基线与短期事务备份没有分开

定位：[architecture 最小本地状态](../architecture.md#5-最小本地状态与断网行为)，第 136–139 行；preset preimage 第 160 行；撤销恢复第 186 行。

方案承诺撤销 preset 时恢复原键值，但明确的成功事务备份仅保留一代、建议 24 小时且可立即清理。虽然提到每键 preimage，却没有规定首次纳管前原值的独立保留期。已有槽被显式纳管后经历多次更新，最近一次 preimage 已变成 Hub 的上一版；清理后可能无法恢复最初值。

建议区分 ownership baseline 与每次事务 rollback backup。baseline 保存首次纳管前键是否存在、原值及必要来源信息，直到最后一个 owner 正确撤销才清除，后续更新不能覆盖。该状态属于可靠撤销的最小必要状态，并非完整内容缓存。将来管理 Antigravity manifest entry 时采用同样原则。

补充验收：纳管已有槽、多次更新、超过备份 TTL/立即清理事务备份，再撤销仍恢复首次纳管前状态。

## R4 · P2 · 共享 Skill 解绑不等于对某客户端不可见

定位：[shared-skills](../research/shared-skills.md)，第 58、66 行；architecture 第 168 行。

“撤销一个消费者先移除其入口”不适用于直接扫描共享实体目录的客户端。保留 Antigravity 项目绑定而撤销 Codex 绑定时，实体包仍须保留，Codex 下次启动仍可发现它。共享可见性已经写明，但解绑状态、操作结果与验收尚未区分。

建议将解绑定义为撤销管理关系；直接扫描者显示“已解绑，仍通过共享目录可见”。可独立移除的 Claude 链接或 Antigravity manifest entry 也只能移除该发现路径，不能保证没有其他来源。严格不可见请求只能拒绝或转入已经验证的隔离布局，不能自动改用户兼容开关。

补充验收：保留另一 owner，解绑直接扫描者并重启，状态如实报告仍可见；最后一个 owner 才清理可安全删除的实体包。

## R5 · P2 · Skill 策略未形成对所有读取者的拒绝契约

定位：[architecture 有效读取者](../architecture.md#7-共享路径覆盖与所有权)，第 170 行；[shared-skills](../research/shared-skills.md)，第 57 行。

当前强制检查明确覆盖 Rule 条件和 Command 人工调用，Skill 只规定“内容与调用语义兼容”。例如 Codex 的 `agents/openai.yaml` 设置 `allow_implicit_invocation: false`，不代表同目录的 Grok/Antigravity 也采用相同限制。字节一致不能证明调用行为一致。

建议在 Skill 模型中区分用户要求保持的调用策略与可选客户端扩展，计算每个 effectiveReader 的实际表达结果。某读取者无法表达已要求的语义时返回 `CROSS_READER_SEMANTIC_GAP` 并拒绝共享部署；未知字段不得被默认为已兼容。无行为约束的通用正文仍可正常共享，不要求所有扩展字段四端完全相同。

补充验收：仅 OpenAI policy、仅 Claude frontmatter、不同客户端字段同时存在且冲突、未知读取者，以及真正只含通用字段的共享 Skill。

## R6 · P2 · 最后检查与文件替换之间的外部写入竞态未定义

定位：[architecture 写入流程](../architecture.md#8-文件写入冲突与恢复)，第 180–183 行；[PRD 多设备一致性](../prd.md#fr-07-多设备一致性)，第 102 行。

Hub 的跨进程锁只能协调 GUI/CLI/helper，不能约束编辑器或其他 Agent。外部修改若发生在摘要检查之后、原子替换之前，仍可能被覆盖；父目录被换为软链接时也可能使写入偏离刚校验的位置。原子 rename 保证替换完整性，不等于基于摘要的 compare-and-swap。

建议明确目录句柄、文件身份和链接解析约束；选择能够保全被替换版本并核验的写入流程，冲突时保留双方内容而非无条件回滚覆盖新修改。先做 macOS 文件系统 POC，说明任意外部写入下能保证的边界；不能以最后再检查一次哈希宣称消除全部竞态。

补充验收：在最后检查与替换之间注入外部写入、父目录替换及仍持有旧文件句柄的编辑器写入，验证不丢失用户内容且不越出授权根。

## 已满足的方向与评审边界

- Swift/SwiftUI + 中心服务端 + 私有 S3 + 最小部署状态，符合个人多 Mac 的范围；无需换技术栈。
- Command 不转换为 Skill；Rules 不转换为启动指令；不支持/未知能力不生成模拟产物，主文档保持一致。
- 项目/全局绑定、管理 Skill/CLI、版本冲突、S3 不可变发布、PG worker、设备回报与真实调用验证分离已有设计。
- shared-skills 明确仍是候选，且列出需要新增的软链接/manifest 操作。因此尚未合入当前 Swift 操作集合不作为矛盾。若决定采用，应同步 PRD、architecture、DTO、所有权模型及 acceptance 后再实现。
- 官方有据但未实机验证的能力已标注 NOT_RUN，本次不将其重复列为设计缺陷；也不据此宣称四端运行通过。

建议先补 R1/R2 的协议，再补 R3–R6 的状态、拒绝及文件写入规则，随后按已有 POC 里程碑完成四端运行验收。

## 修正记录

用户要求修正后，已更新 PRD、architecture、shared-skills、compatibility、acceptance，新增 [部署协议](../deployment-protocol.md)、[开发任务](../development-tasks.md) 与 [开发交接 Prompt](../development-handoff-prompt.md)。上文“仅新增报告、候选尚未合入”描述首次评审状态，不代表当前文档。

| 发现 | 文档修正 | 验收 | 状态 |
|---|---|---|---|
| R1 | 协议第 1 节：按物理目标聚合全部 desired，ownerSetDigest，统一更新 | D-01–03 | 文档已修正，待实现验证 |
| R2 | 协议第 2 节：完整 generations、在线 begin、attempt 与变更后收敛边界 | D-03–05 | 文档已修正，待实现验证 |
| R3 | 协议第 3 节：ownership baseline 保留至最后撤销，区别事务 preimage | D-06–07 | 文档已修正，待实现验证 |
| R4 | 协议第 4 节：管理状态/发现状态/运行状态分离，直接扫描者解绑仍可见 | D-08–09 | 文档已修正，待实现验证 |
| R5 | 协议第 5 节：requiredSemantics 对全部 effectiveReaders 校验，不兼容拒绝 | D-10–11 | 文档已修正，待实现验证 |
| R6 | 协议第 6 节：保全实际替换对象、目录身份、新建不覆盖、外部竞争边界 | D-12–15 | 文档已修正，文件原语 POC 为开发门槛 |

共享 Skill 已作为通用 Skill 的开发默认布局并同步本机操作集合；每个版本仍须 D-16 通过后开放，不能把此修正标成 runtimeVerified。没有应用代码和真实运行结果时，不将问题标为“实现已修复”。

二次复核：原三个评审 SubAgent 分别核对 R1/R3、R4/R5、R2/R3/R6 及开发任务与交接 Prompt，均确认文档契约已闭合，未发现新的实质矛盾。链接、标题锚点、代码围栏和尾部空白检查通过。应用实现和运行验收仍未开始。
