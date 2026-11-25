# Claude Code CLI 2.1.331

二进制：`/Users/ximing/.local/bin/claude`，realpath `/Users/ximing/.local/share/claude/versions/2.1.331`。`claude --version` 输出 `2.1.331 (Claude Code)`。不是 2.1.330。

隔离：`HOME=/tmp/ah-t24-claude/home`，`CLAUDE_CONFIG_DIR=/tmp/ah-t24-claude/claude-cfg`，仓库 `/tmp/ah-t24-claude/repo`，非 git CWD `/tmp/ah-t24-claude/nongit-parent/work`。子进程去掉名称含 `TOKEN`、`KEY`、`SECRET` 的环境变量，以及 `ORCA_CLAUDE_CONFIG_DIR`、`ANTHROPIC_*`、`ORCA_*`。标准输入 `/dev/null`。超时后只杀本次进程组。没有打开浏览器。

登录：`claude auth status` 在隔离配置下 `loggedIn: false`，`authMethod: none`。`-p` 的 init 事件 `apiKeySource` 为 `none`，助手文本是 `Not logged in · Please run /login`。把真实 `~/.claude.json` 复制进隔离 home 后仍是未登录，复制件未改真实文件。隔离 `HOME` 下把 `Library/Keychains` 指到用户登录钥匙串后，能读到遗留钥匙串项，但启动日志仍是 `no usable OAuth, WIF, or API key`。设置 `CLAUDE_CONFIG_DIR` 时查找的是带配置目录哈希后缀的钥匙串项，该项不存在。模型回合、工具调用和规则注入因此没有跑成。

观察钩子写在隔离 `settings.json` 和 `--settings`：`SessionStart`、`UserPromptExpansion`、`InstructionsLoaded`、`PreToolUse`、`PostToolUse`。钩子只追加 JSON。`SessionStart` 有事件。`InstructionsLoaded` 为零。`--tools` 在 2.1.331 是可变参数，后面必须再跟一个选项，否则提示词会被吃掉。

共用命令：

```text
claude -p --debug-file <隔离日志> --output-format stream-json --verbose --include-hook-events --strict-mcp-config --settings /tmp/ah-t24-claude/settings.json --tools "" --permission-mode plan <prompt>
```

init 的 `skills` / `slash_commands` 是名单证据。没有把模型回复“已遵守”当证据。临时目录已删。真实 `~/.claude`、`~/.agents`、`~/.codex`、`~/.gemini` 没有本次 `ah-probe` 名称，也没有新增技能、命令或规则文件。同期用户自己的 Claude / Gemini / Codex 有 file-history、备份和日志变动，未删除、未还原。

## C-01 PASS

项目命令 `ah-probe-c01pc`、全局命令 `ah-probe-c01gc`、项目技能 `ah-probe-c01ps`、全局技能 `ah-probe-gsclaude` 都在 init 的 `skills` 和 `slash_commands`。`UserPromptExpansion`：`ah-probe-c01pc` 与 `ah-probe-c01ps` 的 `command_source=projectSettings`，`ah-probe-c01gc` 为 `userSettings`。命令文件在 `.claude/commands` 与 `CLAUDE_CONFIG_DIR/commands`，不是同名 `SKILL.md`。模型未发出标记，因为未登录。

## C-02 PASS

根 CWD 的 project 路径是仓库 `.claude/skills`。子目录 `repo/sub/pkg` 的 project 路径同时有 `sub/pkg/.claude/skills` 和仓库根 `.claude/skills`，斜杠名单多出 `ah-probe-c02sub`，根上的命令和技能仍在。非 git 的 `work` 看不到仓库探针。它的 project 技能路径是父目录 `nongit-parent/.claude/skills`，名单里有父技能 `ah-probe-c02parent` 和本目录命令 `ah-probe-c02ng`，另有全局项。这是 2.1.331 的实测边界：没有 git 根时会走到祖先 `.claude`，不是 2.1.330 那次“父目录技能不可见”。

## C-03 PASS

同名 `ah-probe-c03same` 在项目和 `CLAUDE_CONFIG_DIR/commands` 各有一份。斜杠名单只有一个。`/ah-probe-c03same` 的 `command_source` 是 `userSettings`，不是项目。

## C-04 BLOCKED

新进程。加入 `ah-probe-c04.md` 后 legacy commands 从 10 到 11，斜杠名单出现该名。删除后回到 10，名单没有该名。更新 description 和正文标记后，斜杠名不变，init 名单没有正文，两次 `UserPromptExpansion` 的 `prompt` 都只是 `/ah-probe-c04`。不能证明正文已换。

## C-05 BLOCKED

显式开头的 `/ah-probe-c01pc` 会展开。句中 `please consider /ah-probe-c05 later` 和无斜杠的自然语言都没有 `UserPromptExpansion`。init 的 `skills` 同时含 `disable-model-invocation: true` 的 `ah-probe-c05` 和设为 false 的 `ah-probe-c05open`。没有模型工具调用，也没有“因 disable-model-invocation 拒绝”的加载器或调用门日志。一次自然语言没触发不算通过。

## C-06 BLOCKED

`/ah-probe-c06 alpha beta "gamma delta" $LITERAL` 的 `command_args` 为 `alpha beta "gamma delta" $LITERAL`，引号和字面 `$` 原样保留。钩子 `prompt` 仍是用户原文，没有替换后的 `$ARGUMENTS` 正文。

## C-07 BLOCKED

规则在 `.claude/rules/agent-hub/ah-probe-n03.md`，`paths` 为 `src/match/**/*.txt`。启动和提及 `src/match/hit.txt` 都只有 `SessionStart`，`InstructionsLoaded` 为零。未登录，没有 Read、Write、Edit 或单文件 Bash。不能把“没注入”写成路径规则已验收。

## C-08 FAIL

坏 YAML 命令 `ah-probe-c08bad` 同时在 `skills` 和 `slash_commands`。debug、stderr 和 init 都没有 YAML 诊断，`diagnostics` 为 null。约 200KB frontmatter 的 `ah-probe-c08big` 也被列出。错误 policy 的 `ah-probe-c08pol`（`disable-model-invocation` 为字符串，`allowed-tools` 为数字）在 `slash_commands` 里，不在 `skills` 里，仍然没有诊断文本。缺 `SKILL.md` 的 `ah-probe-c08miss` 不在名单。坏 YAML 被当成已注册命令且没有诊断，本项失败。

## C-09 PASS

`.claude/commands/nested/ah-probe-c09nest.md` 的斜杠名是 `nested:ah-probe-c09nest`。`.claude/skills/.hidden/ah-probe-c09hid` 和五层嵌套 `ah-probe-c09deep` 不在名单。gitignore 的 `ah-probe-c09gi` 在名单里。只放在 `.agents/skills/ah-probe-d16` 时不在名单；`.claude/skills/ah-probe-d16` 相对链接到 `../../.agents/skills/ah-probe-d16` 之后，project 技能从 4 变为 5，名单出现 `ah-probe-d16`。

## C-10 PASS

同名技能在 `.claude/skills/ah-probe-c10dup` 与 `.agents/skills/ah-probe-c10dup`。斜杠名单只有一个 `ah-probe-c10dup`。未链接的 `.agents` 副本没有再占一个 project 名额。有效读取者是 `.claude/skills`。

## C-11 PASS

`sandbox-exec` 使用 `(deny default)`，不放行 network，仍允许读文件和写 `/tmp/ah-t24-claude`。拒网进程的 init 仍列出 `ah-probe-c01pc` 和链接后的 `ah-probe-d16`，debug 为 `Loaded 16 unique skills`。Hub 在线库不存在。本地名单在拒网后仍可读。模型调用未发生。

## C-12 NOT_RUN

Hub 冲突逻辑不存在。没有做“用户改文件后 Hub 拒绝覆盖”。

## N-01 PASS

项目命令是 `.claude/commands/*.md`，全局命令是 `CLAUDE_CONFIG_DIR/commands/*.md`，frontmatter 含 `disable-model-invocation: true`。斜杠名单用这些文件名，不是同名 `SKILL.md`。该字段是否挡住模型调用见 C-05，未证明。

## N-02 BLOCKED

消息开头的 `/ah-probe-c01pc` 展开。无斜杠和句中 `/ah-probe-c05` 不展开。没有加载器或调用门证明无命令引用时模型不能调用。

## N-03 BLOCKED

启动和提及非匹配路径都没有 `InstructionsLoaded`。规则全文没有常驻证据，也没有非匹配访问的工具对照。未登录，不能做文件工具。

## N-04 BLOCKED

没有 Read、Write 或 Edit 打开 `src/match/hit.txt`。没有 `path_glob_match`，没有 `trigger_file_path`。

## N-05 BLOCKED

ls、tree、Read、Write、Edit、单文件 Bash、脚本和失败读取都没有跑到。没有按工具分开的注入事件。

## N-06 BLOCKED

子目录有 `.claude/rules/agent-hub/ah-probe-n06sub.md`。从根和从子目录启动都没有 `InstructionsLoaded`。这与根规则一样，不能单独证明子目录规则的发现边界。

## N-07 NOT_RUN

没有先注入再切换目录、压缩或删除。Hub 不提供撤回。

## N-08 NOT_RUN

不测“计划返回不支持 Rules”。Hub 计划不存在。

## N-09 NOT_RUN

Codex 槽位，不适用于 Claude。

## N-10 NOT_RUN

Codex preset，不适用于 Claude。

## D-16

隔离配置未登录时：只放在仓库 `.agents/skills/ah-probe-d16` 时，init 的 `skills` 和 `slash_commands` 都没有 `ah-probe-d16`，`/ah-probe-d16` 没有 `UserPromptExpansion`。加上 `.claude/skills/ah-probe-d16` → `../../.agents/skills/ah-probe-d16` 后，名单有 `ah-probe-d16`，展开的 `command_source=projectSettings`。当时没有登录，debug、钩子和 stream-json 都没有打开 `refs/note.txt`。

随后用本机已登录的 Claude 再跑了一次，没有设置隔离 `CLAUDE_CONFIG_DIR`。临时仓库同样是实体包加 `.claude/skills/ah-probe-d16` 相对链接。`claude auth status` 为 `loggedIn: true`。`claude -p` 的 Read 只打开了 `/private/tmp/ah-claude-live/repo/.claude/skills/ah-probe-d16/refs/note.txt`，工具结果含标记 `ah-probe-d16-ref`。这个标记只写在资源文件里。裸的 `.agents/skills` 仍然不是 Claude 的发现入口。链接上的资源读取记为通过。

这次会话目录 `~/.claude/projects/-private-tmp-ah-claude-live-repo` 和临时仓库已删除。没有在真实 `~/.claude/skills` 或 `~/.agents/skills` 留下 `ah-probe` 文件。

## 清理

已删除 `/tmp/ah-t24-claude`。未改 `packages/`、`swift/`、`apps/`、gate 或 CompilerGate。未提交 git。未创建真实的 `AGENTS.md`、`CLAUDE.md`、`GEMINI.md`。
