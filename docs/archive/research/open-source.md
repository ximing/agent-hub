# 开源方案调研与复用决策

调研日期：2026-11-22。结论限于本次查阅的公开仓库、官方 README、文档和列出的源码版本，不代表证明互联网不存在其他方案。未安装运行下述完整应用。

## 1. 结论

**没有发现可以直接满足全部要求的现成开源应用。建议自建 Swift 客户端、服务端资产模型与部署协议，选择性参考或复用转换代码。** 主要缺口是：Swift 原生界面、服务端主数据与最小本地缓存的组合，以及四款客户端当前版本的准确语义。工具宣称支持某 Agent，不代表 command、skill、prompt、rules 四类都适配，也不代表已处理共享目录和隐式调用策略。

最值得深入的四项：PromptHub 的资产管理交互、Agentver 的版本化分发平台、Skills Manager 的本地部署/CLI 工作流、Rulesync 的格式转换。它们解决不同层次的问题，不能直接拼接后就视为完整产品。

本轮定义收紧：Command 必须由人主动通过原生入口调用，Rules 必须由 harness 按访问路径自动加载。第三方把 Skill 算 Command、把 AGENTS 算 Rules 的支持表不符合本项目口径。部分空缺来自客户端自身，没有任何管理器能通过复制/改格式补成原生支持；自建也必须如实显示不可部署。

## 2. 候选对比

| 项目 | 已有能力 | 与本需求的差距 | 本项目建议 |
|---|---|---|---|
| [PromptHub](https://github.com/legeling/PromptHub) | Prompt/Skill/Rules、项目工作区、桌面与 CLI、版本与 S3/WebDAV 同步、自托管 Web | Electron、本地优先；自托管备份不是服务器权威实时库；未证实四目标 Command/Rule 全语义转换 | 参考编辑、检索、版本差异和导入流程，不直接 fork 客户端 |
| [Agentver](https://github.com/agentver/agentver) | 中心平台、版本/分发、CLI、MCP、桌面源代码；资产 schema 含 COMMAND/PROMPT/AGENT_CONFIG | 桌面非 Swift；检查的路径定义含旧版 Codex/Antigravity；未见 Grok 定义；需补四端语义与最小状态协议 | 参考资产/revision/分发建模，不能照用适配表 |
| [Skills Manager](https://github.com/xingkongliang/skills-manager) | Tauri 桌面、Rust CLI、项目/全局技能、预设、扫描纳管、Agent 可操作管理器 | 以 Skill 与本地中央库为核心；不是四类统一云端权威模型，非 Swift | 参考 CLI+skill 和共享路径所有权交互 |
| [Rulesync](https://github.com/dyoshikawa/rulesync) | TypeScript CLI/API，跨工具 rules/commands/skills 转换与导入 | 无本需求的 Swift 管理面、中心业务库和多设备协议；当前适配代码有实质过时项 | 固定版本后在服务端选择性复用，关键适配自行控制 |
| [SkillPouch](https://skillpouch.net/) | Web/服务端/CLI，同步技能、命令、指令等，端到端加密 | 未发现 Swift 桌面；公开支持表不含本次目标 Grok Build；项目/Prompt 完整流程还需验证 | 可参考多机同步；加密服务端不能直接检索/编译明文，是不同架构取舍 |
| [Agent Desk](https://github.com/warunacds/agentdesk) | 桌面扫描和原位编辑 skills、commands、rules、MCP；项目集合 | 以本地现有配置管理为主；未证实服务器权威库与四目标完整适配 | 参考发现界面，不作为后台基础 |
| [OpenSunstar](https://github.com/alisunstar/OpenSunstar) | Tauri 2 + React，AI 配置与资产、CLI，定位 Agent 伴随工具 | 本地优先；公开仓库明确不包含其专有托管控制面；非 Swift | 参考产品布局，不能当作完整开源云端方案 |
| [Ruler](https://github.com/intellectronica/ruler) | 同一份规则应用到多个 coding agents | 主要是规则分发；缺完整四类资产管理和目标架构 | 参考规则生成，不作为主应用 |

表中的“未证实”表示缺少足够公开证据，不等于断言功能绝不存在。未使用星数作为成熟度或适配质量的判断标准。

## 3. PromptHub：接近管理面，数据方向不符合

官方 README 明确本地优先，并有 Prompt 变量、技能包、Rules、项目工作区和独立 CLI。当前稳定版入口标记 v0.6.3（2026-11-21）；搜索引擎缓存的多语言 README 可能仍显示旧版本，以实际发行记录为准。[版本入口](https://github.com/legeling/PromptHub/blob/main/docs/README.md)

必须区分两条数据链：WebDAV/S3 live sync，以及自托管 Web 的不可变恢复快照。当前自托管备份任务只上传，不自动拉取、合并或覆盖本地数据；服务端 Web 工作区也不等于桌面权威源。因此“有 Web + S3”并不满足本项目“直接从服务端取得正式数据”的约束。[自托管协议](https://github.com/legeling/PromptHub/blob/main/docs/web-self-hosted.md)

本次检查了官方 README 与仓库文件树，没有对其完整客户端进行运行测试。其 AGPL-3.0 许可、Electron 技术栈与当前数据方向，使“直接改成 Swift 在线客户端”实际接近重写；本项目选择参考交互及完整包导入边界，而不复制整个产品。[源码与许可](https://github.com/legeling/PromptHub)

## 4. Agentver：中心平台可参考，适配定义要重验

已克隆并检查 commit `ad37bc6716f44f2e6d1cea0fd67ddcede87b2d19`，重点为 schema、agent definitions、MCP 与包许可。不是只依据支持数量作判断。

- 数据库 `PackageType` 包含 SKILL、AGENT_CONFIG、PLUGIN、SCRIPT、PROMPT、BUNDLE、AGENT、COMMAND；说明它并非只能存 Skill，但 schema 有类型不等于每类已有完善的跨客户端 UI/编译行为。[schema](https://github.com/agentver/agentver/blob/ad37bc6716f44f2e6d1cea0fd67ddcede87b2d19/packages/database/prisma/schema.prisma)
- 检查版本的 Codex global skill 指向 `~/.codex/skills`；Antigravity 指向旧 `.agent/skills` 与 `~/.gemini/antigravity/skills`。旧路径可能仍兼容，但不能作为当前通用首选；检查的 definitions 未见 Grok Build。[定义文件](https://github.com/agentver/agentver/blob/ad37bc6716f44f2e6d1cea0fd67ddcede87b2d19/packages/agent-definitions/src/agents/definitions.ts)
- MCP 覆盖查找、安装、列表、移除、信息查询；不能仅凭有 MCP 就承诺 Agent 能完成中心资产内容 CRUD。我们的管理 skill/CLI 需要明确覆盖编辑、版本、绑定与计划。[MCP 源码目录](https://github.com/agentver/agentver/tree/ad37bc6716f44f2e6d1cea0fd67ddcede87b2d19/packages/mcp-server/src)
- 仓库主许可证与子包许可证不同：平台主体 AGPL-3.0，CLI/shared/agent-definitions/MCP 等有 MIT 子包；复用需按实际文件所属包核对，不能把整个仓库当 MIT。[仓库许可证](https://github.com/agentver/agentver/blob/ad37bc6716f44f2e6d1cea0fd67ddcede87b2d19/LICENSE)、[agent-definitions 许可证](https://github.com/agentver/agentver/blob/ad37bc6716f44f2e6d1cea0fd67ddcede87b2d19/packages/agent-definitions/LICENSE)

## 5. Rulesync：不能原样作为兼容性真相

已克隆版本 43.12.0，commit `277393061ef436c62f38ea6924cac07e10f96656`，MIT。可参考其 `generate`、`importFromTool`、`convertFromTool` API 和特性拆分；本次未运行其测试或向真实 Agent 目录写入。[固定源码](https://github.com/dyoshikawa/rulesync/tree/277393061ef436c62f38ea6924cac07e10f96656)

| 源码发现 | 与目标客户端冲突 | 决策 |
|---|---|---|
| Codex command 输出用户级 `.codex/prompts`；注释仍认为功能可用 | 已查当前 CLI 未注册旧入口；历史版本残留源码不代表当前可用 | 禁用该输出；任意 /name 不支持，原生 presets 另行评估，不用 Skill 替代 |
| Antigravity command → Skill 只显式生成 name/description | 即使补调用字段，也违反禁止 Command→Skill 的产品边界 | 禁用该转换，独立 CLI Command 未核实就不部署 |
| Antigravity CLI 全局技能写 `antigravity-cli/skills` | 是 CLI 特有高优先级来源，不能泛称三端共用 | 首版仅 CLI；按专项记录实际目录与优先级，不混用 App 结论 |
| 支持多个兼容目录/目标 | 生成成功不代表发现、优先级和重载一致 | 用官方资料和固定客户端实测决定 capability |

证据：[Codex command](https://github.com/dyoshikawa/rulesync/blob/277393061ef436c62f38ea6924cac07e10f96656/src/features/commands/codexcli-command.ts)、[Antigravity command](https://github.com/dyoshikawa/rulesync/blob/277393061ef436c62f38ea6924cac07e10f96656/src/features/commands/antigravity-shared-command.ts)、[Antigravity CLI skill](https://github.com/dyoshikawa/rulesync/blob/277393061ef436c62f38ea6924cac07e10f96656/src/features/skills/antigravity-cli-skill.ts)。目标事实见 [Codex 专项](codex.md) 与 [Antigravity 专项](antigravity.md)。

建议先写四端的最小 golden fixtures，再决定哪些函数值得复用。复用发生在服务端隔离暂存目录，固定版本并保留适配器版本号；Mac 不附带 Node，也不运行 Rulesync 去直接改用户目录。若修补成本超过独立生成有限 Markdown/YAML 的成本，就自行实现该部分。

## 6. 其他方案的参考价值

Skills Manager 已把 Agent 操作管理器纳入公开工作流，说明 `skill → CLI → 同一部署核心` 是可行产品路径；其共享目录重复扫描修复也体现物理路径去重的重要性。[官方 README](https://github.com/xingkongliang/skills-manager)、[发行说明](https://github.com/xingkongliang/skills-manager/releases)

SkillPouch 的服务端、Web 和 CLI 分仓开源，适合研究多设备分发；它明确采用端到端加密。若直接选用其模式，服务端内容编译与全文搜索需要重新设计，不能只把本项目 S3 对象换成密文就保持原功能。[官方架构说明](https://docs.skillpouch.net/getting-started/overview/)、[服务端仓库](https://github.com/skillpouch/skillpouch)

OpenSunstar 当前 README 声明公开客户端采用 Apache-2.0，托管控制面为分离的专有软件。判断“全开源可自建”时必须包含这一边界，不能仅看桌面源码。[项目许可与边界](https://github.com/alisunstar/OpenSunstar)

此前检索出现的 RuleWeaver 候选，本次公开仓库访问未能形成可复核的可用实现证据，不纳入基础选型。避免把搜索摘要或已经不可用的链接当现成方案。

## 7. 自建范围

自建：SwiftUI 管理面、在线 API、四类资产/revision/binding、设备项目映射、Swift CLI/部署核心、最小状态和恢复、私有 S3 生命周期、版本化四端能力表。

复用或参考：Markdown/YAML/归档库、S3 SDK、有限转换函数、CLI/skill 操作范式、开源项目的 UX 与故障场景。具体依赖到实现阶段按版本和包许可锁定；本轮不把任何第三方源码复制进本仓库。

这一结论来自上面的具体差距；不是因为需要一个新项目而预设必须重写。若放宽 Swift、最小缓存与服务器权威这三个条件，PromptHub/Skills Manager 可先作为个人管理工具；若保持这些条件，自建更直接。完整设计见 [技术方案](../../architecture.md)。
