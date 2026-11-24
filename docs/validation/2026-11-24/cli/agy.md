# Antigravity CLI agy 1.5.14（2026-11-24）

本轮只补隔离实机里没做完的项。没有改产品代码，没有 `agy update`，没有打开浏览器登录。模型回复“已遵守”没有当作证据。

## 环境

- 主机：macOS 15.6（24G84），arm64。
- `agy --version`：`1.5.14`。二进制 `/Users/ximing/.local/bin/agy`。同一次进程日志写 `Language server version: 1.5.16`。对外版本以 `--version` 为准，不把语言服务器版本改写成 CLI 版本。
- 隔离根：`/tmp/ah-t24-agy`（结束后已删除）。`HOME=/tmp/ah-t24-agy/home`。临时仓库 `/tmp/ah-t24-agy/repo`（`git init`，无提交）。没有创建 `AGENTS.md`、`GEMINI.md`、`CLAUDE.md`。
- 命令形态：

```text
agy --dangerously-skip-permissions --print-timeout 90s --output-format stream-json \
  --log-file <隔离日志> --settings <仅含临时仓库 trustedWorkspaces> --print /skills
```

- 日志里的 app data 是 `/tmp/ah-t24-agy/home/.gemini/antigravity-cli`，`workspaceDirs=[/private/tmp/ah-t24-agy/repo]`。没有指向真实 `~/.gemini` 下的技能路径。
- 另有一行 `Failed to resolve GeminiDir ".gemini"`（相对路径被拒绝），随后仍落到上面的隔离 app data。
- 标准输入 `/dev/null`。`open` 被临时 PATH 拦住，没有完成浏览器登录。没有打印令牌或密钥。
- 已有进程 `agy --dangerously-skip-permissions`（pid 29959）未杀。本轮两个探针进程自己以认证超时退出。

## 认证

两次 `--print /skills` 都在约 60 秒退出，退出码 1。stderr 是认证超时；stdout 为 `authentication failed or timed out`，`num_turns` 为 0。

日志顺序：

- `Print mode: not authenticated, trying silent auth`
- 约 14 毫秒后 `Print mode: silent auth failed`
- `triggering interactive OAuth`，然后 `Print mode: auth timed out`

隔离 HOME 里没有可用登录。把真实 `Library/Application Support/Antigravity/credential-user-scope` 复制到隔离 HOME 的对应位置后，静默认证仍然失败。没有把钥匙串条目抄出来，也没有改真实 `~/.gemini`。需要交互登录，按规则停在 BLOCKED。

认证前的日志没有 `Reloading system slash commands`，没有技能名，没有 `ah-probe`，没有规则文件名，也没有 YAML 诊断。

## 独立 Command：unknown

磁盘上放了四份没有 `SKILL.md` 的候选，标记互不相同：

- 仓库 `.agents/workflows/ah-probe-cmdwf.md`
- 仓库 `.agents/commands/ah-probe-cmdmd.md`
- 隔离 `HOME/.gemini/config/workflows/ah-probe-cmdgwf.md`
- 隔离 `HOME/.gemini/commands/ah-probe-cmdtoml.toml`

日志没有点名其中任何一个，也没有斜杠展开。不能把 Skill 的 `/name` 写成 Command。格子结果是 BLOCKED。支持状态保持 unknown，不标 PASS，也不把“这次没看见”写成已经证明不支持。

## D-16

隔离配置认证超时，下面这些文件当时没有被读到。随后用本机已登录的 `agy 1.5.16` 补了项目实体包。`--settings` 只在这一次会话里信任临时仓库，没有写入真实 `settings.json`。静默认证成功。`/ah-probe-d16` 被展开为 skill。`read_file` 打开了 `/tmp/ah-agy-live/repo/.agents/skills/ah-probe-d16/refs/note.txt`，回复里有标记 `ah-probe-d16-ref`。那一次没有改全局 `skills.json`。

临时仓库已删。新产生的会话库 `conversations/5085dbc4-68da-4529-9c25-d1bf85056262.db` 已删。真实 `~/.agents/skills`、`~/.gemini/config/skills` 和 `trustedWorkspaces` 没有变化。

隔离轮次里放好、但当时没读到的布局：

- 项目实体包 `.agents/skills/ah-probe-d16/`，资源 `refs/note.txt`
- 相对软链接 `.agents/skills/ah-probe-d16link` → `../../../ext/ah-probe-d16link`
- 项目 `.agents/skills.json` 的 `entries[0].path` 为 `tools/agents/skills`，其下一层是 `ah-probe-d16man`
- 全局目录 `HOME/.gemini/config/skills/ah-probe-d16global/`
- 全局 `HOME/.gemini/config/skills.json` 的绝对 path 指向 `/tmp/ah-t24-agy/ext/abs-parent`（下一层是 `ah-probe-d16abs`）

这些文件只存在于当时的隔离盘，那一轮日志没有技能名。项目实体包的资源读取以上面这次已登录运行为准。

## 全局 skills.json

本机原来没有 `~/.gemini/config/skills.json`。另一次已登录运行前，写了一份只含一条绝对路径的文件，指向 `/tmp/ah-agy-global/ext`。技能 `ah-probe-d16g` 只放在这个目录下，不在空仓库、`~/.agents/skills` 或 `~/.gemini/config/skills` 里。`agy 1.5.16` 从空仓库启动。静默认证成功。`/ah-probe-d16g` 被展开为 skill。`read_file` 打开了 `/tmp/ah-agy-global/ext/ah-probe-d16g/refs/note.txt`，结果含 `ah-probe-d16g-ref`。

测完后删除了这份新建的 `skills.json`、临时目录，以及会话库 `conversations/8b7239c9-8d7d-4389-b880-94f9adeeb5bc.db`。`~/.gemini/config/skills/orchestration` 还在。`trustedWorkspaces` 没有变化。

## C-07 / 匹配文件触发 BLOCKED

规则已在磁盘上，没有激活证据：

- `.agents/rules/ah-probe-c07.md`，`globs` 为 `src/match/**/*.txt`
- `.agents/rules/ah-probe-c07star.md`，`globs` 为 `**/src/match/**/*.txt`
- 隔离 `HOME/.gemini/config/rules/ah-probe-c07g.md`，同一类 `**/` 模式
- 匹配文件 `src/match/hit.txt`、不匹配文件 `src/other/miss.txt` 都没有被工具打开

没有 harness 注入、未注入或 glob 命中记录。文件还在磁盘上不算 PASS。

## C-08 BLOCKED

隔离仓库里有坏 YAML 技能、缺 `SKILL.md` 的目录、约 100 KB 的技能、非法 `disable-model-invocation`、非法 `trigger` 的规则，以及约 30 KB 的规则。日志没有解析失败、跳过、截断或超限诊断。认证停在加载器说话之前。不能把“没看到诊断”写成静默接受，也不能写成 PASS。

## 明确未跑

C-12、N-07、N-08 保持 NOT_RUN。本轮没有 Hub 冲突、已注入会话，也没有计划返回 unsupported。没有为 agy 新建 `GEMINI.md` 或 `AGENTS.md`。

C-02、C-03、C-04、C-06、C-09、C-10、C-11、N-05、N-06、N-09、N-10 本轮没有单独开跑，记 NOT_RUN。N-09、N-10 不是 agy。

## 真实 home

动手前和结束后，`~/.gemini` 与 `~/.agents` 的一层文件名相同。两棵树里没有 `ah-probe` 或 `/tmp/ah-t24` 字节。没有真实 `~/.gemini/config/skills.json`。没有删除或改回任何用户文件。

同一时间窗里，真实 `~/.gemini/antigravity-cli/log/` 有别的 `agy` 日志（工作目录是 `/` 或另一个仓库，app data 是真实 `~/.gemini/antigravity-cli`）。那些日志不含本探针路径，不归到这次隔离进程。

## 清理

`/tmp/ah-t24-agy` 已删除。未提交 git。未改 `packages/`、`swift/`、`apps/`。
