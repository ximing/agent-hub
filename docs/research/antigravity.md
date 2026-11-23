# Antigravity CLI（agy）资产机制复核

调研日期：2026-11-22。首版对象仅为 **Antigravity CLI / `agy`**；App、独立 IDE、IDE 扩展不在本适配器范围。资料为当日重新访问的官方文档与既有第三方源码快照。本机只执行了 `agy --version`、`agy --help`，版本为 **1.5.12**；没有发送模型请求，也没有执行发现、触发或热更新行为测试。

## 1. 先固定本项目的定义

- **Command / Prompt**：用户主动调用的原生自定义提示模板。Skill 即使出现在 `/` 菜单中，仍归 Skill；不得生成 `SKILL.md` 来宣称 Command 兼容。Prompt 的检索、展示与复制由管理客户端提供，不需要 `agy` 原生能力。
- **Skill**：可发现、按需加载的能力包，允许 CLI 原生提供手动入口。
- **Rules**：harness 在处理相关文件／目录时按条件自动激活的规则。`AGENTS.md`、`GEMINI.md` 和 `always_on` 是常驻指令；`model_decision` 是模型判断加载；它们均不能充当本项目所要求的文件访问触发 Rules。

本文件撤回早版“Command → Skill”的适配建议，也不再把发现 `AGENTS.md` 等同于实现条件 Rules。

| 资产 | 当前 CLI 证据结论 | 首版产品处理 |
|---|---|---|
| 原生 Command / Prompt 模板 | **待核实；尚无足够 CLI 原生模板机制证据** | 禁止原生部署；允许客户端索引／复制 |
| Skill | 官方明确支持项目／全局、渐进加载和 `/name` | 可实现独立 Skill 适配器，运行验收仍需完成 |
| 文件条件 Rules | 官方声明 `trigger: glob` 在与匹配文件交互时激活 | 标记“文档支持、实际读文件触发待验证”；不能宣称已满足严格验收 |
| 子目录规则随文件读取自动发现 | **官方明确不支持这种发现行为** | 根目录集中登记条件规则，或显式 manifest；不能按任意目录下沉推断 |

证据边界：后两行分别是“已发现规则的条件激活”和“规则文件从哪里发现”，不能混为一谈。[Rules](https://antigravity.google/docs/rules/)、[Customization discovery](https://antigravity.google/docs/customization-discovery/)

## 2. Command / Prompt：不能用 Skill 填补能力缺口

当前 CLI 的 slash 命令参考介绍内置命令；Skills 文档明确说 CLI 把 Skill 转成 `/skill-name`。这只证明 Skill 的入口，并没有给出独立自定义 Command 文件的目录、格式或解析协议。`agy --help` 中的 `--disable-slash-commands` 也只是 print 模式的展开开关，不证明存在可独立部署的模板类型。[CLI reference](https://antigravity.google/docs/cli/reference/)、[CLI skills](https://antigravity.google/docs/skills/#cli-skill-locations)

对原生自定义模板，目前 **未核实**：项目／全局落盘位置、frontmatter、参数占位符、同名优先级、何时刷新、是否仅人工调用。不能照搬 Gemini CLI 的 TOML commands，也不能照搬 IDE workflow 目录。不得输出猜测的 `.agents/commands/` 或 `~/.gemini/commands/` 作为 `agy` 支持路径。

### Legacy Workflow 的准确状态

| 问题 | 查到的证据 | 能得出的结论 |
|---|---|---|
| 是否弃用 | 官方迁移页明确 deprecated，暂继续工作 | “弃用”成立；不是“所有 CLI 版本已移除” |
| 原生 Workflow 在 `agy` 是否可发现、调用 | Workflow 专页标注 IDE；迁移页主要面向 App | **CLI 当前支持未核实**，不能外推 |
| 是否保证仅用户触发 | 迁移对照表把旧 Workflow 的 Autonomous Discovery 标为支持 | 不能承诺旧 Workflow 天生 manual-only；具体 CLI 隐式调用仍未核实 |
| 能否关闭旧 Workflow 的隐式调用 | 未找到旧 Workflow 对应的官方控制字段 | **未核实**，不能套用 Skill 字段 |
| `/migrate-workflows` | App 2.12.0+ 独有，明确不适用于 CLI / IDE | 不应在 CLI 操作说明中要求运行它 |
| `/run-workflow` | 当前 CLI 支持的 Python 多 Agent 编排能力 | 不等于旧 Markdown 模板加载机制 |

上述边界依据：[迁移说明](https://antigravity.google/docs/migration/workflows-to-skills/)、[IDE workflows](https://antigravity.google/docs/ide/workflows/)、[slash commands overview](https://antigravity.google/docs/slash-commands/)。其中 App 迁移扫描的 `.agents/workflows/`、`~/.gemini/config/global_workflows/` 等目录，只能作为历史导入线索；**不是当前 CLI 原生输出路径的确认依据**。

### 为什么 `disable-model-invocation` 不能解决这里的问题

官方插件 Skill 格式支持 `disable-model-invocation: true`，语义是禁止模型自动调用，让用户通过 `/name` 显式调用。但它控制的仍然是 **Skill**。本项目应仅在 Skill 设置中呈现它，不能将 Command 转成这种 Skill，也不能据此声称旧 Workflow 有相同开关。[Build plugins / Agent skills](https://antigravity.google/docs/build-plugins/#agent-skills)

## 3. Skill：独立支持，不计入 Command 覆盖率

| 范围 | CLI 官方路径 | 说明 |
|---|---|---|
| 项目 | `<workspace>/.agents/skills/<name>/SKILL.md` | 同时检查父目录至仓库根 |
| 全局共享配置 | `~/.gemini/config/skills/<name>/SKILL.md` | CLI 和 Antigravity App 共用 |
| CLI 额外全局根 | `~/.gemini/antigravity-cli/skills/<name>/SKILL.md` | CLI 读取，App 不读取 |
| CLI 额外共享根 | `~/.gemini/skills/<name>/SKILL.md` | CLI 读取，App 不读取；不要把 Shared 标签误解为所有 Agent 通用 |
| 插件 Skill | `~/.gemini/config/plugins/<plugin>/skills/<name>/SKILL.md` | 依插件启用状态；命名空间见下 |

文件使用 YAML frontmatter，至少明确 `name`、`description`；正文 Markdown，可带脚本、资源。CLI 既能按描述按需加载，也有 `/name` 入口；默认路径有 `.agent/skills` 兼容，但新写入应采用 `.agents/skills`。普通 Skills 页面允许 name 省略，插件规范更严格；生成器显式填写两项可避免差异。[Skills](https://antigravity.google/docs/skills/)、[Build plugins](https://antigravity.google/docs/build-plugins/#agent-skills)

同名 Skill 的官方优先级：CLI 两个额外全局根最高，其次仓库个人定制目录、workspace／manifest、`~/.gemini/config`／manifest、内置项。两个 CLI 额外根相互的顺序没有明确说明。manifest 的 exclude 不能屏蔽这两个根；插件使用 `<plugin>:<skill>` 名称。导入盘点必须同时检查这些位置。[Discovery precedence](https://antigravity.google/docs/customization-discovery/#which-customization-wins)

项目 `.agents/skills` 是实际共享的发现目录。在 Codex 也读取该位置的环境里，同一路径无法同时承载两份不同内容。**推论／设计约束**：不要把“目标客户端勾选框”当作文件系统隔离；同一实路径内容一致才可合并部署，存在差异则拒绝覆盖或另选经过验证的独立入口。Antigravity 可用 discovery manifest 引用自有目录，但 manifest 对其他 CLI 的识别情况需各自确认。

## 4. Rules：只把文件条件激活纳入目标能力

### 4.1 发现路径与格式

| 范围 | 条件 Rules 文件 | 刷新 |
|---|---|---|
| 项目 | `<workspace 或其父目录>/.agents/rules/*.md`，止于仓库根 | 官方说明下一 turn 重新读取 |
| 全局 | `~/.gemini/config/rules/*.md` | 同上；全局来源不表示 always-on |
| manifest | 项目 `.agents/rules.json` 或全局 `~/.gemini/config/rules.json` 指向的规则 | 保留文件自己的 trigger |
| 插件 | 已启用插件的 `rules/` | CLI 文档承认插件规则；具体条件激活也需运行验收 |

建议的生成候选如下，**glob 基准路径与深层目录匹配细节还需测试，不把这个示例当作已验收契约**：

```markdown
---
trigger: glob
globs: "src/frontend/**/*.tsx, src/frontend/**/*.ts"
description: "前端源码的组件和状态管理约束"
---
此处是用户维护的规则正文。
```

`trigger` 必须存在；合法的文件条件模式为 `glob`，`globs`／`glob` 是逗号分隔字符串。无 frontmatter 或无效 trigger 会被忽略。规则是累加，不存在“项目同名规则覆盖全局”的通用契约。[Rules](https://antigravity.google/docs/rules/)

### 4.2 发现范围不等于触发范围

CLI workspace 是启动 `agy` 的目录，以及 `--add-dir`／`/add-dir` 加入的目录。向父目录扫描到仓库根；不在仓库则只看该 workspace；不向下递归发现。规则目录本身也只扫描直接 `.md` 子文件，更深层可由 manifest 显式登记。[Discovery](https://antigravity.google/docs/customization-discovery/#workspace-folders-and-parent-directories)

例：从仓库根启动，随后读取 `src/payment/charge.ts`，**不会因此发现** `src/payment/.agents/rules/payment.md`。如将该规则放在根 `.agents/rules/` 或根 manifest 可发现的位置，再加 glob，才进入“匹配时激活”的候选集合。不能只把用户的目录规则写入每个子目录，然后承诺自然生效。[Rules 的子目录限制](https://antigravity.google/docs/rules/#directory-scoped-rules)

manifest 的路径、include_only／exclude 与规则 globs 是不同协议；manifest 不支持通配符，`path` 不展开 `~`。项目相对路径从 `.agents` 的父目录解析；全局 entries 从 `~/.gemini/config` 解析。manifest 添加发现位置，不默认替换标准目录。以上仅用于部署发现，不能证明 glob 的路径基准。[Manifest paths](https://antigravity.google/docs/customization-discovery/#paths-and-patterns)

### 4.3 “读取文件时激活”还缺什么证据

官方对 glob 的表述是与匹配文件交互时自动激活；CLI 小节另称在 prompt expansion 时评估规则。二者支持“有文件条件规则”的文档结论，但没有交代以下实现细节，因此**不能宣称已实测严格的读文件触发**：[Rules activation](https://antigravity.google/docs/rules/#activation-modes)、[CLI rules](https://antigravity.google/docs/rules/#managing-rules-in-antigravity-cli)

- 是原生读取工具实际读文件后触发，还是输入中的文件 mention／附件先行触发；shell 的 `cat`、搜索结果、编辑工具是否同等处理。
- 一次 turn 内首次读取后、下一次模型调用前是否注入；还是下一用户 turn 才更新。
- globs 相对 repo、workspace、规则目录还是被引用路径；全局 glob 在多 workspace 的基准。
- `*.ts` 是否跨目录、`**` 零层匹配、目录路径本身、绝对路径、大小写、符号链接、负模式与忽略文件的行为。
- 规则激活后持续到该 turn 结束、持续整段会话，还是离开匹配文件上下文后解除。

本项目验收要求应高于“模型回答自己遵循了规则”；必须观察实际加载证据，并有未匹配文件的对照。不能用一条 always_on 指令要求模型“读某目录时自行读规则”作为替代实现。

### 4.4 常驻指令和其他触发模式仅供盘点

`AGENTS.md`、`GEMINI.md` 包括 `~/.gemini/`、`~/.gemini/config/` 下的全局文件，是 always-on 背景指令；项目祖先链也可加载。`always_on` 正文每 turn 注入；`model_decision` 提供索引后由模型按需读；`manual` 需 `@` 引用，但 CLI 不支持 rule mentions。**以上均不算本项目的自动文件规则能力**。[Rules](https://antigravity.google/docs/rules/#yaml-frontmatter-and-activation-modes)

## 5. 更新、隔离与本地部署建议

官方说明规则和 Skill 在每 turn 前重读；Skill 的 `/` 菜单与 `/skills` 列表需要新会话或 `/skills reload` 刷新。这不是“服务器内容会自动进 CLI”：客户端仍需先下载并写入有效本地文件。运行中同一 turn 的变更时点未确认。[When changes take effect](https://antigravity.google/docs/customization-discovery/#when-changes-take-effect)

本项目建议：

1. 服务端维护原文／版本，S3 保存资源；Swift 客户端只保留当前已部署文件及最小清单、校验和、恢复信息。规则／Skill 目录是 CLI 的必需运行输入，不能在下载后立即清除。
2. 类型与能力分开记录：Skill 为 `support=native, evidence=[docs], runtimeVerified=false`；独立 Command 为 `support=unknown`；glob Rule 记录官方文档依据与 `runtimeVerified=false`，具体 CLI 触发契约未核实前不开放正式部署。不要用一个 supportsCommands 布尔值混进 Skill 的 slash 菜单。
3. 暂不提供 CLI Command 部署按钮；Prompt 保留索引和复制功能。Rule 在严格 glob 验收之前为试验适配，不在兼容矩阵中标为完全支持。
4. 项目文件写入以 `.agents/` 为候选；若需客户端隔离，可评估 `.agent/` 或 manifest 专用目录，但只有完成目标版本测试后才能启用，且须检测别名与共享目录冲突。
5. 不为 Antigravity 生成启动指令伪装条件 Rules，不自动把用户 Command 迁为 Skill，不将“描述中要求仅手动调用”当作 harness 限制。

## 6. 上线前的 CLI 验收矩阵（尚未执行）

在临时 HOME／独立配置根和临时 Git 项目验证，不改真实配置；测试应记录 `agy` 版本、官方文档日期、实际文件路径和加载迹象。

| 用例 | 必须确认的行为 |
|---|---|
| 原生模板 | 无 `SKILL.md` 的独立模板是否能被 `agy` 原生发现；global/project 路径与格式；参数展开 |
| Workflow 生命周期 | 当前 CLI 是支持、忽略还是移除旧 Workflow；无匹配 Skill 干扰；不能凭 App 迁移判断 |
| Workflow 调用控制 | 只有用户显式 `/name` 才展开；普通相关任务不隐式加载；存在可证实的关闭自动调用机制 |
| glob 匹配／不匹配 | 不在用户提示提路径，由工具实际读取匹配文件，与不匹配文件对照 |
| 工具差异 | 原生 read、shell cat、search、edit、目录列表分别观察 |
| 时点 | turn 内首次读取前后、下一模型调用、下一用户 turn、离开目录后的解除 |
| 目录边界 | 从 repo 根／子目录启动；加入 --add-dir；全局规则；manifest 引用外部规则 |
| glob 方言 | 基准路径、`*`／`**`、多模式、symlink、ignored 文件，不自行假设 |
| 更新与删除 | 规则下一 turn 变化；Skill `/skills reload` 更新／移除；旧正文不残留 |
| 重名与共用 | global/project rule 累加；Skill 优先级；多 CLI 共享路径冲突 |

原生模板用例未通过时，结论应保持“不支持部署／机制待核实”；即便 Skill 用例通过，也不得抵扣模板用例。

## 7. 第三方源码及其他产品：仅作为边界附注

此前只读检查 Rulesync，快照 commit：`277393061ef436c62f38ea6924cac07e10f96656`。

- [antigravity-shared-command.ts](https://github.com/dyoshikawa/rulesync/blob/277393061ef436c62f38ea6924cac07e10f96656/src/features/commands/antigravity-shared-command.ts) 将其抽象 Command 写成 Skill，并处理旧 Workflow 导入／清理。这种策略**不满足用户本次定义**，不能照搬。
- [antigravity-cli-command.ts](https://github.com/dyoshikawa/rulesync/blob/277393061ef436c62f38ea6924cac07e10f96656/src/features/commands/antigravity-cli-command.ts) 中出现历史 CLI Workflow 路径，只证明转换器维护了兼容路径，不证明 `agy 1.5.12` 仍读取它。
- 第三方源码里的 workflows 退休日期注释不能替代官方版本声明；目前官方迁移页仍是 deprecated／暂继续工作的措辞。
- [Rulesync FAQ](https://rulesync.dyoshikawa.com/faq.html) 提及 ignore 兼容问题；这是额外测试线索，不升格为全部 CLI 版本的官方保证。
- Antigravity IDE 的 [Workflow 页面](https://antigravity.google/docs/ide/workflows/) 和 App 的 [迁移页](https://antigravity.google/docs/migration/workflows-to-skills/) 分别限定了产品边界。官方 codelab 或 IDE 截图都不能证明 CLI 的原生模板支持。

本次复核只把官方明确列出的 CLI 路径和能力称为文档确认；本机版本／help 为实际读取，其余运行行为均未实测。
