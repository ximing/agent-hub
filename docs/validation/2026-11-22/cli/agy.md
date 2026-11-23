# Antigravity CLI agy 1.5.14

套件内 `agy --version` 为 `1.5.14`。同日更早一次 `--version` 是 `1.5.12`。未故意升级。  
`--help` 没有配置 home 变量。进程日志写明：

- `CLI app data directory: /tmp/ah-t02-suite/home/.gemini/antigravity-cli`
- 迁移目标：`/tmp/ah-t02-suite/home/.gemini/config/skills`
- `workspaceDirs=[/private/tmp/ah-t02-suite/repo]`

HOME 隔离生效。日志没有出现真实 `~/.gemini` 下的技能路径。  
命令形态：

```text
agy --print-timeout 20s --output-format json --log-file <隔离日志> --print ping-ah-probe
```

四次（根、显式 `/ah-probe-d16`、子目录、非 git）都在约 33 秒被进程组杀掉。stderr 要求浏览器登录，stdout 为 `authentication failed or timed out`。日志在认证前有 `Reloading system slash commands and skills`，随后 `Slash commands unchanged`，没有任何 `ah-probe` 名称。独立 Command 仍未核实，不用 Skill 的 `/name` 填这个缺口。  
清理：隔离 `HOME/.gemini` 已随临时目录删除。真实 `~/.gemini/config/skills.json` 不在变更清单。新增的 `cli-20261122_200246.log` 不含探针路径，未删除。

## C-01 BLOCKED

认证停在技能名单之前。不能证明项目或全局 Command、Skill、Rule、Prompt 被发现，也不能证明不存在。未把超时当成调用。

## C-02 BLOCKED

根、子目录、非 git 都启动过，日志只有认证失败，没有目录边界。

## C-03 BLOCKED

同名全局与项目谁生效没有名单可看。

## C-04 NOT_RUN

没有一次成功的列表，就没有做新增、修改、删除对照。

## C-05 BLOCKED

没有斜杠展开事件，也没有模型门控。

## C-06 BLOCKED

没有参数展开。

## C-07 BLOCKED

`.agents/rules/ah-probe-c01ar.md` 和隔离 `HOME/.gemini/config/rules/ah-probe-c01agr.md` 已放好。日志没有 glob 激活或“未注入”。不能用文件还在磁盘代替触发证据。

## C-08 NOT_RUN

没有 agy 对坏 YAML 或然缺 `SKILL.md` 的诊断输出。

## C-09 NOT_RUN

没有发现名单，看不到隐藏目录、链接或深层包的边界。

## C-10 NOT_RUN

没有读取者名单。

## C-11 NOT_RUN

没有对 agy 做拒网。认证失败不是断网成功。

## C-12 NOT_RUN

Hub 冲突逻辑不存在。

## N-01 BLOCKED

没有独立命令目录的发现结果。隔离 home 里也没有用 `SKILL.md` 冒充 Command。保持 unknown，不标 Command 通过。

## N-02 BLOCKED

`/ah-probe-d16` 与普通 ping 都停在登录，不能区分显式调用和自主调用。

## N-03 BLOCKED

没有启动上下文，不能证明 glob 规则未常驻，也没有非匹配访问。

## N-04 BLOCKED

没有匹配文件的工具访问。

## N-05 BLOCKED

没有分工具记录。

## N-06 BLOCKED

子目录规则已放置。认证前的日志不能证明“不会追加发现”。不把未观察到当成官方行为已验证。

## N-07 NOT_RUN

没有已注入会话。

## N-08 NOT_RUN

产品计划不存在。没有为 agy 新建 `GEMINI.md` 或 `AGENTS.md`。

## N-09 NOT_RUN

不是 Codex。

## N-10 NOT_RUN

不是 Codex。

## D-16 BLOCKED

隔离 `HOME/.gemini/config/skills.json` 有一条绝对 path，指向临时仓库 `.agents/skills/ah-probe-d16`。项目实体包和 Claude 相对链接也在。agy 日志没有读到这条 entry，也没有技能名。迁移试图把 `antigravity-cli/skills` 改名到 `config/skills`，因目标已存在而失败，仍写了 `.migrated`。这不是发现成功。资源文件未被点名。
