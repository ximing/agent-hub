# Claude Code：资产发现、调用与规则加载

调研日期：2026-11-22。对象：本机 Claude Code CLI/TUI；桌面本地会话、IDE 和云会话差异单列。本文是文档与公开仓库核查，**没有执行目标客户端的运行验收**。本次按用户修正后的定义重新访问官方 Skills、Memory、目录、Tools reference 与 Hooks 文档：Command/Prompt 必须使用人主动调用的原生自定义命令；Rules 必须由 harness 在访问匹配文件时自动加载。启动指令不计为目标 Rules，Skill 不充当 Command 替代品。

## 1. 已确认结论

**Command 可以直接部署为 `.claude/commands/<name>.md`，在 TUI 输入 `/<name>` 调用。必须保留原生命令文件，不以 Skill 模拟 Command。** 当前官方文档把两者纳入统一技能体系，但明确保留 command 文件格式。Agent Hub 应按用户资产类型分别输出 command 文件和 skill 目录。[官方说明](https://code.claude.com/docs/en/skills#choose-where-skills-load)

公开官方仓库也实际保留 `.claude/commands/commit-push-pr.md`、`dedupe.md`、`triage-issue.md`，不是只存在于旧教程中的约定。已浅克隆 `anthropics/claude-code`，固定核查 commit：`1006c2e4f783f016963fb290d3eb4afaa2d448b1`，提交时间 `2026-11-22T02:33:15Z`，CHANGELOG 顶部版本为 `2.1.330`。此仓库提供发布说明和示例，不能冒充完整客户端加载器源码审计。[官方 command 实例](https://github.com/anthropics/claude-code/blob/1006c2e4f783f016963fb290d3eb4afaa2d448b1/.claude/commands/commit-push-pr.md)

## 2. Agent Hub 的输出映射

以下是本产品选择的输出路径，不是所有兼容路径的穷举。

| 资产 | 项目级输出 | 全局输出 | 用户入口 |
|---|---|---|---|
| Command / Prompt | `<project>/.claude/commands/<slug>.md` | `<claude-home>/commands/<slug>.md` | 用户明确输入 `/<slug>`；强制 `disable-model-invocation: true` |
| Skill | `<project>/.claude/skills/<slug>/SKILL.md` 及资源 | `<claude-home>/skills/<slug>/SKILL.md` 及资源 | `/<slug>`，或按描述自动选择 |
| Rule：路径自动加载 | `<project>/.claude/rules/agent-hub/<slug>.md` | `<claude-home>/rules/agent-hub/<slug>.md` | 强制合法、明确的 `paths`；匹配文件访问时触发 |
| 根指令、无 `paths` 的 rule | 仅识别已有文件及加载影响，不作本需求 Rule 输出 | 同左 | 启动上下文，不满足本轮 Rules 定义 |

`<claude-home>` 默认为 `~/.claude`；设置 `CLAUDE_CONFIG_DIR` 后应使用其实际值，不能在 Swift 代码中硬编码默认路径。项目的 `.claude` 与用户配置目录是不同概念。[目录说明](https://code.claude.com/docs/en/claude-directory)

本产品默认优先使用独立的 `rules/agent-hub/*.md`，以减少对用户根指令的修改。**但这不是客户端隔离机制**：其他兼容读取 `.claude` 的 Agent 也可能看到这些文件。

## 3. Command / Prompt 原生编译契约

### 3.1 命令名与目录

| 文件布局 | TUI 调用 |
|---|---|
| `.claude/commands/review.md` | `/review` |
| `.claude/commands/frontend/component.md` | `/frontend:component` |
| `~/.claude/commands/review.md` | 全局 `/review` |

子目录命名空间恢复于 `1.0.45`；command 文件可注册 slash command 最早在公开 changelog 的 `0.2.31` 有明确记录。命令名称取文件路径，不由 command 的 `name` frontmatter 改名。[固定版本 changelog](https://github.com/anthropics/claude-code/blob/1006c2e4f783f016963fb290d3eb4afaa2d448b1/CHANGELOG.md)

本产品建议初版只生成一层小写 ASCII slug，例如 `hub-review`，高级用户再启用目录命名空间。这是管理工具的命名策略，不是 Claude 只允许这种名称。

### 3.2 模板示例

以下是为本项目编写的示例，不是从官方示例复制的命令：

```markdown
---
description: 按项目约定检查指定模块
argument-hint: [module-path]
disable-model-invocation: true
---

检查 $ARGUMENTS 中指定的模块，列出可复现的问题与对应文件位置。
```

部署到 `.claude/commands/hub-review.md` 后，预期入口是 `/hub-review src/auth`。保留 `disable-model-invocation: true`，用于表达 Agent Hub 的“手动命令”语义；仅存在于 commands 目录不等于禁止模型主动调用。

需要保留或校验的字段：`description`、`argument-hint`、`arguments`、`disable-model-invocation`、`user-invocable`、`allowed-tools`，以及用户显式提供的客户端扩展字段。**command 不支持 skill 的 `name` 和 `paths` 字段**，不能把这两个字段作为命令改名或条件加载的实现。

参数要区分完整字符串 `$ARGUMENTS`、从零开始的位置参数 `$0`/`$ARGUMENTS[0]`，以及 `arguments` 声明的具名参数。Hub 自己的模板变量与 Claude 运行时变量应分开，避免服务端预渲染时吃掉 `$ARGUMENTS`。[字段与参数依据](https://code.claude.com/docs/en/skills#frontmatter-reference)

### 3.3 禁止模型隐式调用：机制与边界

原生命令虽然与 skills 共用客户端内部机制，但仍有独立的 commands 文件入口。官方明确要求在 command 文件设置 `disable-model-invocation: true`，并说明未获得当轮显式命令名授权时，客户端阻止模型调用；不只是降低描述匹配概率。`user-invocable` 必须保持 true 或默认值，否则用户也无法调用。[原生命令入口](https://code.claude.com/docs/en/skills#choose-where-skills-load)、[调用控制](https://code.claude.com/docs/en/skills#control-who-invokes-a-skill)

| 用户输入 | 官方描述的结果 | 本需求判断 |
|---|---|---|
| 消息开头 `/hub-review src/auth` | 原生命令直接展开执行 | 满足主动调用 |
| 普通需求，没有独立的 `/hub-review` | 模型不能自行通过命令入口调用 | 满足禁止隐式调用 |
| 句中单独出现 `/hub-review`，无附着标点 | 不直接展开；当轮允许模型依用户表述调用 | 客户端认可的显式授权，不等于“只能消息开头调用” |

若要求第三种显式提名也不得触发，则原生字段不能承诺更严格语义，应标明不支持，不加 Skill 或提示词模拟。已加载正文仍可能留在上下文；该字段也不是禁止 Agent 用 Read/Bash 读取磁盘文件的访问控制。[显式提名语义](https://code.claude.com/docs/en/skills#where-you-write-the-skills-name)

Hub 必须解析 YAML：首行缺失 `---` 或 YAML 错误会使字段失效；未知字段会被忽略。不能仅搜索字符串。还须检测同名 skill 遮蔽 command、`skillOverrides` 与会话来源开关；官方没有逐项说明全部 overrides 与 command 字段组合，组合结果保留运行验收，不声称写入字段后任何会话都可用。[字段解析](https://code.claude.com/docs/en/skills#frontmatter-reference)、[可见性设置](https://code.claude.com/docs/en/skills#override-skill-visibility-from-settings)

### 3.4 权限与动态内容

命令正文里的内嵌 shell 语法会在提示词展开阶段执行，不能把它当纯文本展示后直接运行。`allowed-tools` 是临时授权提示，不是“只允许这些工具”的白名单；客户端权限、企业策略和当前模式仍会影响调用。Hub 应保留这些语义并在资产详情显示，初版生成模板不自动附加宽泛授权。[权限体系](https://code.claude.com/docs/en/permissions)

## 4. 自动发现：不能只扫描一个文件夹

以下矩阵是按当前文档整理的发现面，导入器应保留 `sourceKind`，不要把所有条目都当成 Hub 自有资产。

| 来源 | Hub 处理建议 | 需要识别的行为 |
|---|---|---|
| 用户配置目录 | 可导入；默认只管理明确接管的文件 | commands、skills、rules 与用户指令 |
| 项目 `.claude` | 可导入/部署 | 从实际会话目录与仓库上下文确定作用域 |
| 子目录 `.claude/skills` | 作为子目录作用域资产 | 某些技能在处理对应子目录文件后才出现 |
| `--add-dir` / `/add-dir` | 会话级外部来源 | 可加载 skills、commands、agents；不等同于普通文件访问授权 |
| 企业目录 | 只读观察 | macOS 管理指令位于 `/Library/Application Support/ClaudeCode/CLAUDE.md` |
| 插件 | 外部包来源 | 需已安装且在适用 scope 启用；调用可带插件命名空间 |
| claude.ai 同步 | 外部托管来源 | 不接管 `skills/synced`，本地编辑可能被下一次同步覆盖 |
| 内置技能、内置命令、MCP prompts | 冲突检测输入 | 不由普通文件删除操作管理 |

项目 skills 的启动扫描向祖先延伸到仓库根；更深的 skills 是按需发现。指令文件的祖先遍历另有规则，不能复用 skill 的“仓库根停止”逻辑。`--add-dir` 的配置发现也不能由 `permissions.additionalDirectories` 推断。[Skill 发现说明](https://code.claude.com/docs/en/skills#load-skills-in-monorepos-and-subdirectories)、[额外目录权限](https://code.claude.com/docs/en/permissions#additional-directories-grant-file-access-not-configuration)

**同名冲突需要单独建模。** 当前文档给出的普通 skills 顺序是企业优先于个人、个人优先于项目；同名 skill 优先于 command。根目录与嵌套技能可能通过限定名称同时存在，插件则有 `/plugin:skill` 名称。不要实现一个对四款客户端通用的“项目覆盖全局”算法。纯 command 的全部跨层冲突排列、祖先 commands 边界仍列入运行验收，不能把 skill 的每一条规则未经验证套用过去。

账号同步是额外的自动下载入口：当前本地终端在符合登录与设置条件时，可把账号技能下载到 `skills/synced`。这属于 Claude 自己的同步，不是对 Agent Hub 服务端的原生接入；Hub 不得向该目录部署。普通本地用户 skills 也不会因为写入 Mac 就自动出现在云会话。相关新增版本由官方 changelog 与文档共同跟踪。[发布记录](https://github.com/anthropics/claude-code/blob/1006c2e4f783f016963fb290d3eb4afaa2d448b1/CHANGELOG.md)、[技能来源](https://code.claude.com/docs/en/skills#skills-synced-from-claudeai)

## 5. Rules：作用域、加载与兼容

### 5.1 目标 Rules 只采用带 paths 的原生规则

本需求的 Rules 只对应 `.claude/rules/**/*.md` 中具有合法 `paths` 的路径条件规则。根/祖先 `CLAUDE.md`、`AGENTS.md`、`CLAUDE.local.md` 和无 `paths` 的 rule 属于启动指令或另一种加载机制；不转换成目标 Rules，不用于声称同等支持。发现器仍需列出它们，以解释额外上下文和冲突。[规则机制](https://code.claude.com/docs/en/memory#organize-rules-with-clauderules)

`paths` 匹配是 harness 控制的文件访问触发，不需要模型先决定“调用一条 Rule”。但正文仍是上下文指导，不是保证模型遵守的硬政策。

本产品的条件规则输出示例：

```markdown
---
paths:
  - "src/payments/**/*.ts"
---

金额运算必须使用项目约定的精度类型。
```

本产品编译器要求：合法 YAML、明确路径基准、只向 rule 写入受支持的 `paths`；不能把 Cursor/Antigravity 的 `alwaysApply`、`trigger` 直接写进来。无效 YAML 可能让原本期望的条件规则按无条件方式处理，因此格式错误必须在部署前阻止。用户全局规则的匹配基准与项目规则不同，应在预览中展示。[路径条件及 frontmatter](https://code.claude.com/docs/en/memory#path-specific-rules)

### 5.2 触发时机：匹配文件，不是任意目录读取

| 操作 | 当前官方依据 | 适配结论 |
|---|---|---|
| Read、Write、Edit 操作匹配文件 | 明确触发 path-scoped rule | 可声明原生支持 |
| Bash 受识别的单文件读取命令 | 明确触发，须满足读取识别条件 | 按命令及形态验收 |
| `ls` / `tree` / 仅浏览目录、`cd` | 没有声明这些动作触发路径 rule | 不声明支持；目录范围编译成目录内文件 glob |
| Glob/Grep 工具、任意脚本内部 open、带管道的 shell 读取 | 未获得等价触发保证 | 标未验证，不能由“底层读了文件”推导注入 |

Bash 读取识别包括 `cat`、`nl`、`bat`、`batcat`、`head`、`tail`、限定形式的 `sed -n 'X,Yp'`、`grep`、`egrep`、`fgrep`、`rg`；要求针对一个文件，没有管道/重定向。目录搜索 `rg pattern src/` 不等于单文件 `rg pattern src/a.ts`。[触发工具](https://code.claude.com/docs/en/memory#path-specific-rules)、[Bash 读取识别](https://code.claude.com/docs/en/tools-reference#edit)

例如 `src/payments/**/*` 表示访问该目录内匹配文件时加载，不表示 `ls src/payments` 就加载。确切“工具开始前还是返回后注入”、失败/拒绝访问是否注入、切换目录后已加载规则是否退出上下文，文档没有完整保证，保持未验证，不推导为目录进出自动装卸。

### 5.3 全局/项目、发现限制与优先级

- 项目 glob 基准是包含其 `.claude` 的目录；用户级 glob 基准是会话 primary working directory。全局的 `src/**/*` 在不同项目匹配不同文件树，并非 home 下的 src。
- rules 目录递归发现 Markdown；`agent-hub/` 只是文件组织，不改变基准。用户规则先于项目规则进入上下文，但后者不确定性覆盖前者，冲突时模型可能选择任一条。
- `--setting-sources` 排除 project 会禁用项目规则。文档记录 `2.1.211` 以前按需规则未遵守该排除的旧行为，不能跨版本保证。
- 兄弟 worktree 应从对应 worktree 启动或 `/cd` 切换。仅 `--add-dir` 并开启额外目录指令加载，官方仍只加载其中不带 `paths` 的规则，不能据此声称额外目录条件 Rules 可用。
- 指向工作目录外的 rules symlink 需要外部导入授权，而且批准后也只加载不带 `paths` 的规则；网络路径软链不加载。因此不能用“中央 rules 目录软链到全部项目”实现目标 Rules。首版把条件规则真实写入每个项目或原生用户规则目录。[作用域](https://code.claude.com/docs/en/memory#path-specific-rules)、[额外目录](https://code.claude.com/docs/en/memory#load-from-additional-directories)、[软链限制](https://code.claude.com/docs/en/memory#share-rules-across-projects-with-symlinks)

### 5.4 AGENTS.md 新旧差异：仅作兼容观察

官方发布记录明确：`2.1.277` 加入 AGENTS.md 自动支持，`2.1.281` 扩大到原来受限的云供应商/遥测配置会话。当前默认是 fallback，不是无条件同时加载 CLAUDE.md 与 AGENTS.md。[固定发布记录](https://github.com/anthropics/claude-code/blob/1006c2e4f783f016963fb290d3eb4afaa2d448b1/CHANGELOG.md)

适配器必须检查：

- 工作目录或祖先是否存在 `CLAUDE.md`、`.claude/CLAUDE.md`、`CLAUDE.local.md`；这些文件会影响默认 AGENTS.md fallback。
- 用户是否改了 Project instructions 模式，或关闭负责 AGENTS.md 的内置插件。
- 不把 `AGENTS.override.md`、`AGENTS.local.md` 或 `.agents/` 当成 Claude 的同等发现入口。
- 老版本的 `CLAUDE.md` 引用 `@AGENTS.md` 与新版本原生读取要区分，避免再注入重复内容。

**重要产品后果：** 若 Hub 为“方便写入规则”而新建 `CLAUDE.md`，可能令一个原来依赖 AGENTS.md 的项目停止默认读取 AGENTS.md。本轮仅创建带 `paths` 的 `.claude/rules/agent-hub/*.md`，不为实现 Rules 新建根指令。此处是根据官方行为推导出的产品策略。[AGENTS.md 行为](https://code.claude.com/docs/en/memory#agentsmd)

### 5.5 导入与跨客户端

官方提供 `/import codex|gemini|cursor`，这是用户发起的迁移操作，不代表 Claude 会持续自动扫描这些客户端目录。`/init` 的导入建议也不等于自动双向同步。[命令参考](https://code.claude.com/docs/en/commands)

Hub 必须区分三种概念：Claude 原生自动发现、本产品把外部资产转换后部署、用户在 Claude 中执行 `/import`。一个源被转换复制到 `.claude` 后，是新的本地条目，不应伪装成持续连接的源。

## 6. 插件与独立文件

插件的组件放在插件根下的 `commands/`、`skills/` 等位置，`.claude-plugin/plugin.json` 放 manifest；不能把组件塞进 `.claude-plugin/`。manifest 自定义路径会影响默认目录如何被采用，导入插件需要解析 manifest，不能只扫标准目录。[插件清单参考](https://code.claude.com/docs/en/plugins-reference)

已安装插件还有启用 scope 与当前会话加载状态。只把一个插件目录写到磁盘不等于已经启用；普通 command/skill 文件则无需为此强制包装插件。Hub 第一版采用独立文件部署，插件作为只读来源与未来可选发布格式。[插件加载说明](https://code.claude.com/docs/en/plugins)

## 7. 修改后的生效策略

| 修改 | 官方已知行为 | Hub 的状态表达 |
|---|---|---|
| 普通个人/项目 `SKILL.md` 新增、编辑、删除 | 支持热发现；可用 `/reload-skills` 补充刷新 | `filesApplied`；提示客户端刷新，未经运行检查不标 `verified` |
| 已经调用过的 skill 正文 | 内容已进入对话；磁盘更新不保证清除旧上下文 | 提示重新调用；严格验证使用新会话 |
| commands 文件 | 不宣称和 skills 热更新完全相同；额外目录 commands 文档明确不 watch | 初版提示重开会话验证 |
| CLAUDE.md / rules | 已加载的会话上下文与新磁盘内容应区分 | 初版提示新会话；不宣称立即替换当前上下文 |
| 插件组件 | 存在 `/reload-plugins` 与重启路径 | 标注插件刷新需求 |

技能自动热重载在 `2.1.0` 发布说明已有明确记录，`/reload-skills` 在 `2.1.152` 加入。后续还有上下文重发行为调整，所以“热更新”也必须记录版本。[发布记录](https://github.com/anthropics/claude-code/blob/1006c2e4f783f016963fb290d3eb4afaa2d448b1/CHANGELOG.md)

规则作为提示上下文，不是强制权限策略；禁用文件也不能承诺从已存在的对话里撤回其内容。Hub 的成功条件首先是准确落盘，客户端加载需另外确认。

## 8. 服务端编译与 Swift 部署约束

以下均为 Agent Hub 设计建议，不是 Claude 官方 API：

1. `detect` 读取客户端版本、用户显式配置的 Claude home、项目路径及已知限制，禁止修改企业受管配置。
2. `discover` 输出文件来源、scope、可调用名、可见性、内容哈希与可能的覆盖关系；未知会话开关标为未知，不猜测。
3. 服务端 `compile` 将 Command/Prompt 原生 commands 文件与 Skill 目录分别生成；commands 强制合法 `disable-model-invocation: true`；Rules 强制明确 `paths`，没有受支持触发条件就拒绝编译，不降级为启动指令；正文不擅自改写。Swift 负责本地输出 schema 与包的二次校验，不内置另一套内容转换逻辑。
4. `plan` 对既有文件比较，只接管已授权的产物；本轮 Rules 部署不修改根指令，也不更改 AGENTS.md fallback。
5. `apply` 下载 S3 包到临时目录、校验后写入目标目录；不依赖长期完整资产缓存。
6. `verifyFiles` 检查存在性、内容哈希、文件包完整性；`verifyRuntime` 独立记录具体 Claude 版本和会话结果。
7. `remove` 只清理 Hub 管理且未被外部改写的输出；不删除 `skills/synced`、插件缓存或用户自建同名文件。

已部署的 command/skill/rule 文件是 Claude 消费所必需的安装产物，不能因为“最小缓存”而在下载后删除；Hub 只需另存最小部署收据，而不维护第二份完整资产库。

## 9. 待执行的隔离验收

这些是验收用例，**本次未执行，不能据此声称运行通过**。在临时 HOME/`CLAUDE_CONFIG_DIR` 与临时 Git 仓库中执行，避免污染真实配置；记录 `claude --version`、文件布局和会话证据。

| ID | 场景 | 需要检查 |
|---|---|---|
| CC-01 | 项目/全局各放一个 commands 文件 | `/` 菜单、准确命令名、参数展开 |
| CC-02 | commands 嵌套子目录 | `/frontend:component` 可调用 |
| CC-03 | 同名 command、skill、个人与项目交叉组合 | 实际运行来源，与预测冲突表一致 |
| CC-04 | 祖先及子目录 `.claude/commands` | 从根/子目录启动的发现边界；访问子目录后的变化 |
| CC-05 | skill 新增/编辑/删除 | 热更新、`/reload-skills`、旧正文是否仍在上下文 |
| CC-06 | 根指令与带 `paths` 的 rules 分离 | 根指令只作对照；目标 Rule 启动时不加载，Read/Write/Edit 匹配文件时加载 |
| CC-07 | 仅 AGENTS.md；再添加 CLAUDE.local.md | fallback 变化；两个 instruction 模式 |
| CC-08 | `.agents/skills`、其他客户端目录 | 验证不会被误报为 Claude 原生技能来源 |
| CC-09 | `--add-dir` 与 settings additionalDirectories | 文件权限和配置加载的差异 |
| CC-10 | `CLAUDE_CONFIG_DIR`、软链、worktree | 实际路径、重复发现、跨目录读取限制 |
| CC-11 | 新装插件与账号同步技能同名 | 命名空间、只读来源、刷新状态 |
| CC-12 | Hub 卸载与外部修改冲突 | 不误删用户文件，不触碰账号同步目录 |

新增严格语义验收：

| ID | 场景 | 需要检查 |
|---|---|---|
| CC-13 | 原生 command 禁止隐式调用 | 无斜杠提名时不调用；强行 Skill 调用被阻止；消息开头正常；句中提名独立记录 |
| CC-14 | command 字段与配置 | YAML 错误、user-invocable false、skillOverrides、同名 skill、来源关闭不会被标正常支持 |
| CC-15 | 目录与文件操作区分 | ls/tree 不作成功标准；Read/Write/Edit 与单文件 Bash 分组；管道、搜索工具、脚本作未知边界探测 |
| CC-16 | 全局/项目路径基准 | 两项目相对 glob、规则组织目录、worktree 切换、多个条件规则累积 |
| CC-17 | 外部规则目录 | 外部 symlink、额外目录开关不误报条件 Rules 支持；真实文件作正对照 |
| CC-18 | Rule 生命周期 | 首次触发、更新后访问、删除、转向不匹配文件、compact、新会话分别记录，不假设自动卸载 |

运行验证可在隔离配置添加只记录事件的 `InstructionsLoaded` hook：检查 `load_reason=path_glob_match`、`globs`、`trigger_file_path`，区别 `session_start`、`nested_traversal`、`compact`。该 hook 是验收观测工具，不能阻断/修改加载，不是产品实现 Rules 的替代机制。模型声称“遵守规则”不足以证明 harness 真的加载。[官方事件契约](https://code.claude.com/docs/en/hooks#instructionsloaded)

## 10. 证据清单与限制

| 证据 | 用途 |
|---|---|
| [官方 Skills](https://code.claude.com/docs/en/skills) | command 兼容、技能来源、frontmatter、名称与调用 |
| [官方 Memory](https://code.claude.com/docs/en/memory) | 路径规则触发、基准、软链限制；启动指令仅作区别与兼容观察 |
| [官方 Tools reference](https://code.claude.com/docs/en/tools-reference#edit) | 可识别为读取的 Bash 命令形态 |
| [官方 Hooks](https://code.claude.com/docs/en/hooks#instructionsloaded) | 加载观测事件与触发文件字段 |
| [官方目录说明](https://code.claude.com/docs/en/claude-directory) | 配置 home、磁盘结构、插件目录 |
| [官方 Commands](https://code.claude.com/docs/en/commands) | `/import`、`/init`、诊断与刷新入口 |
| [官方 Settings](https://code.claude.com/docs/en/settings) | 本地/项目/用户/企业配置层，不与自然语言规则混淆 |
| [官方 Permissions](https://code.claude.com/docs/en/permissions) | 授权与附加目录，不把提示当权限 |
| [官方插件说明](https://code.claude.com/docs/en/plugins) | 插件安装、启用 scope、会话加载 |
| [官方插件 manifest](https://code.claude.com/docs/en/plugins-reference) | 非默认组件路径与打包布局 |
| [固定 commit 官方仓库](https://github.com/anthropics/claude-code/tree/1006c2e4f783f016963fb290d3eb4afaa2d448b1) | command 实例与版本变化交叉验证 |

官方站点为滚动文档；已引用的新版本行为不可外推到所有已安装版本。部分 `.md` 直接下载被站点返回 403，已改用可读取的官方网页与克隆的官方公开仓库交叉核查。没有客户端运行证据的项保持“文档确认”或“待验收”，尤其是纯 commands 的全部加载/热更新边界。
