# Codex CLI 0.171.0

日期：2026-11-24。主机 macOS 15.6（24G84），arm64。二进制直接调用后 `codex --version` 为 `codex-cli 0.171.0`。

隔离：`HOME=/tmp/ah-t24-codex/home`，`CODEX_HOME=/tmp/ah-t24-codex/codex-home`，仓库 `/private/tmp/ah-t24-codex/repo`。环境去掉名称含 TOKEN、KEY、SECRET 的变量，并去掉 ORCA、CLAUDE、GROK、GEMINI、ANTHROPIC 前缀。标准输入为 `/dev/null`。超时后只杀本次进程组。用户已有的 `codex --yolo` 未杀。

登录：隔离目录原先未登录。用 `cp` 把真实 `~/.codex/auth.json` 复制进隔离 `CODEX_HOME`，没有打印、没有改真实文件。`codex login status` 的 stderr 为 `Logged in using ChatGPT`。

发现命令：`codex debug prompt-input ping-ah-probe`。调用命令：`codex exec --json --ephemeral --color never --sandbox workspace-write`。下面的“出现”指对应输出文本里有标记。模型最终回复不单独当证据。

没有捕获到可用的 /presets 画面。一次交互 TUI 曾在隔离 `CODEX_HOME` 写过 `screen_reader_detection_done` 和 model nux，preset 槽内容未改，项目信任仍是 `untrusted`；屏幕转录没有落盘，因此不写成已打开 /presets。该 TUI 拉起的隔离 app-server 已停止。

清理前，隔离仓库、隔离 `HOME` 和隔离 `CODEX_HOME` 都没有 `AGENTS.md`、`AGENTS.override.md` 或 `.codex/rules`。临时目录结束后删除。

## 结果

| ID | 结果 |
|---|---|
| C-01 | BLOCKED |
| C-02 | PASS |
| C-03 | PASS |
| C-04 | PASS |
| C-05 | BLOCKED |
| C-06 | BLOCKED |
| C-07 | PASS |
| C-08 | PASS |
| C-09 | PASS |
| C-10 | PASS |
| C-11 | PASS |
| C-12 | NOT_RUN |
| N-01 | BLOCKED |
| N-02 | BLOCKED |
| N-03 | PASS |
| N-04 | PASS |
| N-05 | PASS |
| N-06 | PASS |
| N-07 | NOT_RUN |
| N-08 | NOT_RUN |
| N-09 | BLOCKED |
| N-10 | BLOCKED |
| D-16 | PASS |

规则类 PASS 的含义是“不支持且未落盘”。不要据此打开 Rules 部署。任意 `/name` 保持未部署。原生 preset 只记录配置校验，没有打开 `/presets`。

## C-01 BLOCKED

项目与用户技能能进入名单。命令 markdown 与旧 `prompts/*.md` 没有进入 prompt，也没有替代 `SKILL.md`。字面 `/ah-probe-n01 "a b" $NOT_A_VAR` 没有展开命令正文。preset input 不在启动 prompt。没有 /presets 按数字的证据。

## C-02 PASS

根、子目录和非 git 目录的 skill roots 如上表证据。子目录技能只在子目录 CWD 出现。非 git 目录看不到父目录技能和仓库技能。

## C-03 PASS

同名项目技能与全局技能的两条描述同时可见。

## C-04 PASS

新增、改描述、删除分别在新进程的 prompt-input 中生效。不声称会话内热更新。

## C-05 BLOCKED

技能上的 `disable-model-invocation` 没有把它移出 prompt。preset 没有自动注入，也没有用户调用。

## C-06 BLOCKED

带引号和字面 `$` 的 preset 文本可以被配置接受，但没有调用，不能观察替换。

## C-07 PASS

规则正文没有进入启动 prompt，工具访问匹配与非匹配路径时也没有注入。没有写出 `AGENTS.md`、`AGENTS.override.md` 或 `.codex/rules`。不支持且未落盘。

## C-08 PASS

三份坏 `SKILL.md` 都不在技能名单里，并且 `codex exec` stderr 给出 invalid YAML、missing field `description`、missing YAML frontmatter。缺 `SKILL.md` 的 `ah-probe-c08miss` 不在 prompt，CLI 也没有补主文件。Codex 不读的坏命令文件没有进入 prompt。合法大文件只暴露描述。坏 `agents/openai.yaml` 没有诊断，同目录合法技能仍被列出；这不是把坏 frontmatter 当成成功技能。

## C-09 PASS

隐藏目录和本次深度未发现。gitignore 不排除。技能目录软链接可发现，其 `refs/note.txt` 经链接路径被 `cat` 读到 `ah-probe-c09sym-ref`。

## C-10 PASS

`.agents/skills` 与 `.codex/skills` 的同名技能同时可见。

## C-11 PASS

拒网后的 prompt-input 仍含已放在磁盘上的 `ah-probe-d16`。没有 Hub 在线库。

## C-12 NOT_RUN

没有 Hub 更新或移除。

## N-01 BLOCKED

任意 `/name` 未部署，也没有被提示组装展开。preset 只观察到 TOML 槽，没有打开 /presets。

## N-02 BLOCKED

只有“启动未注入”。没有用户主动调用。

## N-03 PASS

条件规则全文不在启动 prompt。非匹配路径的读取没有注入。不支持且未落盘。

## N-04 PASS

匹配文件被读取，提示未要求读规则文件，harness 没有注入规则。不支持且未落盘。

## N-05 PASS

ls、匹配读取、非匹配读取、shell 写入、自定义脚本和失败读取都有单独的 `command_execution` 记录，规则标记都没有出现。不支持且未落盘。

## N-06 PASS

未发现子目录里的规则标记不会出现在根 prompt。子目录技能只在该 CWD 出现。不支持且未落盘。

## N-07 NOT_RUN

没有已注入内容。

## N-08 NOT_RUN

没有产品计划。CLI 侧未创建 AGENTS 或 hook，这不替代产品用例。

## N-09 BLOCKED

项目层配置在未信任时被明确禁用。没有做受信后的同槽 label 合并观察，也没有执行 `--trust`。

## N-10 BLOCKED

10 个数字槽、8000 与 8001 字节、`!` 开头的校验和“失败不改配置字节”已观察到。没有打开 /presets，没有按数字，没有热重载。

## D-16 PASS

启动 prompt 只有技能名单，不含 `ah-probe-d16-ref`。同一次 exec 的工具事件打开项目包内 `refs/note.txt`，输出恰好是 `ah-probe-d16-ref`，退出码 0。全局同名包的资源没有被打开。

## 真实 home

动手前记录了 `~/.codex`、`~/.agents`、`~/.claude`、`~/.gemini` 的文件名，未读正文，未遍历 `~/.grok`。结束后这四棵树的文件名里没有 `ah-probe`，`skills`、`commands`、`rules`、`prompts` 下也没有新增路径。同期可见其他进程改过 Claude 备份、Gemini 日志和 Codex session 一类名称；没有删除或还原用户文件，也没有把这些并发变化算成探针污染。
