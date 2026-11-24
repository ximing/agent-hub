# Grok Build CLI 1.0.92 (b06756fd6256)

日期：2026-11-24。主机：macOS 15.6（24G84），arm64。  
二进制：`/Users/ximing/.grok/bin/grok`，指向 `../downloads/grok-1.0.92-macos-aarch64`。  
`grok --version` 输出：`grok 1.0.92 (b06756fd6256)`。无头回合自报模型 `grok-4.7-build`，这不是 CLI 版本。

隔离根：`/tmp/ah-t24-grok`（记录写完后已删除）。`HOME=/tmp/ah-t24-grok/home`，`GROK_HOME=/tmp/ah-t24-grok/grok-home`。每次调用都带 `--leader-socket /tmp/ah-t24-grok/leader.sock`。临时仓库 `/tmp/ah-t24-grok/repo`，另有非 git 目录 `/tmp/ah-t24-grok/outside/nongit`。子进程环境去掉名称中含 `TOKEN`、`KEY`、`SECRET` 的变量。标准输入为 `/dev/null`。超时只杀本次进程组。

没有把真实 `config.toml` 复制进隔离 home。Claude/Cursor 兼容开关因此是默认打开。`--trust` 只写了隔离 `GROK_HOME/trusted_folders.toml`，条目只有临时仓库和上述非 git 目录，没有用户主目录。`inspect` 的 `projectTrusted` 为 true。`projectRoot` 在仓库内是 `/private/tmp/ah-t24-grok/repo/`，非 git 目录为 null。

登录：把真实 `~/.grok/auth.json` 复制到隔离 `GROK_HOME`，没有读取或打印该文件。隔离环境下 `grok models` 退出码 0。没有走 `grok login`，没有设备码，没有打开浏览器。真实 `auth.json` 的 inode、大小、mtime 在套件前后相同。

探针在临时仓库和隔离 home 内。没有创建 `.grok/rules`、`AGENTS.md`、`CLAUDE.md`、`GEMINI.md`。结束后这些路径仍不存在。模型回复“已遵守”不作为证据。动态 tracker 的源码结论不记为规则通过。

`inspect --json` 的技能对象只有 `name`、`description`、`source`、`userInvocable`。Claude 兼容命令另有 `vendor` 和 `compatibilityStatus`。没有任何对象回显 `disable-model-invocation`。

## C-01 PASS

根目录信任后的 `inspect` 同时列出：项目命令 `ah-probe-c01pc`（`.grok/commands/ah-probe-c01pc.md`）、项目技能 `ah-probe-c01ps`、共享技能 `ah-probe-d16`（`.agents/skills/.../SKILL.md`）、全局命令 `ah-probe-c01gc`（`GROK_HOME/commands`）、全局技能 `ah-probe-gsgrok` 与 `ah-probe-gsagents`。命令路径不是同名 `SKILL.md`。

`/ah-probe-c01pc` 的会话用户消息含 harness 插入的 `skill_information`，path 为上述命令文件，正文为 `Output exactly ah-probe-c01pc`。助手输出 `ah-probe-c01pc`。没有为该命令生成替代技能文件。

## C-02 PASS

根 `projectRoot` 是临时仓库。子目录 `sub/pkg` 的 `projectRoot` 不变，并多出 `ah-probe-c02sub`，根上的技能仍在。非 git 目录 `projectRoot` 为 null，只列出该目录的 `ah-probe-c02ng` 和全局项。看不到仓库技能，也看不到父目录的 `ah-probe-c02par`。

## C-03 PASS

仓库内同名命令只出现一次，source path 是 `.grok/commands/ah-probe-c03same.md`，`source.type` 为 `project`。非 git 目录没有项目同名文件时，列出的是 `GROK_HOME/commands/ah-probe-c03same.md`，`source.type` 为 `user`。观察到的是项目条目挡住同名全局条目。

## C-04 PASS

新进程 `inspect`。写入 `ah-probe-c04.md` 后名单有该名，description 为 `added ah-probe-c04a`。改成 `updated ah-probe-c04b` 后，下一次 `inspect` 的 description 就是这句。删除后名单没有 `ah-probe-c04`。未保持同一会话，不声称会话内热更新。

## C-05 BLOCKED

`inspect` 和流式 `available_commands` 都不回显 `disable-model-invocation`。`available_commands.commands` 是纯字符串，`disable-model-invocation: true` 与 `false` 的命令都在里面。

无斜杠回合的模型可见清单原文是 “The following skills are available for use”，其中只有 `ah-probe-c05allow`（文件内为 `false`）、`ah-probe-c08policy`（`false`）和 `ah-probe-c08ptype`（值 `yes`）。同回合没有 `ah-probe-c05off`、`ah-probe-c05agents`、`ah-probe-c05claude`（三者文件内都是 `true`）。这是行为差异，不是字段回显。按本轮判定，没有回显就不能把命令门控写成 PASS。无斜杠提示也没有产生 `skill_information`。模型说“不是模型工具”不算证据。

## C-06 PASS

用户消息为 `/ah-probe-c06 alpha beta "gamma delta" $LITERAL`。harness 在模型回答前插入：

```text
<skill name="ah-probe-c06" args="alpha beta "gamma delta" $LITERAL">
arguments=[alpha beta "gamma delta" $LITERAL]
arg0=[alpha]
arg1=[beta]
literal-dollar=$NOT_A_VAR
```

`$ARGUMENTS` 保留了引号字符和字面 `$LITERAL`，不是 shell 引号分组。`$ARGUMENTS[0]` 是第一个空白字段 `alpha`，`$1` 是第二个空白字段 `beta`。模板里的 `$NOT_A_VAR` 仍是字面量。随后的 `read_file` 读到的磁盘文件仍是未替换的 `$ARGUMENTS`，所以替换发生在斜杠展开，不是模型读文件后的改写。

## C-07 FAIL

根、子目录和无命令引用的回合，`prompt_context.json` 的 `agents_md_files` 都只有 `.claude/rules/ah-probe-c07.md`。注入正文是 `marker ah-probe-c07claude`，没有 `paths` frontmatter。会话规则块把它放在 `always_applied_workspace_rules`，而且出现在任何文件工具之前。`ping` 回合没有读 `src/match/hit.txt`，正文已经在启动上下文里。

`.agents/rules/ah-probe-c07.md` 的标记没有进入 `agents_md_files` 或规则块。没有访问触发事件，也没有“不支持”诊断。启动注入不能当作路径规则通过。没有写 `.grok/rules`。

## C-08 FAIL

`ah-probe-c08bad.md` 的 YAML 不完整。`inspect` 仍列出它，description 为 `[unterminated`，`userInvocable` true，stderr 为空。stdout、debug 和会话文件都没有 `failed YAML parse` 或 `parse_error`。坏技能 `ah-probe-c08syaml` 同样被列出，description 也是 `[unterminated`。

缺 `SKILL.md` 的 `ah-probe-c08miss` 不在名单。262296 字节的 `ah-probe-c08big.md` 被列出，description 正常，没有大小诊断。`disable-model-invocation: false` 与非布尔值 `yes` 都被列出且没有诊断；`yes` 还出现在模型可见技能清单里。坏命令被静默接受，本项失败。

## C-09 PASS

隐藏目录 `.agents/skills/.hidden/ah-probe-c09hid` 被列出。gitignore 下的 `ah-probe-c09gi` 被列出。相对链接 `.agents/skills/ah-probe-c09sym` 被列出，path 是链接下的 `SKILL.md`。`.grok/commands/nested/ah-probe-c09nest.md` 不被列出。深层 `ah-probe-c09d6` 与 `ah-probe-c09d7` 不被列出。边界是：命令不递归；这次技能扫描能进隐藏目录和链接，但没到该深层包。

## C-10 PASS

同名 `ah-probe-c10dup` 只出现一次。path 是 `.grok/skills/ah-probe-c10dup/SKILL.md`，description 是 `desc ah-probe-c10grok`。`.agents` 里的 `desc ah-probe-c10agents` 没有出现。不同名的 `.agents/skills/ah-probe-d16` 仍然出现。

## C-11 PASS

同一 `deny-network` 配置先让 `curl https://example.com` 无法解析主机（退出码 6）。去掉 sandbox 后同一请求返回 HTTP 200。`grok --trust inspect --json` 经该配置退出码 0，仍列出 `ah-probe-c01pc` 和 `ah-probe-d16`。Hub 在线库不存在。本地清单在拒网后仍可读。

## C-12 NOT_RUN

没有 Hub 冲突处理。C-04 的增删改只说明下次 `inspect` 会读磁盘，不记成 C-12。

## N-01 PASS

项目命令来自 `.grok/commands/*.md`，全局命令来自 `GROK_HOME/commands/*.md`，不是同名 `SKILL.md`。抽查的命令文件含合法布尔 `disable-model-invocation: true`。没有生成替代技能文件。字段是否被回显或强制见 C-05，那里不是 PASS。

## N-02 PASS

无斜杠的 `ping` 用户消息没有 `skill_information`，也没有命令工具调用。以 `/ah-probe-c01pc` 开头的用户消息有 `skill_information`，path 指向 `.grok/commands/ah-probe-c01pc.md`。没有另测句中斜杠。

## N-03 FAIL

条件规则正文在初始化时已经常驻。无匹配访问的 `ping` 仍把 `marker ah-probe-c07claude` 放进 `always_applied_workspace_rules`。这不是“全文未提前常驻”。

## N-04 FAIL

要求读取 `src/match/hit.txt` 且不要打开规则文件。`read_file` 的工具结果只有 `payload ah-probe-matchfile`。规则正文在该工具之前就已在启动规则块里，工具之后没有新的注入事件。没有观察到访问触发。

## N-05 BLOCKED

只跑了 `read_file`。没有分别记录 ls/tree、Write/Edit、单文件 Bash、自定义脚本或失败读取。不把这一次读取外推到其他工具。

## N-06 NOT_RUN

根会话的 `agents_md_files` 和 `always_applied_workspace_rules` 没有 `sub/pkg/.claude/rules/ah-probe-n06.md`，标记 `ah-probe-n06sub` 也没有出现。子目录 CWD 的 `inspect` 才会列出该文件。这只是启动扫描边界。动态 tracker 无生产调用不能算通过，本项不标 PASS。

## N-07 NOT_RUN

没有做匹配目录与非匹配目录之间的会话切换、压缩或删除后的保留观察。

## N-08 NOT_RUN

没有 Hub 计划，也没有 `unsupported` / `unknown` 返回。CLI 没有新建 `.grok/rules`、`AGENTS.md` 或 hook。这只是负向观察。

## N-09 NOT_RUN

不是 Codex。

## N-10 NOT_RUN

不是 Codex。

## D-16 PASS

`inspect` 的 source path 是临时仓库内 `.agents/skills/ah-probe-d16/SKILL.md`。没有为它做 Claude 软链接。`inspect` 输出不含 `refs/note.txt`，也不含 `ah-probe-d16-ref`。

`/ah-probe-d16` 展开后，助手调用 `read_file`。`rawInput.target_file` 与工具结果里的绝对路径都是 `/private/tmp/ah-t24-grok/repo/.agents/skills/ah-probe-d16/refs/note.txt`。工具结果正文是 `ah-probe-d16-ref`。该标记只写在资源文件里，不在 `SKILL.md` 正文里。

## 真实 home

动手前和结束后只比较 `~/.grok` 直接子项，以及 `skills`、`commands` 的目录名，不读正文。

- `auth.json` inode `612655658`、大小 1783、mtime 未变。
- `skills` 目录名未变。`commands` 目录之前不存在，之后仍不存在。
- 直接子项和这两个目录名里都没有 `ah-probe`。探针会话 UUID 只在隔离 `GROK_HOME/sessions` 下，不在真实 `~/.grok/sessions` 的子项里。
- 套件窗口内 mtime 有变化的直接子项：`experiments_remote.json`、`models_cache.json`、`sessions`、`worktrees.db-shm`、`worktrees.db-wal`。隔离 `GROK_HOME` 里也有自己的 `models_cache.json` 和 `experiments_remote.json`。上述真实路径与本机正在写 `~/.grok` 的用户会话同类，没有把探针技能或命令写进去，也没有还原用户文件。
