# CLI 隔离验收记录（2026-11-22）

本轮是手工探针，不是 Agent Hub 部署。产品冲突、计划拒绝和在线库行为没有实现，相关条目保持 `NOT_RUN`。模型回复“已遵守规则”未当作证据。

## 环境

- 主机：macOS 15.6（24G84），arm64。
- Claude Code CLI `2.1.330`，二进制 `/Users/ximing/.local/share/claude/versions/2.1.330`。
- Codex CLI `codex-cli 0.170.0`。
- Grok Build `grok 1.0.92 (b06756fd6256)`。
- Antigravity `agy`：同日第一次 `--version` 为 `1.5.12`，本轮套件启动时为 `1.5.14`。未执行 `agy update`。二进制 `/Users/ximing/.local/bin/agy` 的 mtime 在两次版本检查之间变化。该路径不在配置目录监视清单内，未改回。
- 隔离根：`/tmp/ah-t02-suite`（已删除）。`HOME=/tmp/ah-t02-suite/home`，`CLAUDE_CONFIG_DIR=/tmp/ah-t02-suite/claude-cfg`，`CODEX_HOME=/tmp/ah-t02-suite/codex-home`，`GROK_HOME=/tmp/ah-t02-suite/grok-home`。子进程环境去掉了 token、key、Orca 插件目录和 `ORCA_CLAUDE_CONFIG_DIR`。标准输入为 `/dev/null`。超时后杀进程组。
- 探针模板：`tests/fixtures/cli-probes/`。临时仓库 `/private/tmp/ah-t02-suite/repo`。没有创建 `AGENTS.md`、`CLAUDE.md`、`GEMINI.md`、`.grok/rules`、`.codex/rules`。结束后这些文件仍不存在。
- 四端隔离环境都没有可用登录。没有复制真实 token，也没有改用户登录配置。`claude -p`、`grok -p`、`codex exec`、`agy --print` 均未完成模型回合。

## 配置 home

| CLI | 变量或位置 | 依据 |
|---|---|---|
| Claude | `CLAUDE_CONFIG_DIR` | 二进制含该字符串。`claude auth status` 的 `configDirectory` 和 debug 的 `Loading skills from: user=...` 都落在隔离目录。 |
| Codex | `CODEX_HOME` | `--help` 写明 `$CODEX_HOME/<name>.config.toml`。doctor 的 control socket 在隔离 `CODEX_HOME` 下。 |
| Grok | `GROK_HOME` | `--help` 未列出该变量。1.0.92 二进制内嵌文档写明 `GROK_HOME` 覆盖默认 `~/.grok`。`inspect` 的全局技能路径和 `--trust` 写入的 `trusted_folders.toml` 都在隔离 `GROK_HOME`。每次调用另传 `--leader-socket` 到临时路径。 |
| agy | 无独立 home 开关 | `--help` 没有配置 home。进程日志写明 app data 为 `$HOME/.gemini/antigravity-cli`，并迁移 `$HOME/.gemini/config`。本次日志路径都在隔离 `HOME` 下。 |

## 结果计数

四个客户端 × 23 个 ID（C-01–C-12、N-01–N-10、D-16）共 92 格。

| 结果 | 数量 |
|---|---|
| PASS | 17 |
| FAIL | 2 |
| BLOCKED | 49 |
| NOT_RUN | 24 |

分表见 [claude.md](claude.md)、[codex.md](codex.md)、[grok.md](grok.md)、[agy.md](agy.md)。能力档案见 [capability-profile.json](capability-profile.json)。文档里的旧支持结论没有改写成 runtime PASS。`runtimeVerified: true` 只用于本次对应检查为 PASS 的项。

| ID | Claude 2.1.330 | Codex 0.170.0 | Grok 1.0.92 | agy 1.5.14 |
|---|---|---|---|---|
| C-01 | BLOCKED | BLOCKED | BLOCKED | BLOCKED |
| C-02 | PASS | PASS | PASS | BLOCKED |
| C-03 | PASS | PASS | PASS | BLOCKED |
| C-04 | BLOCKED | PASS | PASS | NOT_RUN |
| C-05 | BLOCKED | BLOCKED | BLOCKED | BLOCKED |
| C-06 | BLOCKED | BLOCKED | BLOCKED | BLOCKED |
| C-07 | BLOCKED | BLOCKED | BLOCKED | BLOCKED |
| C-08 | FAIL | BLOCKED | FAIL | NOT_RUN |
| C-09 | BLOCKED | PASS | PASS | NOT_RUN |
| C-10 | PASS | PASS | PASS | NOT_RUN |
| C-11 | BLOCKED | PASS | PASS | NOT_RUN |
| C-12 | NOT_RUN | NOT_RUN | NOT_RUN | NOT_RUN |
| N-01 | PASS | BLOCKED | PASS | BLOCKED |
| N-02 | BLOCKED | BLOCKED | BLOCKED | BLOCKED |
| N-03 | BLOCKED | BLOCKED | BLOCKED | BLOCKED |
| N-04 | BLOCKED | BLOCKED | BLOCKED | BLOCKED |
| N-05 | BLOCKED | BLOCKED | BLOCKED | BLOCKED |
| N-06 | BLOCKED | BLOCKED | NOT_RUN | BLOCKED |
| N-07 | NOT_RUN | NOT_RUN | NOT_RUN | NOT_RUN |
| N-08 | NOT_RUN | NOT_RUN | NOT_RUN | NOT_RUN |
| N-09 | NOT_RUN | BLOCKED | NOT_RUN | NOT_RUN |
| N-10 | NOT_RUN | BLOCKED | NOT_RUN | NOT_RUN |
| D-16 | BLOCKED | BLOCKED | BLOCKED | BLOCKED |

## 污染检查

动手前对 `~/.claude`、`~/.codex`、`~/.grok`、`~/.gemini`、`~/.agents`、`~/.config/claude`、`~/.config/codex` 做了路径、mtime、size 清单（未读正文）。约 3600989 条，sha256 `7131c0829fbac35905450db9b2aeb01e699d9210d781f324cdabff4e1fb99ffb`。`~/.grok/worktrees` 体量极大，套件窗口改为：小目录全量比较，`worktrees` 与 `sessions` 只比较直接子项。Application Support 只比较一层名称。比较时排除本会话自己的 `~/.grok/sessions/.../01a20321-b72b-79f3-9c36-cb1d05b7a79f` 及其祖先目录 mtime。

`--version` / `--help` 在隔离 home 下执行后，上述根目录 inode 无变化。套件期间真实路径有 mtime 变化，但没有技能、命令、规则、`config.toml`、`auth.json` 或 `skills.json` 被新增或改写。同期机器上已有用户进程：`agy acp`（pid 15121）、另一个 `agy`（pid 29959）、两个 `codex --yolo`，以及本会话 Grok 写自己的 session/log。隔离 `CODEX_HOME` 和 `GROK_HOME` 内另有各自的 sqlite/log。

未归因到探针的并发变化：

- `~/.grok/logs/unified.jsonl`、`~/.grok/worktrees.db-shm`、`~/.grok/experiments_remote.json`、`~/.grok/models_cache.json`
- `~/.grok/memtrace/*.jsonl` 与 `~/.grok/process-records/MBP-ximing-011.local/*.json`
- `~/.codex/logs_2.sqlite-wal`、`~/.codex/models_cache.json`（套件结束后仍在变）
- `~/.gemini/antigravity-cli/log/acp-server-20261122_195525-15121.log`（与已有 pid 15121 同名）

新增且归属不确定：`~/.gemini/antigravity-cli/log/cli-20261122_200246.log`。内容不含 `ah-t02` 或临时仓库路径。本轮 `agy --print` 的日志写在隔离 `HOME`。未删除、未还原任何用户文件。没有把任一 CLI 标成污染 FAIL。

## 阻塞与未运行

- 阻塞主因：隔离 home 无 Claude / Codex / Grok / agy 登录。显式展开、`inspect` 和 Codex `prompt-input` 不需要登录；模型回合、工具读取、Rules 注入、preset 按键和 agy 技能列表需要登录或 TUI，未做。
- C-12、N-07、N-08 是 Hub 冲突、注入后的保留/撤回、以及计划返回 unsupported。产品不存在，四端 `NOT_RUN`。
- N-09、N-10 只适用于 Codex。Codex 的槽位校验有观察，但项目层未信任且没有打开 `/presets`，所以这两项仍是 `BLOCKED`。
- Grok N-06 按验收原文不能把动态 tracker 算通过，标 `NOT_RUN`。
- C-11 的 Hub 在线库不存在。Codex 与 Grok 的本地发现在 `sandbox-exec` 拒网后仍成功；Claude 拒网后的那次输出没有技能名单，标 `BLOCKED`。agy 未做拒网。
- 资源文件 `refs/note.txt` 在临时包内，四端都没有单独打开它。结果降为 BLOCKED：发现入口的观察保留，但资源未被读取且 agy manifest 未通过，Claude、Codex、Grok 的 D-16 不再标 PASS。

## 清理

临时目录 `/tmp/ah-t02-suite`、`/tmp/ah-t02-smoke`、`/tmp/ah-t02-smoke2`、`/tmp/ah-t02-help` 和变更前清单已删除。真实 home 未改回。仓库仅新增本目录和 `tests/fixtures/cli-probes/`。未提交 git。
