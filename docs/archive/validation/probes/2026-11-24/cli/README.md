# CLI 隔离验收记录（2026-11-24）

这一轮补 2026-11-22 没做完的实机项。产品冲突、计划拒绝和会话撤回（C-12、N-07、N-08）仍是 `NOT_RUN`。正式落盘没有打开。

## 环境

- Claude Code CLI `2.1.331`。隔离配置未登录，没有开浏览器。
- Codex CLI `0.171.0`。隔离 `CODEX_HOME` 里完成了技能读取。
- Grok Build `1.0.92`。隔离 `GROK_HOME` 里完成了技能读取。
- Antigravity 隔离轮次是 `agy 1.5.14`，`--print` 认证超时。随后用本机已登录的 `agy 1.5.16` 补了项目技能资源读取。
- 隔离根分别是 `/tmp/ah-t24-claude`、`/tmp/ah-t24-codex`、`/tmp/ah-t24-grok`、`/tmp/ah-t24-agy`，记录写完后已删除。
- 真实 `~/.claude`、`~/.codex`、`~/.grok`、`~/.gemini`、`~/.agents` 没有本次 `ah-probe` 文件。

## 结果计数

四个客户端 × 23 个 ID，共 92 格。

| 结果 | 数量 |
|---|---|
| PASS | 33 |
| FAIL | 5 |
| BLOCKED | 26 |
| NOT_RUN | 28 |

分表见 [claude.md](claude.md)、[codex.md](codex.md)、[grok.md](grok.md)、[agy.md](agy.md)。

| ID | Claude 2.1.331 | Codex 0.171.0 | Grok 1.0.92 | agy |
|---|---|---|---|---|
| D-16 | PASS | PASS | PASS | PASS |
| C-08 | FAIL | PASS | FAIL | BLOCKED |

## 为什么正式部署仍然关闭

- 共享 `.agents/skills` 的项目实体包，Codex、Grok 和已登录的 agy 1.5.16 都打开了 `refs/note.txt`。Claude 经 `.claude/skills/<slug>` 链接打开了它。agy 的全局 `skills.json` 也用一条绝对路径打开了只存在于该路径下的资源文件。正式部署开关仍未打开。
- Claude 2.1.331 和 Grok 1.0.92 仍会列出损坏的 YAML 命令，且没有诊断。
- Claude 的规则注入没有 harness 事件。Grok 把带路径条件的规则在匹配文件被读到之前就当成常驻规则。Codex 没有注入规则，也没有写 `AGENTS.md`。agy 没有 glob 激活记录。
- agy 的独立 Command 仍是 unknown，格子记 BLOCKED。

`deploymentEnabled` 对全部 16 个配置仍返回 `enabled: false`。
