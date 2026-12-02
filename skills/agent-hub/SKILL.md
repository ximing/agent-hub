---
name: agent-hub
description: 通过 agent-hub CLI 搜索、创建、绑定、计划和查看 Agent Hub 资产。保存资产不是部署。技能编译门已开放。deploy apply 有 PAT 时会先 begin，但 begin 成功仍不写本机 Agent 目录。apply 失败时必须原样报告错误码。
user-invocable: true
disable-model-invocation: true
---

# Agent Hub 管理

通过 `agent-hub` CLI 管理云端资产、本机来源插件和原生 Skill 安装。先判断用户要的是搜索、保存、导入、安装还是更新，执行相应分支；不要把每个请求都走成创建资产、绑定、计划的流水线。

## CLI 安装与更新（每次调用先做）

本 Skill 必须连同 `scripts/` 和 `references/` 一起安装。先找到本 Skill 目录中的 [安装脚本](scripts/install-cli.sh)，使用它的实际绝对路径运行，不依赖当前工作目录：

```bash
bash "<本 Skill 目录>/scripts/install-cli.sh" --ensure
```

脚本比较本机版本与 GitHub Release 最新稳定版本（`cli-vX.Y.Z`）：缺失则下载已编译二进制，有新版则校验 SHA-256 和版本号后更新，已最新或本机版本更高则保留。这里更新的是 Agent Hub CLI，不是用户的资产、插件或其他 Agent。不跟随 `main` 提交，不自动降级。支持 macOS 14+ 的 Apple Silicon / Intel；不需要 Swift、Xcode 或 Git。Windows / Linux 暂不支持。默认安装到 `~/.local/bin/agent-hub`，不用 sudo。用户设置了 `AGENT_HUB_CLI_BIN_DIR` / `AGENT_HUB_CLI_STATE_DIR` 时沿用同一配置。

- 检查或安装非 0 退出时停止，报告真实原因；不能把网络失败说成“已最新”，不能静默用旧版继续。Release 不存在、架构不支持或校验失败时原样报告，不回退到源码编译。
- 脚本拒绝非托管同名命令时报告冲突，不删除或覆盖它。脚本缺失时说明 Skill 安装不完整，不能跳过检查。
- 成功后使用 `${AGENT_HUB_CLI_BIN_DIR:-$HOME/.local/bin}/agent-hub` 的绝对路径执行后续命令，避免 PATH 命中其他旧版。下文 `agent-hub` 均指这个已检查的可执行文件。
- 可用 `agent-hub --version` 查看已安装版本；脚本的 `--check` 仅检查，退出码 10 表示缺失或需要更新，0 表示已最新或本机版本更高，其他非零是失败。正常任务使用 `--ensure`，不要只检查而不更新。

随后运行 `agent-hub --help`，只使用帮助里的结构化选项。不要发明未列出的参数，不要把密码放进命令行。

## 连接与凭据

- 服务地址使用用户已配置的 `AGENT_HUB_BASE_URL`，或明确给出的 `--base-url`。未设置时 CLI 默认 `http://127.0.0.1:3040`；这不是公共服务地址。远程服务地址未知时先询问，不猜域名，不自行启动服务或读取其他项目的 `.env`。
- 云端资产、导入上传、绑定、计划与状态需要 `AGENT_HUB_TOKEN`（PAT）。优先沿用环境变量，不回显其值，不用 `env`/`printenv` 导出整个环境。示例不填写真实凭据。
- `auth login --display-name "显示名"` 只从 `AGENT_HUB_PASSWORD` 读取密码，也可用 `AGENT_HUB_DISPLAY_NAME` 提供显示名。不带 `--persist` 时返回的是登录会话，不是 PAT；不要拿会话当资产接口凭据，也不要在回复里粘贴登录输出。`auth login --persist` 会登记或复用本机设备、签发设备 PAT 并保存到 CLI 自己的钥匙串，不读取或写入 App 登录；`auth status`、`auth restore`、`auth logout` 管理这份 CLI 登录。密码只通过既有环境变量或安全输入传递，不回显 PAT。
- 本地 `import scan`、插件管理、外部来源搜索/预览及默认本机安装不需要 Hub PAT；来源插件可能另有认证。不要为了这些操作要求用户先登录 Hub。

## 按任务选择入口

| 用户目标 | 操作与需要读取的说明 |
| --- | --- |
| 找资产、查详情、改标题/标签、创建资产身份 | [云端资产与导入](references/assets-and-import.md) |
| 把本地 Skill 内容上传到 Hub | 同上；先 scan，再审查范围和 content JSON，最后 apply |
| 从外部广场搜索、预览、安装或更新 Skill | [插件与本机安装](references/plugins-and-sources.md) |
| 把 Hub 托管 Skill 正式安装到本机、处理确认、配置或更新安装 | [云端托管 Skill 安装](references/hosted-installations.md) |
| 安装、配置、检查、更新或移除来源插件 | [插件与本机安装](references/plugins-and-sources.md)；插件是本机程序，不等于 Skill |
| 绑定资产、生成计划、诊断 deploy apply 或查设备期望状态 | [绑定与部署诊断](references/bindings-and-deploy.md) |

只读当前任务相关的参考文件。后文用 `"$hub_cli"` 表示安装检查通过后的绝对路径，可在当前 shell 中设置：

```bash
hub_cli="${AGENT_HUB_CLI_BIN_DIR:-$HOME/.local/bin}/agent-hub"
"$hub_cli" --help
```

文档中的 `<asset-id>`、`<plugin-id>` 等是占位符，要替换为实际响应或用户提供的值。不同 shell 调用不一定保留变量，必要时重新设置 `hub_cli`。参数以本次安装的 CLI 帮助为准；如果缺少某命令，报告版本与缺失能力，不臆造参数或回退到源码编译。

## 执行和判断结果

1. 从用户请求及现有上下文确定对象、来源、Agent、范围。已有 ID 直接读取；只有名称先搜索。多个候选无法唯一确定时展示候选再询问，不自动选第一条。只补问当前操作必需的缺项。
2. 优先 `--json` 获取 `{ok,data,error,requestId}`；同时检查进程退出码和 `ok`。失败时保留 `error.code`、`error.message` 与 requestId，敏感值脱敏。成功后从 `data` 取真实 ID，不解析人类可读表格来拼请求。
3. 已授权的操作直接完成。搜索/预览不授权安装；本机安装不自动授权上传内容或同步云端。写请求可用 `--idempotency-key` 指定一次逻辑操作的稳定键；超时后先核对实际状态，同一请求重试沿用原键，参数改变则用新键。不要循环重试写请求。
4. 以实际结果描述完成程度：

| 成功结果 | 能说明什么 |
| --- | --- |
| assets create 不带 content-file / assets update | 资产身份或元数据已保存，不代表正文、Revision 或安装完成 |
| assets create --content-file / revisions create | 按真实响应确认资产和 Revision 已发布，不代表本机已安装 |
| import scan | 本机扫描完成，未上传 |
| import apply | 上传校验任务已提交；根据 jobStatus 报告，不提前称已发布 |
| bindings add/remove | 云端绑定已变更；解除绑定不等于卸载 |
| deploy plan/status | 计划或期望状态；不证明本机已落盘 |
| deploy apply 的 begin | 服务端接受开始请求；当前 apply 入口仍不写 Agent 目录 |
| installations install | 读取 data.installed、receiptPending 和逐项 items；只有全部目标完成时 installed=true |
| sources install 的 installed=true | 至少一项本机受管安装完成，不代表所有选中 Agent 都完成；同时检查 ok、退出码和逐项 items，另读逐项及顶层 metadataSync |

`assets search` 只列出云端资产，不创建也不安装。`deploy status` 只返回设备期望状态，不证明本机文件已经写入。

5. 完成时简短报告：对象/ID、实际完成阶段、Agent 和范围（若安装）、失败码或待办。安装成功也不推断目标 Agent 已重载或运行验证通过。

## 文件与能力边界

使用 CLI 的正式入口，不手工复制到 Agent 目录，不改安装台账，不用 fixture/debug 入口绕过门禁。首次安装遇到既有同名文件、更新遇到外部修改或恢复日志冲突时停止，保留用户文件。不要为了通过安装而删除、改名或重算受管记录。用户明确要求覆盖这一处已有 Skill 时，CLI 在 `sources install` 或 `installations install` 加上 `--replace-selected`，应用在安装表单打开「覆盖选定目录中已有的 Skill」。这只替换本次选定的一个真实目录，不跟随快捷方式，不影响其他 Skill，也不会变成自动更新的默认行为；CLI 的多 Agent 选择解析为多个不同目录时会拒绝，不能拆成多次命令绕过。

原生 Skill 可走已开放能力；command、prompt、rule 的部署门仍关闭。不要把这些类型改装成 Skill，也不要把路径触发 Rule 写成常驻 `AGENTS.md` 等指令。新增客户端支持安装目录不等于做过运行时验证。

## 错误处理速查

| 退出码/错误 | 下一步 |
| --- | --- |
| 2 / VALIDATION、NOT_FOUND | 对照帮助检查参数、ID 与输入，修正明确的问题后再执行 |
| 3 / UNAUTHENTICATED | 检查 PAT 是否配置、服务地址是否正确；不输出凭据 |
| 4 / CONFLICT、IDEMPOTENCY_REPLAY | 读取当前对象核对版本/重复请求，不盲目重建 |
| 5 / STALE_PLAN、TARGET_PATH_CONFLICT、EXTERNAL_WRITE_CONFLICT、ROOT_IDENTITY_CHANGED、RECOVERY_REQUIRED | 停止本次写入，保留文件；hosted 安装给出 reviewPath 时按审阅确认流程处理，其他冲突先解决实际状态再生成新计划 |
| 6 / NETWORK | 报告网络失败；写操作结果可能不确定，先查状态 |
| 7 / INVOCATION_REPAIR_REQUIRED | 读取当前项 reviewPath，审查后用 repair-invocation --confirm 继续原批次；没有确认不上传、不安装 |
| 7 / UNSUPPORTED、PRECONDITION_FAILED、PENDING_COMPILATION、CROSS_READER_SEMANTIC_GAP | 保留真实错误码；不改类型、目录或门禁去强行部署 |
| 8 / FORBIDDEN 或本机权限 | 检查服务权限或目标权限，不用 sudo 强行写入 |
| PLUGIN_TRUST_REQUIRED、AUTH_REQUIRED、PLUGIN_CHECK_FAILED | 按插件参考处理信任、来源认证或运行依赖 |

服务端 begin 失败时保留其错误码；只有本地入口实际返回 PRECONDITION_FAILED 才这样报告。`data: null`、`deployed: false`、`filesWritten: 0` 或 “No file is written.” 都不能描述成部署成功。其他错误保留原码和信息，不强行套用表格。
