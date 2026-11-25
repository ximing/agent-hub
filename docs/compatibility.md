# 四款 CLI 的原生能力复核

复核日期：2026-11-22。仅覆盖 Claude Code CLI、Codex CLI、Grok Build CLI、Antigravity agy CLI。本轮重新访问官方文档并检查可用源码；三个子 Agent 分别复查 Claude/Codex/Antigravity，主 Agent 通过 CSI 和源码复查 Grok。未完成真实运行验收。

## 1. 定义与禁止替代

- **Command / 原生 Prompt**：用户主动调用的原生模板入口。不能生成 Skill 充数；可手动调用的 Skill 仍是 Skill。原生命令若默认允许模型调用，必须设置厂商提供的禁用机制。
- **Skill**：Agent 原生技能包，独立管理，不借其手动入口假装支持 Command。
- **Rules**：harness 因匹配目录/文件访问自动加载的规则；不含启动时整份注入的 AGENTS/CLAUDE/GEMINI、执行权限政策或让模型自己读规则的提示。
- **Prompt 资产库**：仍提供人检索、填参、复制。复制可用不等于 CLI 支持命令；绑定原生模板入口必须单独选择。

目录浏览（ls/tree）与读取目录内文件是不同事件。规则发现、条件激活、正文注入、模型遵守分别记录，不能互相替代。

## 2. 原生支持结论

| 能力 | Claude Code CLI | Codex CLI | Grok Build CLI | Antigravity CLI |
|---|---|---|---|---|
| 自定义命名 /name | 原生 commands 文件支持，必须禁用模型调用 | 当前不支持旧 prompts/任意 commands 文件入口 | 原生 commands 文件支持，必须禁用模型调用 | 独立原生命令未核实，Skill /name 不计入 |
| 用户主动 Prompt 模板 | 原生 Command | **原生有限支持 /presets 编号槽**，不是任意 /name | 原生 Command | legacy Workflow 的 CLI 发现和仅人工控制未核实 |
| Skill | 支持 | 支持；$name 属于 Skill | 支持 | 支持；/name 属于 Skill |
| 文件路径条件 Rules | 官方明确 paths 规则由特定文件访问触发 | 不支持本文机制；AGENTS 指令链及 exec policy 排除 | 已查公开实现不支持；当前发行二进制未实测 | 官方描述 glob 随文件交互激活，具体 CLI 工具/注入时点未核实 |
| 读子目录文件后追加发现配置 | 有嵌套发现机制，具体边界见专项 | 不能用启动指令链推定 | 动态 tracker 无生产调用者 | 官方明确不会因此追加发现子目录配置 |

“不支持”针对具体机制与已查版本；“未核实”不等于已证明不存在。App/IDE 能力不能外推给 CLI。

## 3. Command/Prompt 输出与限制

| CLI | 全局 / 项目 | 原生入口与限制 |
|---|---|---|
| Claude | 默认 ~/.claude/commands/*.md（遵循 CLAUDE_CONFIG_DIR） / .claude/commands/*.md | /name；子目录冒号命名；必须 disable-model-invocation: true。用户句中显式提及 /name 也可能授权当轮调用，不等于仅输入开头触发 |
| Codex | $CODEX_HOME/config.toml / 可信项目的 .codex/config.toml 中 tui.presets | 打开 /presets 后按 0–9 数字键；共 10 槽，正文最多 8,000 UTF-8 字节，不支持 ! shell；不能声明任意 /review 可用 |
| Grok | $GROK_HOME/commands/*.md（默认 ~/.grok） / CWD→仓库根各层 .grok/commands/*.md | /name；平铺，不支持 Claude 式子目录命名；必须 disable-model-invocation: true |
| Antigravity | 暂无已确认可部署的独立 Command 路径 | 不生成 Workflow 或 Skill 冒充确认支持；旧文件导入不等于部署有效 |

Codex 的 tui.presets.<digit>.input/label 是官方公开配置，原稿把它视为内部 quick_dials hack 不准确，已撤回。原生有限入口需要用户明确选槽，不占用已有槽，也不静默替换命名命令绑定。同槽逐字段合并，输出 input 和 label（无标签时空字符串）避免误继承。项目/CLI override 来源可能被 TUI 视为只读；Hub 只修改已授权的真实来源。外部改 TOML 的热重载未验收，先建议新会话/重启。详见 [Codex 专项](archive/research/codex.md)。

Claude/Grok 内部共用 Skill 解析模块是厂商实现细节；Hub 仍只写原生 commands 目录，不把 Command 改写到 skills。禁用模型调用是原生元数据契约，不是 OS 文件读取权限。

## 4. Skill 与 Rules 输出

下表列原生直接读取目录。通用 Skill 的开发默认布局采用 `.agents/skills` 单份实体包、Claude 逐包软链接与 Antigravity 全局 manifest，详见 [共享 Skill 布局](archive/research/shared-skills.md)；具体版本通过运行验收后才开放，不能将 Rules 的软链接限制套用到 Skill。共享解绑与语义校验按 [部署协议](deployment-protocol.md) 执行。

| CLI | Skill 项目 / 全局 | 本项目 Rules |
|---|---|---|
| Claude | .claude/skills / 有效 Claude home 的 skills | 项目 .claude/rules/agent-hub/*.md、全局 Claude home 的 rules/agent-hub/*.md；必须有非空有效 paths |
| Codex | .agents/skills / ~/.agents/skills | 无输出；不创建/改写 AGENTS.md、AGENTS.override.md、.codex/rules/*.rules 替代 |
| Grok | .grok/skills / $GROK_HOME/skills | 无输出；.grok/rules 的启动加载不等于访问触发，也不用 Skill paths 替代 |
| Antigravity | .agents/skills / ~/.gemini/config/skills；CLI 另有高优先级来源 | 已发现根中的 .agents/rules/*.md / ~/.gemini/config/rules/*.md，trigger: glob + globs；文档能力，CLI 运行链路待核实 |

Claude 官方列出的触发包括 Read/Write/Edit 与支持的单文件 Bash 读取，不能承诺任意脚本、目录列表或失败访问触发。全局 paths 基准为会话 primary CWD，项目为 .claude 所在父目录。外部 symlink 和 --add-dir 有额外限制；条件规则优先真实落盘，详见专项。

Antigravity 的**发现**由工作根、祖先和 manifest 决定；已发现规则的**激活**才随文件交互发生。从仓库根启动后，不能靠在未发现的子目录放 rules 就承诺读取时加载。always_on/model_decision/manual 不计为本次自动条件 Rules。

Grok 公开 main 的 AgentsMdTracker.check_path() 明确无生产调用者，启动规则加载器剥离 frontmatter。此前把函数存在写成动态加载支持是错误，已纠正。[Grok 证据](archive/research/grok-build.md)

## 5. 共享读取与部署门槛

1. Codex/Antigravity 项目 .agents/skills 共享只属于 Skill，不能用作 Command 兼容途径；异内容同路径阻止部署。
2. Grok 若兼容读到 Claude 条件规则并剥离 paths，会扩大范围。必须根据实际目录深度/版本识别并阻止，不以“接受降级”改成常驻规则。Claude 默认嵌套输出可避开已查 Grok 的平铺扫描，但不将此推定为所有版本隔离保证。
3. Command 要在已知实际读取者上维持显式调用限制，不能只验证菜单出现。
4. 既有 AGENTS/CLAUDE/GEMINI、企业和插件配置只读盘点；本产品 Rule 不接管它们，不自动改兼容开关。
5. 不支持的资产留在中心库并显示原因；Prompt 复制不能计为安装成功。

## 6. 能力与验证分开记录

- support：native / native_limited / unsupported / unknown。
- evidence：docs / source / runtime，可多选并记录 URL、commit、版本及日期。
- runtimeVerified：是否完成对应 CLI 版本运行验收；本轮全部 false。

禁止 Command→Skill、Rules→启动指令/Skill/custom hook 的兼容转换。没有 lossy 自动兜底；原生入口受限时拒绝不满足的绑定，只能另行选择满足限制的原生入口。

详细报告：[Claude](archive/research/claude-code.md)、[Codex](archive/research/codex.md)、[Grok](archive/research/grok-build.md)、[Antigravity](archive/research/antigravity.md)。运行门槛见 [验收计划](archive/plans/acceptance.md)。
