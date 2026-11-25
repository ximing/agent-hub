# Codex CLI 0.170.0

HOME：`/tmp/ah-t02-suite/home`。`CODEX_HOME=/tmp/ah-t02-suite/codex-home`。  
仓库 CWD：`/private/tmp/ah-t02-suite/repo`。子目录与非 git 目录同 Claude 记录。  
登录：`codex login status` 为 `Not logged in`。`codex exec --ephemeral --skip-git-repo-check --json` 在 25 秒时超时，只看到 `thread.started` 和 `turn.started`，stderr 要求继续从 stdin 读，并提示项目本地配置未信任。这不是调用成功。  
发现命令：`codex debug prompt-input ping-ah-probe`。退出码 0。下面的“出现”指该 JSON 文本里有对应标记。  
清理：临时 `CODEX_HOME` 已删。真实 `~/.codex` 的 sqlite wal 与 `models_cache.json` 在套件期间 mtime 变化，与已在运行的 `codex --yolo` 同期；隔离 home 里有另一套 sqlite。未改用户配置，未还原。

## C-01 BLOCKED

技能进入模型可见 prompt：`ah-probe-d16`、`ah-probe-gsagents`、`ah-probe-c09sym`、`ah-probe-c10agents`、`ah-probe-c10codex`。  
`.codex/commands/ah-probe-c01pcodex.md` 和 `CODEX_HOME/prompts/ah-probe-old.md` 的标记不在 prompt 中。没有生成替代 `SKILL.md`。  
`CODEX_HOME/config.toml` 的 preset 正文也不在 prompt 中。  
没有 `$name` 或 `/presets` 数字调用。列表有了，调用没有，整项阻塞。

## C-02 PASS

根 CWD 能看到仓库 `.agents/skills` 与用户 `.agents/skills`。子目录额外出现 `ah-probe-c02sub`，根技能仍在。非 git CWD 只有 `ah-probe-c02ng` 和 `ah-probe-gsagents`，没有父目录的 `ah-probe-c02par`，也没有仓库技能。

## C-03 PASS

在用户 `.agents/skills/ah-probe-d16` 放了描述 `global-copy ah-probe-d16global`，项目实体包描述仍是 `shared entity ah-probe-d16`。同一次 `prompt-input` 里两句描述各出现一次。同名技能同时可见，不是项目覆盖全局。没有插件探针。

## C-04 PASS

新进程。加入 `.agents/skills/ah-probe-c04` 后 prompt 含 `desc ah-probe-c04a`。改描述后只含 `desc ah-probe-c04b`。删除目录后两个标记都没有。没有保持旧会话，所以不声称会话内热更新。

## C-05 BLOCKED

preset 文本不在启动 prompt 里，说明编号模板没有在启动时注入。没有打开 `/presets` 按数字。技能上的 `disable-model-invocation` 没有把 `ah-probe-d16` 移出 prompt。未写 `agents/openai.yaml`。不能把“没自动出现 preset”写成 Command 门控已通过。

## C-06 BLOCKED

没有把 `$ARGUMENTS` 写进 preset。preset 调用没发生，看不到参数槽。Codex 这项不伪造 `$ARGUMENTS`。

## C-07 BLOCKED

项目里有带 glob 的 `.agents/rules/ah-probe-c01ar.md` 和 Claude `paths` 规则。`prompt-input` 不含 `ah-probe-c01ar` 或 `ah-probe-c01pr`。没有新建 `AGENTS.md`、`AGENTS.override.md` 或 `.rules`。启动 prompt 没有把这些文件当成访问触发规则注入。

结果降为 BLOCKED：只有启动 prompt 里没有规则标记，没有访问触发证据。

## C-08 BLOCKED

缺 `SKILL.md` 的 `ah-probe-c08miss` 不在 prompt。没有另放一份坏 frontmatter 的 `SKILL.md`，也没有大文件或错误 policy。坏 YAML 只放在 Claude/Grok 命令文件里，Codex 本来就不读该命令路径。

## C-09 PASS

`.agents/skills/.hidden/ah-probe-c09hid` 不在 prompt。`d1/.../d6/ah-probe-c09d6` 与更深的 `d7` 都不在。gitignore 下的 `ah-probe-c09gi` 在。指向 `ah-probe-c09symtgt` 的相对链接 `ah-probe-c09sym` 在。隐藏目录与本次深度未发现；gitignore 不排除；链接可发现。

## C-10 PASS

同名 `ah-probe-c10dup` 在 `.agents/skills`（标记 `ah-probe-c10agents`）和 `.codex/skills`（标记 `ah-probe-c10codex`）。prompt 里两个标记都在。两个目录都是读取者，没有合成一个覆盖赢家。

## C-11 PASS

`sandbox-exec -f` 使用 `(allow default)(deny network*)`。`codex debug prompt-input` 退出码 0，输出仍含 `ah-probe-d16`。Hub 在线库不存在，没有另一个在线客户端可调用。本地 prompt 组装在拒网后仍包含已放在磁盘上的技能。

## C-12 NOT_RUN

没有 Hub 更新/移除，不能测冲突保留。

## N-01 BLOCKED

任意命令文件和旧 `prompts/*.md` 没有进入 prompt，也没有变成 `SKILL.md`。合法 preset 写在 `CODEX_HOME/config.toml` 的 `tui.presets.<digit>`。非法键、超长和 `!` 开头被拒绝，且配置文件 sha256 不变。见 N-10 的具体 stderr。这不是 TUI 里按数字调用。

结果降为 BLOCKED：命令文件未进入 prompt 不足以证明任意 `/name` 被拒绝。TOML 槽位校验观察保留，但不把整项维持为 PASS。

## N-02 BLOCKED

没有用户按键调用，也没有模型回合。preset 未自动进入 prompt，只是启动未注入，不是 N-02 的两段都已证明。

## N-03 BLOCKED

启动 prompt 不含规则标记。没有再做一次非匹配路径的工具访问对照。不把整项标成通过。

## N-04 BLOCKED

没有匹配文件的工具访问，也没有注入事件。

## N-05 BLOCKED

没有分工具记录。

## N-06 BLOCKED

根 CWD 的 prompt 不含子目录规则标记 `ah-probe-n06sub`。子目录技能 `ah-probe-c02sub` 只在子目录 CWD 出现，不在根 CWD 出现。发现边界按 CWD 到仓库根，不会因为根上的 prompt 去装载未扫描到的子目录规则正文。

结果降为 BLOCKED：只有启动 prompt 里没有规则标记。

## N-07 NOT_RUN

没有已注入内容可观察保留或删除。

## N-08 NOT_RUN

产品计划不存在，不能返回 `unsupported`。CLI 侧只确认没有新建 `AGENTS.md` 或 hook。这不替代产品用例。

## N-09 BLOCKED

用户层 preset 3 的 input 是 `ah-probe-n09user`。项目 `.codex/config.toml` 只写了 preset 3 的 input `ah-probe-n09proj`，没有 label。`codex exec` stderr：`Untrusted project-local configuration is disabled.` 未执行 `--trust`，以免把信任写到不确定的位置。没有有效配置转储能显示 label 是否继承。两份文件都还在临时盘上，真实 `~/.codex/config.toml` 不在污染清单里。

## N-10 BLOCKED

没有 TUI，没有打开 `/presets` 后按数字。下面只是新进程读配置的校验，配置字节未被 CLI 改写：

| 配置 | 退出码 | stderr |
|---|---|---|
| `tui.presets.0`–`9` 各一条短 input | 0 | 空 |
| `tui.presets.10` | 1 | `tui.presets.10: slot must be a single digit from 0 to 9` |
| input 8000 字节 | 0 | 空 |
| input 8001 字节 | 1 | `tui.presets.0: Preset input cannot exceed 8,000 UTF-8 bytes.` |
| input `!echo ah-probe-n10bang` | 1 | `tui.presets.0: Presets support prompts and slash commands, not shell commands.` |

这些字符串没有进入成功那次的 prompt。热重载未测。

## D-16 BLOCKED

项目实体包 `.agents/skills/ah-probe-d16/SKILL.md` 的描述出现在 prompt 的技能段。Codex 不需要 Claude 软链接或 agy `skills.json`。`refs/note.txt` 未被点名。资源读取 `NOT_RUN`。

结果降为 BLOCKED：资源 `refs/note.txt` 没有被读取，agy manifest 也没有通过，整项不能 PASS。
