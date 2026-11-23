# Grok Build 资产发现与加载规则

调研日期：2026-11-22。目标为 xAI 官方 Grok Build，本次不把 grok.com 聊天、Grok Bot 或社区 grok-cli 当成同一客户端。

## 证据与适用版本

已克隆官方 [xai-org/grok-build](https://github.com/xai-org/grok-build)，固定源码提交 `2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8`，提交日期 2026-09-29。官方在线文档在调研日读取。源码是公开镜像快照，不代表用户安装的最新二进制；下文的实现细节应在首个适配版本上验收。

本次完成文档和源码核查，没有启动用户的 Grok 会话，没有修改其配置，也没有运行 Grok 端到端测试。

本次按用户新定义再次核查：Command 是人主动调用的原生模板；Rules 是 harness 随匹配目录/文件访问自动加载的条件规则。**不能因存在名为 rules 的目录，就断言符合此处 Rules。** 2026-11-22 再查官方 GitHub API，公开 main 仍是上述 commit；latest release 接口返回 404，因此不以它声明当前发行二进制版本。CSI 实际读取了官方扩展页、项目规则页与命令页。

| 类型 | 严格结论 | Hub 行为 |
|---|---|---|
| Command/Prompt | 原生 `.grok/commands/*.md` 可注册 `/name`；必须加 `disable-model-invocation: true` 才符合仅人主动调用策略 | 保留原生命令文件，不生成 SKILL.md；文档/源码支持，运行验收未做 |
| Skill | 原生目录包支持 | 按 Skill 类型管理；能 `/name` 不等于 Command |
| Rules | 已查公开实现不支持本文要求的访问触发/条件加载：启动读取规则正文，剥离 frontmatter；动态 tracker 无生产调用 | 标为 unsupported（该源码快照）；更新二进制未核验，不生成常驻规则或 Skill 替代 |
| 传统 instructions | 支持 `.grok/rules` 与 AGENTS/CLAUDE 文件的启动发现 | 仅作为现有配置盘点与排除依据，不作为本产品 Rule 输出 |

默认兼容读取 Claude/Cursor 的部分资产。兼容读取是自动发现，不是将资产复制进 Grok，也不是上传到 Agent Hub。

## Command

| 项目 | 核查结果 |
| --- | --- |
| 项目目录 | 当前目录至 Git 根目录各层的 `.grok/commands/*.md` |
| 全局目录 | 默认 `~/.grok/commands/*.md`；部署器应识别自定义 Grok home |
| 发现深度 | commands 目录只扫描直接子文件，不递归 |
| 调用 | 文件名形成 `/name`，正文作为模型指令，不等于执行同名 shell 程序 |
| 兼容来源 | `.agents/commands`，以及兼容开关允许的 `.claude/commands` 等来源 |
| 参数 | 支持 `$ARGUMENTS`、`$ARGUMENTS[N]`、`$N`；位置参数从 0 开始 |
| 参数拆分 | 当前源码使用空白拆分，不能假定 shell 引号解析语义 |
| 无参数占位符 | 提供的参数附加到指令末尾 |
| 命名空间 | 不能照搬 Claude 的子目录命名空间；`frontend/component.md` 不是可靠输出 |

发现证据：[discovery.rs](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-tools/src/implementations/skills/discovery.rs)，`find_command_paths` / `scan_md_files`。
参数证据：[skill.rs](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-tools/src/implementations/skills/skill.rs)，`apply_substitutions`。

Agent Hub 的建议生成例，内容为本项目设计样例：

```markdown
---
description: 检查指定变更并列出可复现问题
argument-hint: [检查范围]
user-invocable: true
disable-model-invocation: true
---
检查以下范围：$ARGUMENTS。报告位置、原因和验证方式。
```

保存为 `.grok/commands/ah-review.md` 后，预期调用 `/ah-review src/`。不得同时生成同名 skill，再假定 command 仍是有效入口。

仅把文件放入 commands 不能保证手动专用：解析器的 `disable-model-invocation` 默认 false。官方共享运行时将 native command 解析成技能信息是厂商实现细节；Hub 输出仍是官方 command 路径，**不把 Command 迁往 skills 目录**。必须验证 YAML 真布尔值与显式调用策略，不把正文“请勿自动调用”当限制。官方说明确认该字段用于仅斜杠调用；源码的模型列表/资源过滤也排除这类条目。[调用控制](https://docs.x.ai/build/features/skills-plugins-marketplaces)、[列表过滤实现](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-tools/src/types/skill_discovery_tracker/listing.rs)

## Skill

| 来源 | 默认位置及行为 |
| --- | --- |
| 项目 | 当前工作目录向上至仓库根各层 `.grok/skills/<name>/SKILL.md` |
| 通用项目来源 | 同层 `.agents/skills` |
| 全局 | `$GROK_HOME/skills`，默认 `~/.grok/skills`；兼容来源还包括用户 `.agents/.claude/.cursor` 对应 skills |
| 额外位置 | `config.toml` 的 `[skills].paths`，可以是文件或目录 |
| 插件 | 已启用插件声明的技能目录 |
| 内置/远程 | 平台 bundled、受管工作区 server 来源；Agent Hub 不接管 |

原生技能目录递归发现，源码有深度上限，不能依赖任意深度。`skills-cursor` 不在扫描列表。`.gitignore` 不用于排除该技能/command 发现；项目来源仍受工作区信任控制。

技能启动时主要发现元数据，正文在调用时加载。`[skills].ignore` 按路径排除；`[skills].disabled` 保留列表项但禁止使用。`[paths].extra_skill_dirs` 不能替代 `[skills].paths`。

证据：[官方技能指南](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-pager/docs/user-guide/08-skills.md)、[发现与聚合实现](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-agent/src/prompt/skills.rs)。

### Frontmatter 的实际语义

`name`、`description` 有回退逻辑，但 Hub 输出仍显式填写。`when-to-use` 提供额外触发信息，`paths` 可约束技能可见时机。`user-invocable` 默认 true，`disable-model-invocation` 默认 false；生成器只输出真正的 YAML 布尔值。

特别注意：当前官方文档和工具资源过滤实现表明，`user-invocable: false` 不只是隐藏斜杠菜单，也影响模型技能工具可见性。不能照搬 Claude 的“只允许模型调用”解释。`allowed-tools` 在 Grok 不构成授权/拒绝控制；官方在线说明也将 `model`、`effort` 等若干字段列为接受但不应用，旧源码内附指南对其描述更宽泛。Hub 不承诺这些字段跨客户端等效。

证据：[官方扩展说明](https://docs.x.ai/build/features/skills-plugins-marketplaces)、[技能资源过滤](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-tools/src/types/resources.rs)。

### 重名、覆盖与菜单名

源码发现顺序包括 local、仓库中间层、repo、用户来源、额外来源、server/bundled；最终还按 scope 排序和去重。原生同名跨 scope 存在遮蔽，同 scope 某些冲突会尝试按目录名重新命名。同一 canonical path 去重；同目录来源中先收集 skill，再收集 command。

插件重名可以保留限定名。斜杠菜单还有第二层处理：与内置命令或其他仍保留的技能冲突时，可能显示 `local:name`、`user:name`、`plugin:name`；这不会恢复在前一步已经被遮蔽的条目。不要把“支持限定名”描述成“所有同名定义始终可用”。

证据：[dedupe_skills / merge_skills_with_plugins](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-agent/src/prompt/skills.rs)、[EffectiveSkillCatalog](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-shell/src/session/slash_commands.rs)。

## 原生启动指令目录：不能据此宣称支持访问触发 Rules

| 类别 | 位置 |
| --- | --- |
| 项目指令 | 仓库根到当前目录的 `AGENTS.md` 等受支持文件 |
| 项目 rules | 各层 `.grok/rules/*.md` |
| 全局指令 | `$GROK_HOME` 中受支持的指令文件 |
| 全局 rules | `$GROK_HOME/rules/*.md`，默认 `~/.grok/rules/*.md` |
| 兼容 rules | `.claude/rules/*.md`、`.cursor/rules/*.md` 及全局对应目录，受兼容开关控制 |
| 额外 rules | `[paths].extra_rule_dirs`，绝对路径或 `~/` 路径 |

规则目录只读直接 `.md` 文件，不递归。home 规则先于项目规则，项目按根到当前目录排列，每个 rules 目录内部按文件名排序。不是只选择一个指令文件：同目录的 `AGENTS.md` 和 `CLAUDE.md` 可以同时被读入；大小写不敏感文件系统上同一物理文件会去重。

公开源码列出的文件名族包含 `Agents.md`、`Claude.md`、`CLAUDE.md`、`CLAUDE.local.md`、`AGENT.md`、`AGENTS.md`，并有 Claude 目录级兼容入口。不能从 Codex 推导出 Grok 对 `AGENTS.override.md` 有相同语义。

证据：[官方项目规则指南](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-pager/docs/user-guide/12-project-rules.md)、[兼容配置](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-config/src/compat.rs)。

### 无法直接照搬的语义

- 普通 rules 文件的 YAML frontmatter 在已查源码中被剥离，不能因此认定 Claude `paths` 或 Antigravity `trigger` 会被等价执行。
- 项目规则发现会考虑忽略规则；技能不使用 `.gitignore` 的结论不能推广到 rules。
- 显式 `[paths].extra_rule_dirs` 来源有不同信任/忽略处理，因此 Hub 默认不擅自修改此配置。
- 规则是给模型的指导，不是操作系统权限策略。

证据：[agents_md.rs](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-agent/src/prompt/agents_md.rs)，`list_agent_configs` 附近的 `InstructionSource`、`honors_gitignore`、`extract_skill_body`。

## 自动加载、热更新和诊断

skills/commands 有文件监听及会话内更新实现；官方指南描述写入后斜杠菜单可更新。新建目录、修改文件、删除文件仍应分别验收，不能只测试修改已有正文。[watcher.rs](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-shell/src/config/watcher.rs)

**纠正上一稿**：源码中有 `AgentsMdTracker.check_path()` 及单测，不等于实际运行时会调用。该文件顶部明确说明没有生产调用者；本次检索也只发现该文件内的测试调用。builder 只是 seed 启动发现结果，并不能证明工具访问会触发再次发现。嵌套规则依赖模型主动读取文件不是用户要求的 harness 自动加载。

证据：[tracker 文件说明与实现](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-tools/src/types/agents_md_tracker.rs#L1)、[builder 启动加载与 seed](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-agent/src/builder.rs#L1202)。官方[项目规则页](https://docs.x.ai/build/features/project-rules)描述目录链的会话加载，没有给出补足该缺口的文件访问触发契约。

因此当前可证实的 `.grok/rules` 机制不满足本项目 Rule；`paths` 出现在 Skill frontmatter 也不能用 Skill 模拟 Rule。未知更新二进制保留待核实，不能把静态配置检测或源码单测存在写成 runtime verified。

可用 `grok inspect --json` 核查实际发现来源、技能可调用名称、disabled 状态等；必须记录命令运行的工作目录和 Grok home。检测到文件不代表模型已执行其正文，更不代表规则得到强制遵守。[inspect 实现](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-shell/src/inspect/mod.rs)

## Agent Hub 适配决策

1. Command 优先生成 `.grok/commands/ah-<slug>.md`，保留原生 `/` 入口。
2. Skill 生成完整目录；其手动调用字段只属于 Skill 自身行为，不能作为 Command 转换策略。
3. 本项目 Rules 不部署到 Grok；不生成 `.grok/rules`、AGENTS、条件 Skill 或自定义 hook 来伪装支持。仅导入保留原格式供盘点，不能自动改类型发布。
4. 扫描 Grok 实际可见的 Claude/Cursor/通用目录，报告额外读取者和重复内容；不自动关闭用户兼容设置。
5. 不把插件、bundled、server 来源自动导入中心库；导入必须是独立操作。

## 待运行验收

- 两个 global/project command 同名、skill 与 command 同名、内置 `/login` 同名时的实际菜单。
- `user-invocable` 与 `disable-model-invocation` 四种组合。
- 带空格和引号的参数、位置参数、没有占位符的参数。
- `.gitignore` 对 skill、command、rule 分别产生的效果。
- 开关 Claude compatibility 前后的发现差异与条件规则降级。
- 新建/修改/删除 command 后，旧会话和新会话的变化；传统 instructions 的观察单独记录，不能计为 Rule 通过。
- 从仓库根启动，访问子目录普通源码而不主动读取规则文件，检查是否真正出现 harness 注入；当前公开实现预期不支持，若新版表现不同需记录其准确版本和链路后再调整能力表。
- 自定义 `GROK_HOME`、symlink、大小写冲突以及项目目录未信任时的状态。
