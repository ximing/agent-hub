# Skills Manager 如何把一个 Skill 装到 8 个 Agent

阅读日期：2026-11-28。这是对 `~/project/mygithub/skills-manager` 的阅读记录，不是 Agent Hub 的产品规格。

八个 Agent 走同一条部署路径。差别只在各自的技能目录。中央库里有一份实体目录，每个 Agent 目录下有一个同名符号链接，指向这份实体。

本机当前「目录已检测到，且没有被全局禁用」的 Agent 正好是这 8 个。库里的 `progressive-project` 已部署到全部 8 个，磁盘上 8 个目标都是指向 `~/.skills-manager/skills/progressive-project` 的符号链接。

## 读的是哪一版

| 来源 | 版本 | 用途 |
| --- | --- | --- |
| 本地仓库 `ximing/skills-manager`，`cb442e2`（2026-09-03） | 1.36.1 | 安装、部署、同步的源码 |
| 本机桌面应用发布的 CLI `~/.skills-manager/bin/skills-manager-cli` | 1.44.0 | 本机 Agent 列表和已部署路径 |

1.44.0 的适配表比这份检出多了 `workbuddy_overseas`、`gitlab_duo`、`minimax_code`。下面的机制按 1.36.1 源码写；这 8 个目标路径按 1.44.0 在本机的实际落点写。`workbuddy_overseas` 的目录来自正在运行的适配表，1.36.1 的 `tool_adapters.rs` 里还没有这个 key。

## 本机这 8 个

「已安装」指检测目录存在（例如 `~/.claude`）。「已启用」指不在设置项 `disabled_tools` 里。两者都成立时，部署才会往该 Agent 写文件。

| key | 显示名 | 全局技能目录 | 本机 `progressive-project` |
| --- | --- | --- | --- |
| `claude_code` | Claude Code | `~/.claude/skills` | 符号链接 |
| `codex` | Codex | `~/.codex/skills` | 符号链接 |
| `grok` | Grok | `~/.grok/skills` | 符号链接 |
| `pi` | Pi | `~/.pi/agent/skills` | 符号链接 |
| `zcode` | ZCode | `~/.zcode/skills` | 符号链接 |
| `workbuddy` | WorkBuddy | `~/.workbuddy/skills` | 符号链接 |
| `workbuddy_overseas` | WorkBuddy AI | `~/.workbuddy-ai/skills` | 符号链接 |
| `deepseek_harness` | DeepSeek Harness | `~/.dsh/skills` | 符号链接 |

这 8 个目录互不重叠，所以一次部署会留下 8 个独立链接。同名目录只出现在别的适配器之间，例如 Amp 与 Replit 都写 `~/.config/agents/skills`，Cline 与 Warp 都写 `~/.agents/skills`。

库里 20 个 skill 的部署计数也集中在这 8 个 key 上：Claude Code、Codex、Grok 各 7 个；其余 5 个 Agent 各 5 个。Cursor、Copilot、Gemini CLI、OpenCode、OpenClaw、Antigravity、Warp、QClaw 在本机能检测到目录，但当前是全局禁用，所以没有部署。

## 两段，不要混在一起

安装和部署是两件事。

1. **安装**把 skill 复制进中央库 `~/.skills-manager/skills/<目录名>`，并在 SQLite（`~/.skills-manager/skills-manager.db`）写一行来源元数据。默认不出现在任何 Agent 里。
2. **部署**按每个 Agent 的 `skills_dir` 建链接或复制，并在 `skill_targets` 记 `(skill_id, tool, target_path, mode)`。Preset 成员关系只是分组，本身不写 Agent 目录。

`progressive-project` 的库内实体是普通目录，来源类型是 `git`（`git@github.com:ximing/skills.git`），同时属于 preset「开发常用」。8 个 Agent 看到的是这条目录的链接。

## 安装：只写中央库

入口在 `src-tauri/src/commands/skills.rs` 的 `install_local`、`install_git`、`install_from_skillssh`，以及 CLI `skills install`。来源可以是本地目录、zip / `.skill`、Git URL，或 skills.sh 的 `owner/repo@skill`。

Git 与 skills.sh 先克隆到临时目录，再调用 `installer::install_from_git_dir`。本地与压缩包走 `install_from_local`。真正落盘的是 `install_skill_dir_to_destination`（`src-tauri/src/core/installer.rs`）：

- 目录名来自调用方给出的名字，否则从 `SKILL.md` 推断，并做名字清洗。
- 中央库里已有同内容目录就复用；同名但内容不同则用 `<name>-2`、`<name>-3`。
- `copy_skill_dir` 跳过 `.git`、`.DS_Store` 和任何符号链接，避免把库外文件带进来。
- 复制完成后对中央目录做内容哈希，记到 skill 行上。

`install_*` 的注释写明：这一步只加入中央库。要让 Agent 看见，还得单独部署。

## 部署：同一个函数，八个目标目录

适配器表在 `src-tauri/src/core/tool_adapters.rs` 的 `default_tool_adapters()`。1.36.1 有 53 个内置 Agent。每条记录提供：

- `key`、显示名
- `relative_skills_dir`：全局部署目录（相对用户主目录）
- `relative_detect_dir`：用来判断「这个 Agent 在不在这台机器上」
- `additional_scan_dirs`：只用于扫描已有 skill，不作为部署目标
- `project_relative_skills_dir`：项目工作区用的相对路径；全局部署不用它
- `recursive_scan`：扫描时是否递归找 `SKILL.md`（Hermes 为 true）；部署仍是「技能目录下的一层目录名」

`skills_dir()` 把相对路径接到用户主目录。以 `.config/` 开头的路径会再试一次系统配置目录，并优先选已经存在的那个。设置里的 `custom_tool_paths` 可以覆盖某个内置 Agent 的绝对路径；自定义 Agent 直接带绝对路径，并视为已安装。

CLI 与界面最后都进 `sync_engine::sync_skill`（`src-tauri/src/core/sync_engine.rs`）。

目标路径：

```text
<adapter.skills_dir()>/<中央目录的最后一段>
```

`target_dir_name` 用的是中央路径的目录名，不是 `SKILL.md` 里的 `name`。所以库里的文件夹叫 `progressive-project`，8 个 Agent 下的链接也叫 `progressive-project`。

模式来自全局设置 `sync_mode`，默认 `symlink`。`sync_mode_for_tool` 不看 Agent key，八个 Agent 用同一种模式。本机这 8 个链接说明当前就是符号链接模式。

Unix 上符号链接模式执行 `symlink(中央目录, 目标路径)`。Windows 上先试目录符号链接，失败再试 junction，再失败才整份复制，并把实际模式记成 `copy`。复制模式会递归复制，并跳过 `.git`。之后若内容哈希没变，复制目标不会反复重写。

写之前先分类目标上现有的东西：

- 路径空着：可以创建。
- 已有记录，且磁盘上仍是当时记下的链接或复制目录：可以替换。
- 已有别人的真实目录、文件，或指向别处的链接：整批拒绝，已有文件不动。CLI 的错误码是 `TARGET_CONFLICT`。
- 一批里两个不同 skill 算出同一个目标路径：整批拒绝。

一批里只要有一个目标不能写，这一批都不写。共享同一技能目录的 Agent 会把「这条路径已经由另一个 Agent 的记录认领」算作可以覆盖的证据，避免第二个 Agent 把第一个刚建好的链接当成外来文件。

成功后插入或更新 `skill_targets`：工具 key、绝对路径、实际模式（`symlink` 或 `copy`）、状态 `ok`、当时的内容哈希。

## 三条入口，写文件的函数不同

| 入口 | 调用 | 额外做的事 |
| --- | --- | --- |
| CLI `skills deploy <skill> --agent <key>`，可重复 `--agent` | `apply_skills_to_tools(..., Add)` | 只写文件和 `skill_targets`。不改 preset 成员 |
| 界面技能卡上的 Agent 图标、工作区、添加弹层 | Tauri `sync_skill_to_tool` → `sync_single_skill_to_tool` | 若该 skill 属于当前活动 preset，再把这个 Agent 的 preset 开关设为开 |
| CLI `presets deploy <preset>` | 对 preset 内 skill 做同样的添加 | 不带 `--agent` 时，只选已安装、已启用、且类别为 `coding` 的 Agent |

第三行对这 8 个有影响。WorkBuddy 与 WorkBuddy AI 的类别是 `lobster`。不带 `--agent` 的 `presets deploy` 不会选中它们。要装到这两个 Agent，需要在命令里写明 `--agent workbuddy --agent workbuddy_overseas`，或在界面上点对应图标。Claude Code、Codex、Grok、Pi、ZCode、DeepSeek Harness 是 `coding`，会落在「已安装且已启用的编码 Agent」这组里。

`skills deploy` 要求至少一个 `--agent`。Agent 未安装或被全局禁用时，命令直接失败。界面的单次同步同样会拒绝未安装或已禁用的 Agent。

部署之后 CLI 会再查一遍：`skill_targets` 里要有状态为 `ok` 的行，且 `target_path` 在磁盘上能 `symlink_metadata` 到。缺记录或缺文件算未完成。

## 这 8 个目录各自多出来的规则

部署函数没有按 Agent 改文件内容，也不改 `SKILL.md`。下面这些只影响「链到哪」以及「扫描时还会多看哪些目录」。

- **Claude Code、Grok、ZCode**：全局目录就是 `~/.<工具>/skills`。Claude Code 默认不再把插件市场目录当作扫描根。
- **Codex**：部署到 `~/.codex/skills`。`~/.agents/skills` 只在 Codex 页里被扫出来，旧版本误部署到那里的 skill 仍能看见，新的部署不会写到那里。
- **Pi**：全局部署到 `~/.pi/agent/skills`（多一段 `agent`）。项目级扫描用 `<repo>/.pi/skills`，没有 `agent`。`~/.agents/skills` 同样只是发现用的第二根。
- **DeepSeek Harness**：部署到 `~/.dsh/skills`（对应 `$DSH_HOME` 或 `~/.dsh`）。`~/.agents/skills` 只做发现。项目级较高优先级的根也是 `<repo>/.dsh/skills`，所以没有单独的项目路径覆盖。
- **WorkBuddy**：部署到 `~/.workbuddy/skills`。源码明确避开 `~/.workbuddy/skills-marketplace/`，那个目录会被 WorkBuddy 自己的市场更新整棵换掉。
- **WorkBuddy AI**：1.44.0 在本机的技能目录是 `~/.workbuddy-ai/skills`。链接方式和另外 7 个相同。

## 更新和卸下时这 8 份如何跟着动

`skills update` 整份换掉中央目录。符号链接不用逐个重写，8 个 Agent 下一次读取就看到新内容。复制模式则靠记下的内容哈希决定要不要重拷。

若更新会删掉中央库或某个已部署副本里、新版本没有的文件，这次更新停住并报告 `held_back_removals`，旧目录保持不动。两边都有的文件会被覆盖，本地改过的同路径文件不会被单独留下来。

`skills undeploy --agent <key>` 和界面上关掉某个 Agent 图标走移除。只有磁盘上的对象仍符合当初记下的模式（符号链接，或复制出来的真实目录）才会删掉。用户若已把链接换成自己的目录，记录删掉，目录留下。多个 Agent 共用一个物理路径时，还有别的 `skill_targets` 行指着它，文件也不删。

`skills remove` 会删中央副本、全部已同步目标和数据库行。那一步之后，这 8 个链接一起消失。

## 源码位置

| 步骤 | 位置 |
| --- | --- |
| 53 个内置目录 | `src-tauri/src/core/tool_adapters.rs`：`default_tool_adapters`、`skills_dir`、`is_installed` |
| 复制进中央库 | `src-tauri/src/core/installer.rs`：`install_skill_dir_to_destination`、`copy_skill_dir` |
| 中央库根 | `src-tauri/src/core/central_repo.rs`：`skills_dir` → `~/.skills-manager/skills` |
| 批量部署 / 移除 | `src-tauri/src/core/scenario_service.rs`：`apply_skills_to_tools` |
| 界面单次部署 | `src-tauri/src/commands/sync.rs`：`sync_skill_to_tool` |
| 创建链接或复制 | `src-tauri/src/core/sync_engine.rs`：`sync_skill`、`sync_mode_for_tool` |
| CLI | `src-tauri/src/bin/skills-manager-cli.rs`：`SkillsCommand::Deploy`、`run_skill_deployment` |
| 界面调用 | `src/lib/tauri.ts` 的 `syncSkillToTool`；`src/views/MySkills.tsx`、`src/views/WorkspaceView.tsx`、`src/components/AddSkillsSheet.tsx` |

本机核对命令：

```bash
~/.skills-manager/bin/skills-manager-cli --json agents list
~/.skills-manager/bin/skills-manager-cli --json skills status progressive-project
```
