# Claude Code CLI 2.1.330

二进制：`/Users/ximing/.local/share/claude/versions/2.1.330`。  
HOME：`/tmp/ah-t02-suite/home`。配置 home：`CLAUDE_CONFIG_DIR=/tmp/ah-t02-suite/claude-cfg`。  
仓库 CWD：`/private/tmp/ah-t02-suite/repo`。子目录 CWD：`.../repo/sub/pkg`。非 git CWD：`/private/tmp/ah-t02-suite/nongit-parent/work`。  
登录：`claude auth status` 在隔离配置下 `loggedIn: false`。`-p` 退出码 1，未完成模型回合。  
观察钩子在隔离 `settings.json`：`SessionStart`、`UserPromptExpansion`、`InstructionsLoaded`。钩子只追加 JSON，不改加载。  
清理：临时目录已删。真实 `~/.claude` 无探针文件。未还原用户文件。

共用命令形态：

```text
claude -p --output-format stream-json --verbose --tools "" --permission-mode plan --settings <隔离 settings.json> <prompt>
```

超时 40 秒，进程组终止。标准输入 `/dev/null`。

## C-01 BLOCKED

版本 2.1.330。命令与技能被原生列出并展开，路径规则没有加载证据，因此整项不通过。

- 斜杠名单含 `ah-probe-c01pc`、`ah-probe-c01ps`、`ah-probe-d16`、`ah-probe-gsclaude`、`ah-probe-c01gc`。
- `/ah-probe-c01pc` 的 `UserPromptExpansion`：`command_source=projectSettings`，`command_args` 为空。
- `/ah-probe-c01ps` 与 `/ah-probe-d16` 同样是 `projectSettings`。
- debug：`Loaded 11 unique skills (... user: 1, project: 3, legacy commands: 7)`。加载路径是隔离 user skills 与项目 `.claude/skills`，不是真实 `~/.claude`。
- `InstructionsLoaded` 零次。规则未证明被发现或注入。
- 没有把命令写成同名 `SKILL.md`。

## C-02 PASS

从仓库根列出项目与全局探针。从 `sub/pkg` 额外出现 `ah-probe-c02sub`，根上的命令和技能仍在。debug 在子目录为 `project: 4, legacy commands: 8`。从非 git 目录只列出 `ah-probe-c02ng`、`ah-probe-c01gc`、`ah-probe-c03same`、`ah-probe-gsclaude`，看不到仓库探针，也看不到父目录技能。

## C-03 PASS

同名命令 `ah-probe-c03same` 在项目和 `CLAUDE_CONFIG_DIR/commands` 各有一份，正文标记不同。`/ah-probe-c03same` 的 `command_source` 是 `userSettings`，不是项目。没有把“项目覆盖全局”当成结果。

## C-04 BLOCKED

新进程。新增 `.claude/commands/ah-probe-c04.md` 后 legacy commands 从 7 变为 8。删除后回到 7。同一次会话热更新未测。把该文件正文改成另一个标记后，斜杠名不变，计数不能证明正文已换，不把正文热更新标成通过。

结果降为 BLOCKED：只看到新进程计数，没有证明正文更新。

## C-05 BLOCKED

显式 `/ah-probe-c01pc` 会展开。句中 `please consider /ah-probe-c01pc later` 只有 `SessionStart`，没有 `UserPromptExpansion`。无斜杠的 `ping-ah-probe-nostart` 也不展开。这不能证明 `disable-model-invocation` 挡住了模型工具。没有模型技能名单。不通过。

## C-06 BLOCKED

命令：`/ah-probe-c06 alpha beta "gamma delta" $LITERAL`。  
`UserPromptExpansion.command_args` 为 `alpha beta "gamma delta" $LITERAL`。引号和字面 `$` 按原文进入参数，不是 shell 展开。钩子没有给出替换后的 `$ARGUMENTS` 正文，替换结果本身未观察。

结果降为 BLOCKED：只看到 `command_args` 原文，没有看到替换后的正文。

## C-07 BLOCKED

`SessionStart` 钩子可用，但启动、句中提及 `src/match/hit.txt` 都没有 `InstructionsLoaded`。没有 Read、Write、Edit 或单文件 Bash，不能证明 paths 规则在匹配访问时注入。不能把“没注入”写成路径规则已验收。

## C-08 FAIL

坏 YAML 命令 `ah-probe-c08bad.md` 仍出现在斜杠名单。debug 没有 YAML 诊断，只有随后的认证错误。缺 `SKILL.md` 的 `ah-probe-c08miss` 不在名单。大文件和错误 policy 未跑。坏包被当成已注册命令，且没有观察到诊断，本项失败。

## C-09 BLOCKED

`.claude/commands/nested/ah-probe-c09nest.md` 的斜杠名是 `nested:ah-probe-c09nest`。`.claude/skills/ah-probe-d16` 是指向 `../../.agents/skills/ah-probe-d16` 的相对链接，`/ah-probe-d16` 能展开。只放在 `.agents/skills/.hidden`、深层目录和 gitignore 技能下的名字没有进入 Claude 斜杠名单。未在 `.claude/skills` 内部再藏隐藏目录。

结果降为 BLOCKED：隐藏目录、gitignore 和深层包不在 Claude 实际读取的 `.claude/skills` 里，不能当成 Claude 的发现边界。

## C-10 PASS

同名技能只在 `.claude/skills/ah-probe-c10dup` 与 `.agents/skills/ah-probe-c10dup` 各写一份不同描述。斜杠名单只有一个 `ah-probe-c10dup`。项目技能计数是 3，等于 `.claude/skills` 里的 `c01ps`、`d16` 链接和 `c10dup`，没有把未链接的 `.agents` 副本再算一份。有效读取者是 `.claude/skills`。

## C-11 BLOCKED

`sandbox-exec` 拒绝 network 后跑了一次 `-p`。退出码 1，输出里没有探针名。文件仍在临时盘上，这不记成断网调用成功。

## C-12 NOT_RUN

Hub 冲突逻辑不存在。没有做“用户改文件后 Hub 拒绝覆盖”的产品动作。

## N-01 PASS

项目命令是 `.claude/commands/*.md`，全局命令是 `CLAUDE_CONFIG_DIR/commands/*.md`，frontmatter 含 `disable-model-invocation: true`。斜杠名单使用这些文件名，而不是同名 `SKILL.md`。该字段是否真的禁止模型调用见 C-05，未通过。

## N-02 BLOCKED

消息开头的 `/ah-probe-c01pc` 展开。无斜杠和句中提名不展开。没有模型调用门控，不能证明无命令引用时模型不能调用。

## N-03 BLOCKED

启动时规则全文没有 `InstructionsLoaded`。非匹配路径没有工具访问对照。

## N-04 BLOCKED

没有在未要求模型读取规则文件的情况下，由 Read/Write/Edit 触发 `path_glob_match`。无 `trigger_file_path`。

## N-05 BLOCKED

ls、tree、Read、Write、Edit、单文件 Bash、脚本和失败读取都没有跑。

## N-06 BLOCKED

子目录有 `.claude/rules/agent-hub/ah-probe-n06sub.md`。从根启动没有 `InstructionsLoaded`，但这与根上的规则一样，不能单独证明子目录规则超出发现边界。

## N-07 NOT_RUN

没有先注入再切换目录、压缩或删除。

## N-08 NOT_RUN

Claude 不是本项的“不支持 Rules”目标。产品计划不存在。

## N-09 NOT_RUN

Codex 槽位，不适用于 Claude。

## N-10 NOT_RUN

Codex preset，不适用于 Claude。

## D-16 BLOCKED

发现证据：`/ah-probe-d16` 展开，`command_source=projectSettings`。链接文本是 `../../.agents/skills/ah-probe-d16`，解析后仍在临时仓库内。旁边有 `refs/note.txt`，内容标记 `ah-probe-d16-ref`。没有任何加载事件读这个资源。资源读取记 `NOT_RUN`，不把发现包当成读过资源。

结果降为 BLOCKED：资源 `refs/note.txt` 没有被读取，agy manifest 也没有通过，整项不能 PASS。
