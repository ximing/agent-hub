# Codex CLI 原生资产能力核查

调研日期：2026-11-22。主要对象是 **Codex CLI 的交互 TUI**；`codex exec`、IDE、桌面及远程 app-server 不共享所有 UI 入口。本文按用户重新明确的定义核查，不使用 Skill 模拟 Command，也不使用 AGENTS.md 或执行权限策略模拟 Rules。

- **Command / Prompt 模板**：由人主动通过客户端原生入口调用的自定义文本模板。进一步区分任意命名 `/name` 和编号模板。
- **Rules**：harness 因读取目录/文件而按范围自动加载的上下文规则；启动/CWD 指令链不计入。
- **Skill**：客户端原生发现并按任务使用的技能目录包，作为独立资产。
- `native_limited` 表示真实原生功能但有限制；`unsupported` 仅用于已核查版本与机制；资料不足用 `unknown`，运行验证另记 `runtimeVerified`，不混入支持状态。

## 1. 核查方法与版本边界

- **官方文档**：读取当前 Skills、AGENTS.md、CLI slash commands、Custom Prompts 页面。
- **官方源码**：实际 shallow clone `openai/codex` 到临时目录；没有安装或修改用户配置。
- **主分支快照**：`cf3ff1530d821ec2d26452da4971d8e3e7d18d25`，提交时间 2026-11-22。
- **稳定版对照**：GitHub latest release 为 `rust-v0.171.0`，发布日期 2026-11-20；同时 fetch 此 tag，其 annotated tag 对象为 `295eca93394bb83a6ec8e0841033f3997f97fcbd`，解引用后的 commit 为 `ccf9be8cc458bd6b8336fe84d68d8893f2691a5e`。本文重点检查的 skill roots、skill parser、explicit selection、AGENTS 加载、全局指令 provider、TUI slash commands、插件 command migration、skills watcher 文件，在这个 tag 与上述 HEAD 之间没有差异。
- **本机检查**：只运行 `codex --version`，输出 `codex-cli 0.170.0`。没有执行模型请求、TUI 交互、账户操作或全局文件写入。因此本文是文档与源码验证，不能称为四端运行验收。
- 官方通用手册下载此前返回 HTTP 403，改用可读取的官方专题文档。资料有差异时，下文同时记录文档说法与固定源码版本，不把主分支能力默认套到所有已安装客户端。

证据：[稳定版发布](https://github.com/openai/codex/releases/tag/rust-v0.171.0)、[固定源码树](https://github.com/openai/codex/tree/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e)。

## 2. 当前结论：不要将不同机制互相代替

| 能力 | Codex CLI 0.171.0 结论 | 作用域与入口 |
| --- | --- | --- |
| 任意命名、文件注册的自定义 `/name` | `unsupported` | 未注册 `.codex/commands/*.md`；内建 `/review` 等不是用户注册点 |
| 旧 `/prompts:name` 模板 | 当前版本 `unsupported`；历史版本另查 | 旧 `$CODEX_HOME/prompts/*.md` 不能作为当前部署路径 |
| 原生编号 Prompt presets | **`native-supported-limited`** | `/presets` 后按 `0`–`9`；公开 TOML 配置；全局及可信项目层可配置 |
| Skill | `native-supported` | `/skills`、`$name`、按任务选择；全局/项目目录 |
| 读取目录/文件时按范围自动加载 Rules | 核查版本 `unsupported` | 没有与 `paths/globs` 文件访问触发等价的原生上下文规则机制 |
| Hub 内的 Prompt 搜索、复制、填参 | Hub 功能，无须 Codex 原生扩展 | 不据此声称已注册 Codex 命令 |

**重要纠正：Codex 不能被概括成“完全没有人主动调用的自定义模板”。当前 `/presets` 就是原生模板能力，而且配置字段有官方文档，不是私有 hack。** 但它不等同 Claude Code 的自由命名命令目录，也不能用技能选择冒充命令。

## 3. Command / Prompt：当前 presets 与历史 custom prompts

### 3.1 `/presets` 是真实原生能力

官方 CLI 文档描述在 `/presets` 中新建提示词或已有斜杠命令，并通过编号启动。官方 Configuration Reference 公开 `tui.presets.<digit>.input`、`label`，当前固定源码也有 schema、解析、校验、持久化和 TUI 调用实现。

| 项目 | 已核查行为 |
| --- | --- |
| 槽位 | 总共 10 个，键必须是 `0`–`9` 中的一位数字 |
| 正文 | `input` 非空，最大 8,000 UTF-8 bytes；不是 8,000 个汉字 |
| 标签 | `label` 是选择器显示名称，不创建 `/label` 命令 |
| 执行 | 用户打开 `/presets` 并按编号；文本按普通用户输入提交，已有 slash command 走原生解析 |
| Shell | 以 `!` 开头的 shell 输入明确不支持 |
| 参数 | 当前 recall 路径原样提交 `input`；没有旧 `$ARGUMENTS` / `$1` / 命名变量替换器，不承诺原生参数模板语义 |
| Skill 依赖 | 无；不需要 SKILL.md 或 openai.yaml |
| 生效 | 启动时读取有效配置；TUI 自身保存可即时更新本地状态；外部编辑运行中热重载未做运行验证，保守要求重新启动 TUI |

以下仅为格式示例，本次没有写入真实配置：

```toml
[tui.presets.3]
label = "检查改动"
input = "检查当前工作区的修改，列出问题位置、影响和修复建议。"
```

全局文件通常为 `$CODEX_HOME/config.toml`；当前还支持选择独立 profile 配置文件，应解析用户当前启用的配置。项目文件为 `<project>/.codex/config.toml`，嵌套 `.codex/config.toml` 按项目根到 CWD 的配置层规则合并，仅受信任项目层会加载。

**作用域证据等级**：官方配置说明给出全局/项目层与优先级；源码将合并后的 `tui` 交给 `LocalSettings`，presets 没有像音频设置一样排除项目层。因此“可信项目 preset 可加载”为文档与源码结论，本次未启动 TUI 实测。TUI 新建/修改默认写当前用户配置；来源是项目、CLI override 等外部配置层的槽位会被 TUI 拒绝直接改写，要求编辑来源配置。

同一编号按配置层合并；项目层优先于用户层。由于 TOML 表逐字段合并，项目只写 `input` 可能继承下层 `label`。编译完整槽位时应同时输出 `input` 和 `label`（需要清空标签时写空字符串）。Hub 必须记录槽位来源、冲突与占用，不能把 10 个槽当无限资产注册表，更不能覆盖无所有权的用户槽。

**适配接口判断**：这是已公开的配置文件契约，可设计为 `codex-cli/preset` 原生目标，不必操纵 UI 或调用内部 Rust `quick_dials` 字段。对外 TOML 键是 **`presets`**，不是 `quick_dials`。当前证据验证到 0.171.0，未确认最早引入版本，也未取得跨版本永久稳定保证；需按检测到的版本/schema 启用。它不承诺在 `codex exec`、IDE 或桌面 UI 有同样入口。

证据：[CLI `/presets` 文档](https://learn.chatgpt.com/docs/cli/slash-commands#reuse-prompts-and-commands-with-presets)、[公开配置字段](https://learn.chatgpt.com/docs/config-file/config-reference)、[配置层与信任](https://learn.chatgpt.com/docs/config-file/config-basic)、[类型和 serde 字段](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/config/src/types.rs#L870)、[实际 recall](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/tui/src/chatwidget/quick_dials.rs#L193)、[LocalSettings](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/tui/src/local_settings.rs)、[写入和外部来源保护](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/tui/src/app/quick_dials.rs)、[对应源码测试](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/tui/src/app/tests/quick_dials_tests.rs)。

### 3.2 旧 custom prompts：版本证据不能过度推断

1. 官方历史文档仍保留 deprecated custom prompts：全局 `$CODEX_HOME/prompts/*.md`、`/prompts:name`，有历史 frontmatter 与参数替换说明。**网页仍存在不证明当前 TUI 仍支持。**
2. OpenAI 仓库维护者在 issue #15972 明确表示功能在 **0.117.0** 被移除。该 issue 的用户复现也是升级到 0.117.0 后原入口消失。
3. **交叉核查发现：0.117.0 的 `core/src/custom_prompts.rs`、旧 `tui/src/chatwidget.rs` 中的 `ListCustomPrompts` 请求，以及 `chat_composer.rs` 的 prompt 参数展开与测试仍存在。** 因此不能写“0.117 删除了所有相关源码”。该版 release 说明 app-server TUI 开始默认启用，并包含旧路径的弃用提示改动。维护者声明支持“默认 CLI 功能退场”，并不证明所有旧代码路径/非默认模式在该版本都不可用。
4. 本文实际 clone 的 **0.171.0** 命令注册/加载代码中已没有旧 custom prompts 注册路径。当前能力结论不依赖“仅一个旧 issue”或“只搜索网页标题”。旧版是否可通过非默认 TUI 保留行为未运行验证；不建议将其作为新产品基线。

已尝试额外 fetch 0.116/0.117 tag，遇到 Git HTTP/2 错误，GitHub compare API 也被限流；因此未声称已完成这两个版本完整源码 diff。已从官方 raw 源读取两版旧 loader，以及两版 TUI chatwidget/chat_composer，确认残留事实；仍待确定完整删除 commit 及所有历史模式的最后支持版本。

证据：[历史 Custom Prompts 页](https://learn.chatgpt.com/docs/custom-prompts)、[维护者声明](https://github.com/openai/codex/issues/15972#issuecomment-4143020048)、[0.117.0 release](https://github.com/openai/codex/releases/tag/rust-v0.117.0)、[0.116.0 旧 loader](https://github.com/openai/codex/blob/rust-v0.116.0/codex-rs/core/src/custom_prompts.rs)、[0.117.0 仍存在的 loader](https://github.com/openai/codex/blob/rust-v0.117.0/codex-rs/core/src/custom_prompts.rs)、[0.117 旧 TUI 列表请求](https://github.com/openai/codex/blob/rust-v0.117.0/codex-rs/tui/src/chatwidget.rs#L1486)、[0.117 旧 TUI 模板展开](https://github.com/openai/codex/blob/rust-v0.117.0/codex-rs/tui/src/bottom_pane/chat_composer.rs#L2361)、[当前命令表](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/tui/src/slash_command.rs)。

## 4. Skill 自动发现目录

### 4.1 首选目录与兼容目录

| 来源 | 读取位置 | 产品建议 |
| --- | --- | --- |
| 项目通用目录 | 从当前工作目录到项目根之间，各级 `.agents/skills/` | 项目部署首选 |
| 用户通用目录 | `~/.agents/skills/` | 全局部署首选；它不是 `CODEX_HOME/skills` |
| 旧用户目录 | `$CODEX_HOME/skills/`，默认 `~/.codex/skills/` | 源码明确保留兼容；可导入与检测，默认不双写 |
| 项目配置层目录 | 相应 `.codex/skills/`，由配置层提供 | 源码有读取逻辑；作为兼容扫描，不做默认输出 |
| 管理员目录 | 系统配置层的 `skills/`，文档常见 `/etc/codex/skills/` | 只读展示；第一版不管理 |
| 内置技能 | Codex 安装的系统技能缓存 | 只读展示；不接管其文件 |
| 启用插件 | 插件声明并解析出的 skill roots | 单独标记来源，不冒充用户部署 |
| 运行时额外根目录 | host/app-server 传入的 extra roots | 不能假设所有前端都提供相同设置入口 |

官方目录建议以 `.agents/skills` 为主。源码保留 `.codex/skills` 兼容，因此只观察旧目录“还可用”不能推导新方案应继续使用旧目录。

普通项目根默认由 `.git` 定位，也支持 `project_root_markers`；未找到根时只看当前目录；不会默认无限向文件系统根上溯。目录链上的 skill root 被发现后，会在 skill root 内部扫描技能包，这与“递归扫描整个项目的所有子项目”不同。

证据：[官方本地技能目录](https://learn.chatgpt.com/docs/build-skills#where-to-save-skills)、[固定版 roots 实现](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/ext/skills/src/host_roots.rs)。

### 4.2 扫描规则、软链接与深度

已检查的本地 host loader：

- 以精确文件名 `SKILL.md` 识别技能；不要生成 `skill.md` 并依赖 macOS 大小写不敏感行为。
- 普通用户/项目/admin skill root 允许递归扫描，用户和项目技能目录软链接会跟随。
- root 以下的隐藏子目录跳过。不要把可调用技能藏在 `.disabled/` 然后仍宣称已启用。
- 当前递归上限为 6，单 root 目录数上限 2,000、条目数上限 20,000。达到上限会告警；这些是实现限制而不是业务容量承诺。
- 某些 Agent Plugin 采用直接子目录发现模式，不能把普通 skills 的递归规则套用到所有插件格式。
- 相同实际路径会去重；软链接的规范化路径参与身份识别。

证据：[发现实现](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/ext/skills/src/loader/discovery.rs)、[host loader](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/ext/skills/src/loader/host.rs)、[扫描常量](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/ext/skills/src/loader/mod.rs)。

### 4.3 同名冲突不是“项目覆盖全局”

两个不同路径的 skill 可以拥有同一 `name`，不会合并正文。loader 按路径去重，排序会考虑 Repo/User/System/Admin，但排序不等于按名称覆盖。

更重要的是，显式选择代码要求普通文本 `$name` 的名称匹配无歧义。多个启用技能同名时，不能保证裸 `$name` 命中想要的那份。UI 的结构化选择可以携带路径，消除这种歧义。

Agent Hub 应在部署前展示同名冲突，建议唯一命名或显式选择目标路径；不要自动删除另一个作用域的技能，更不能在 UI 中虚构统一的项目覆盖规则。

证据：[路径去重与排序](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/ext/skills/src/loader/host_merge.rs)、[名称/路径选择实现](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/skills/src/selection.rs)。

## 5. Skill 格式与元数据（仅适用于 Skill 资产）

```text
.agents/skills/check-changes/
├── SKILL.md
├── agents/openai.yaml     # 可选
├── references/           # 可选
├── scripts/              # 可选
└── assets/               # 可选
```

`SKILL.md` 使用 YAML frontmatter，编译器应要求有效的 `name`、`description`，然后放 Markdown 正文。源码还读 `metadata.short-description`；虽允许缺 name 时回退目录名，产品不要依赖此宽松行为。name 长度上限 64 字符。未知 frontmatter 被接受不等于执行 Claude 的 `argument-hint`、`context: fork` 等语义。

`agents/openai.yaml` 可携带界面元数据、依赖及技能 policy。`allow_implicit_invocation: false` 是技能的调用策略，**本项目不据此把 Command 变成 Skill**。可选元数据解析失败可能被忽略但仍加载技能，所以使用此策略的真实 Skill 需要校验 YAML。工具依赖也不等于获得工具凭证。

初始目录把技能元数据暴露给模型，正文按需加载；references、scripts、assets 不会因存在就全部注入或执行。源码没有为普通 skill 提供与旧 custom prompts 等价的参数插值契约。

证据：[Skills 文档](https://learn.chatgpt.com/docs/build-skills)、[frontmatter parser](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/skills/src/parser.rs)、[元数据 schema](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/skills/src/metadata.rs)、[元数据错误处理](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/ext/skills/src/loader/metadata.rs)。

## 6. Rules：严格定义下的能力缺口及排除依据

### 6.1 AGENTS.md 是启动/CWD 指令链，不是文件访问规则

官方说明 Codex 在工作开始前建立根到 CWD 的指令链。当前源码 `AgentsMdManager` 在启动/请求边界准备快照，缓存键包括环境选择、项目 trust 和预算；不是每次 read/exec 访问文件时按该路径寻找匹配规则。核查 `agents_md.rs`、manager、session 调用点与工具层，未见 glob/path-scoped 上下文规则注册和文件读取触发注入机制。

例如从仓库根目录启动，之后工具读取 `src/payments/x.ts`，不能据此声称 harness 会自动把 `src/payments/AGENTS.md` 作为文件范围规则注入。模型被自然语言要求自行寻找/遵循嵌套 AGENTS，也不等于 harness 的自动加载保证。改变会话 CWD/执行环境选择导致指令快照更新，是另一种触发语义。

作为排除依据保留其事实，不作为本项目 Rule 部署方案：

| 层级 | AGENTS 选择与行为 |
| --- | --- |
| 全局 | `$CODEX_HOME/AGENTS.override.md` 优先，非空才使用，否则回退 `AGENTS.md` |
| 项目 | 项目根到 CWD 每级最多一份，依次候选 `AGENTS.override.md`、`AGENTS.md`、配置的 fallback |
| 合并 | 根到深层拼接；更具体的指导处理冲突，不是访问文件时按 glob 切换 |
| 项目空 override | 源码先选存在文件再读内容，空 override 可遮住同目录 AGENTS；不能与全局空文件回退混为一谈 |
| 信任/预算 | 显式不信任项目不读项目指令；项目文件预算默认 32 KiB；全局/线程指令不机械扣减项目预算 |
| 更新 | 官方建议重启；源码有请求边界与缓存逻辑，不能承诺任意文件变化即时触发 |

结论为 **0.171.0 的本项目 Rules 能力 `unsupported`**，而不是泛称 Codex “没有任何规则”。不能把本项目 Rule 编译到 AGENTS.md，即使目录层级看起来接近，也不能静默扩大加载时机与范围。

证据：[官方 AGENTS 发现说明](https://learn.chatgpt.com/docs/agent-configuration/agents-md)、[目录链加载](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/core/src/agents_md.rs)、[快照缓存和触发条件](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/core/src/agents_md_manager.rs)、[请求准备调用点](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/core/src/session/mod.rs#L4485)、[全局 provider](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/codex-home/src/instructions/mod.rs)。

### 6.2 官方称为 Rules 的 `.rules` 是执行策略

官方 Rules 页描述 `rules/*.rules` 和 Starlark 风格 `prefix_rule(...)`：在命令执行授权时匹配参数前缀，决定 allow/prompt/forbidden。用户层常见 `~/.codex/rules/default.rules`，可信项目配置层也可加载。

它不负责在模型读取某目录/文件时注入自然语言规则。**名称相同不代表产品语义相同**，不能把本项目 Rule 正文写入 `.rules`；也不使用自定义 hook/MCP/Skill 注入器伪装成原生 Rules。

证据：[官方执行 Rules](https://learn.chatgpt.com/docs/agent-configuration/rules)、[执行策略装载](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/core/src/exec_policy.rs)、[格式与测试](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/execpolicy/README.md)。

## 7. 自动发现、显式导入和运行文件

| 内容 | Codex 行为 | 产品表达 |
| --- | --- | --- |
| 规范目录下 SKILL.md | 原生发现 | 分开显示文件已安装与客户端已发现 |
| 公共 `.agents/skills` | 其他 Agent 写入也可能被发现 | 显示共享目录；无法仅凭客户端绑定实现隔离 |
| `.claude/commands` / `.claude/skills` | 不在本文核查的 Codex 通用 roots 中按 Claude 目录自动读取 | Hub 导入和 Codex `/import` 都是显式迁移动作 |
| 已安装插件的 commands | 部分兼容路径转成 skills | 不满足本项目原生 Command 定义，不采用该转换 |
| 旧 prompts | 失效历史来源 | 可入库保留内容，不能显示当前已注册 |
| S3 私有对象 | Codex 目录扫描不读取 S3 URL | Swift 需下载实际运行文件；S3 是分发存储 |

官方支持发现 skill 文件变化；当前 app-server watcher 有 `skills/changed` 通知与 10 秒生产节流。Hub 无须嵌入 app-server：服务端编译后由 Swift 下载落盘，Codex 自己发现。若 Hub 后续增加 app-server 只读状态检查，应作为可选检测功能，不能把连接 app-server 作为部署 prerequisite。配置变更、远程环境、本地文件写入状态仍分开处理。

完整技能包留在本地运行目录是客户端必要输入，不是可随意清除的额外缓存。preset 必须留在对应本地 config；不要求保留第二份完整资产库。Mac 的安装成功不代表远程 thread 或云容器已同步。

证据：[Skills 文档](https://learn.chatgpt.com/docs/build-skills)、[watcher](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/app-server/src/skills_watcher.rs)、[插件 command migration](https://github.com/openai/codex/blob/ccf9be8cc458bd6b8336fe84d68d8893f2691a5e/codex-rs/core-plugins/src/command_migration/plugin.rs)。

## 8. 对 Agent Hub 方案的约束

1. 保留 Skill 的原生文件适配。不要把 Command/Prompt 编译成 skill，不要把 Rule 编译成 AGENTS 或 exec-policy。
2. Command/Prompt 可列出 **Codex 原生编号 preset** 供评审；目标类型明确为 `codex-cli/preset`，调用方式显示 `/presets → 编号`，不是 `/slug`。
3. 若启用 preset 适配，服务器编译返回限长校验、目标配置字段和完整槽位数据；Swift 读取当前 TOML、验证版本与项目 trust、处理所有权冲突、做字段级合并/原子写入。不能服务端生成整个 config.toml 覆盖本地配置。
4. 管理面资产数量不受槽数限制，但每个有效 Codex TUI 配置只有 10 个原生槽；超额显示不可部署，不能静默换成 Skill 或剪贴板后标记为原生安装。
5. Project preset 依据启动/当前配置 CWD 层选择，不能承诺在读取任意另一项目文件时自动切换 preset。
6. Rules 面板保留原始资产和范围设置，但 Codex 目标明确不支持；不生成假生效文件。不支持只约束该目标，不妨碍同资产部署到其他支持的 Agent。
7. Hub Prompt 的索引、复制、服务端填参是独立功能；这些便利能力不改变 Codex 原生参数支持判断。
8. 已安装、客户端已发现、可调用、运行中已加载是不同状态。源码调研不能作为用户机器运行成功的凭据。

## 9. 未验证项和后续验收（本次没有执行）

所有运行用例用隔离临时 home/项目，禁止修改真实用户配置；无需为文件发现测试发送模型请求。

| 用例 | 需要核验 |
| --- | --- |
| preset 全局 | schema 校验、10 个槽、UTF-8 bytes、启动后可见 |
| preset 可信项目 | 根与子目录 config 继承，同槽覆盖与 label 字段继承 |
| preset 外部来源 | TUI 对项目/CLI override 槽位的只读保护；Hub 来源展示 |
| preset 重载 | Swift 外部写入后运行中 TUI 是否刷新；未验证前建议重启 |
| preset 版本 | 最早引入版本、本机 0.170.0 具体兼容性；不要假定所有旧版都支持 |
| custom prompts 历史 | 0.117 各 TUI 模式差异与完全删码 commit；当前部署不依赖它 |
| skill 发现 | 项目/全局/嵌套 root、软链接、同名冲突、配置禁用与变化发现 |
| 非 CLI 表面 | IDE/桌面/远程是否提供 preset UI；不从 CLI 推断 |

此次完成的是官方文档与固定源码核查，运行验收状态均保持未执行。
