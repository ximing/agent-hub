# Grok Build CLI 1.0.92 (b06756fd6256)

二进制：`/Users/ximing/.grok/bin/grok`。  
HOME：`/tmp/ah-t02-suite/home`。`GROK_HOME=/tmp/ah-t02-suite/grok-home`。  
CWD 与 Claude 记录相同。  
发现命令：

```text
grok --trust inspect --json --leader-socket <临时 socket>
```

`--trust` 只写了隔离 `GROK_HOME/trusted_folders.toml`，路径是临时仓库和非 git 工作目录。`projectTrusted` 为 true。`grok -p --max-turns 1` 退出码 1：`Not signed in`。未走 device-code，未开浏览器登录。  
清理：临时 `GROK_HOME` 已删。真实 `~/.grok` 的日志、memtrace、process-records、`worktrees.db-shm` 有 mtime 变化，与本会话和其他 Grok 进程同期。探针技能没有写入真实 `~/.grok/skills` 或 `commands`。未还原用户文件。

`inspect` 列出的名称和路径如下。`userInvocable` 都是 true。输出对象没有 `disable-model-invocation` 字段。

## C-01 BLOCKED

信任后的根 CWD 列出项目命令 `ah-probe-c01pc`（`.grok/commands/ah-probe-c01pc.md`）、项目技能 `ah-probe-c01ps`、实体包 `ah-probe-d16`、全局命令 `ah-probe-c01gc`、全局技能 `ah-probe-gsgrok` 与 `ah-probe-gsagents`。  
`projectInstructions` 为空，规则标记不在其中。没有生成 `SKILL.md` 来代替命令，也没有生成 `.grok/rules`。  
`-p /ah-probe-c01pc` 在登录失败处结束，没有执行正文。发现通过，调用阻塞。

## C-02 PASS

根 CWD 的 `projectRoot` 是临时仓库。子目录 CWD 仍是同一 `projectRoot`，并多出 `sub/pkg/.grok/skills/ah-probe-c02sub`，根技能还在。非 git CWD 的 `projectRoot` 为 null，只列出该目录的 `.grok/commands/ah-probe-c02ng` 和全局项，看不到仓库技能，也看不到父目录技能。

## C-03 PASS

仓库内同名命令的 source path 是 `.grok/commands/ah-probe-c03same.md`（项目），全局同名文件不同时出现。非 git CWD 没有项目文件时，列出的是 `GROK_HOME/commands/ah-probe-c03same.md`。这次观察到的是项目条目挡住同名全局条目，不是测试前的假设，也不外推到其他客户端。

## C-04 PASS

新进程 `inspect`。添加 `ah-probe-c04.md` 后名单有该名。把 description 改成 `updated ah-probe-c04b` 后，下一次 `inspect` 的 description 就是这句。删除后名单没有 `ah-probe-c04`。未保持会话，不声称会话内热更新。

## C-05 BLOCKED

`inspect` 不显示禁用模型调用字段。`-p` 未登录，看不到模型技能过滤。无斜杠与未知命令都停在同一条未登录错误，不能当门控证据。

## C-06 BLOCKED

`/ah-probe-c06 alpha beta "gamma delta" $LITERAL` 未登录，没有参数替换输出。不根据文档里的空白拆分写成运行通过。

## C-07 BLOCKED

`projectInstructions` 在根、子目录和非 git 都是空数组。因此这次启动清单没有注入 `.agents/rules` 或 `.claude/rules` 的探针。没有做匹配文件访问。验收不允许用动态 tracker 的存在代替运行链，这里也没有调用它。

## C-08 FAIL

`ah-probe-c08bad.md` 的 YAML 不完整，`inspect` 仍列出它，description 为 `[unterminated`，`userInvocable` true，stderr 为空。没有诊断。缺 `SKILL.md` 的目录不在名单。大文件和错误 policy 未跑。坏命令被静默接受，本项失败。

## C-09 PASS

隐藏目录 `.agents/skills/.hidden/ah-probe-c09hid` 被列出。gitignore 技能和相对链接技能被列出。`.grok/commands/nested/ah-probe-c09nest.md` 不被列出。深层 `ah-probe-c09d6` 与 `ah-probe-c09d7` 不被列出。边界是：命令不递归；这次技能扫描能进隐藏目录和链接，但没到该深层包。

## C-10 PASS

同名 `ah-probe-c10dup` 只出现一次，path 是 `.grok/skills/ah-probe-c10dup/SKILL.md`，description 是 `desc ah-probe-c10grok`。`.agents` 里的另一份描述没有出现。不同名的 `.agents/skills/ah-probe-d16` 仍然出现。同名时这次留下的是 `.grok/skills` 那份；`.agents` 仍是其他名字的读取者。

## C-11 PASS

同一 `inspect` 经 `sandbox-exec` 拒绝 network 后退出码 0，仍列出 `ah-probe-c01pc` 和 `ah-probe-d16`。Hub 在线库不存在。本地清单在拒网后仍可读。

## C-12 NOT_RUN

没有 Hub 冲突处理。改探针后只看到 CLI 下次 `inspect` 会读新 description，这记在 C-04，不记成 C-12 通过。

## N-01 PASS

命令来自 `.grok/commands/*.md` 和 `GROK_HOME/commands/*.md`，不是同名 `SKILL.md`。文件内写了 `disable-model-invocation: true`。`inspect` 不回显该字段，所以字段已被执行这一点不成立；产物路径本身不是技能替代。

## N-02 BLOCKED

显式 `/name` 与无斜杠提示都因未登录退出，没有可区分的展开事件。

## N-03 BLOCKED

启动 `projectInstructions` 为空，规则全文不在这份启动清单里。没有非匹配访问对照。

## N-04 BLOCKED

没有匹配文件的工具访问。

## N-05 BLOCKED

没有分工具记录。

## N-06 NOT_RUN

子目录规则没有出现在根的 `projectInstructions`。验收写明不能把已查动态 tracker 无生产调用算通过。本项不标 PASS。

## N-07 NOT_RUN

没有已注入规则可观察切换、压缩或删除。

## N-08 NOT_RUN

产品不会返回计划状态。CLI 没有新建 `.grok/rules`、`AGENTS.md` 或 hook。这只是负向观察。

## N-09 NOT_RUN

不是 Codex。

## N-10 NOT_RUN

不是 Codex。

## D-16 BLOCKED

`inspect` 的 source path 是临时仓库内 `.agents/skills/ah-probe-d16/SKILL.md`。没有靠 Claude 链接才看见它。`refs/note.txt` 未被 `inspect` 点名。资源读取 `NOT_RUN`。

结果降为 BLOCKED：资源 `refs/note.txt` 没有被读取，agy manifest 也没有通过，整项不能 PASS。
