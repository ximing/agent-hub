---
name: agent-hub
description: 通过 agent-hub CLI 搜索、创建、绑定、计划和查看 Agent Hub 资产。保存资产不是部署。技能编译门已开放。deploy apply 有 PAT 时会先 begin，但 begin 成功仍不写本机 Agent 目录。apply 失败时必须原样报告错误码。
user-invocable: true
disable-model-invocation: true
---

# agent-hub

用 `agent-hub` CLI 管理资产。不要绕过 CLI 去改本机 Agent 目录或安装清单。

## CLI 安装与更新（每次调用先做）

本 Skill 必须连同 `scripts/` 一起安装。先找到本 Skill 目录中的 [安装脚本](scripts/install-cli.sh)，使用它的实际绝对路径运行，不依赖当前工作目录：

```bash
bash "<本 Skill 目录>/scripts/install-cli.sh" --ensure
```

脚本比较本机版本与 GitHub Release 最新稳定版本（`cli-vX.Y.Z`）：缺失则下载已编译二进制，有新版则校验 SHA-256 和版本号后更新，已最新或本机版本更高则保留。这里更新的是 Agent Hub CLI，不是用户的资产、插件或其他 Agent。不跟随 `main` 提交，不自动降级。支持 macOS 14+ 的 Apple Silicon / Intel；不需要 Swift、Xcode 或 Git。Windows / Linux 暂不支持。默认安装到 `~/.local/bin/agent-hub`，不用 sudo。用户设置了 `AGENT_HUB_CLI_BIN_DIR` / `AGENT_HUB_CLI_STATE_DIR` 时沿用同一配置。

- 检查或安装非 0 退出时停止，报告真实原因；不能把网络失败说成“已最新”，不能静默用旧版继续。Release 不存在、架构不支持或校验失败时原样报告，不回退到源码编译。
- 脚本拒绝非托管同名命令时报告冲突，不删除或覆盖它。脚本缺失时说明 Skill 安装不完整，不能跳过检查。
- 成功后使用 `${AGENT_HUB_CLI_BIN_DIR:-$HOME/.local/bin}/agent-hub` 的绝对路径执行后续命令，避免 PATH 命中其他旧版。下文 `agent-hub` 均指这个已检查的可执行文件。
- 可用 `agent-hub --version` 查看已安装版本；脚本的 `--check` 仅检查，退出码 10 表示缺失或需要更新，0 表示已最新或本机版本更高，其他非零是失败。正常任务使用 `--ensure`，不要只检查而不更新。

随后运行 `agent-hub --help`，只使用帮助里的结构化选项。不要发明未列出的参数，不要把密码放进命令行。

## 认证

- 资产、绑定、计划、状态使用调用环境里的 `AGENT_HUB_TOKEN`（PAT），或 `--token`。
- `auth login` 只从环境变量 `AGENT_HUB_PASSWORD` 读取密码，并需要 `--display-name` 或 `AGENT_HUB_DISPLAY_NAME`。登录得到的是会话，不是 PAT，不能拿它调用资产接口。
- 不要把令牌、PAT、会话或密码写进本 Skill、仓库、资产正文或命令示例。本文件不包含任何密钥。

## 流程

按这个顺序做。每一步的成功含义都不同。

1. `assets search`：检索。可以带 `--kind`、`--q`、`--cursor`。
2. `assets create`：在服务端保存资产身份。这不是部署，也没有写入目标 Agent。
3. `bindings add`：新建绑定。`--generation` 传 `0`。绑定成功仍然不是已部署。
4. `deploy plan`：向服务端要一份计划。计划成功仍然不是已部署。请求体不含本机绝对路径。
5. `deploy apply --plan-file`：读取计划 JSON，或上一步 `--json` 输出的整封信封。有 PAT 时先调用 begin。技能 profile 的 begin 可以通过；命令、提示词和规则的 begin 仍被拒绝。begin 成功仍然不是已部署。本地入口随后仍不写 Agent 目录。
6. `deploy status --device-id`：查看期望状态。它不能证明本机文件已经写好。

需要机器可读结果时加 `--json`。信封是 `{ok,data,error,requestId}`。`ok: true` 只表示该命令自己成功。

## 编译门

技能 profile 已开放。命令、提示词和规则仍关闭。

`deploy apply` 不写本机 Agent 目录。本地拒绝时非 0 退出。`--json` 的 `error.code` 是 `PRECONDITION_FAILED`，`error.details.deployed` 为 false。把 `error.code` 和 `error.message` 原样告诉用户。本地 message 含有 “No file is written.” 不要改成别的代码，不要说已部署、已生效、已写入或成功。

begin 先失败时，报告服务端返回的 `error.code`，不要改写成 `PRECONDITION_FAILED`。`VALIDATION`、`CONFLICT`、`STALE_PLAN`、`UNSUPPORTED`、`CROSS_READER_SEMANTIC_GAP` 都原样保留，并停在这一步。不要自行改目标目录把部署做完。

人类可读失败写在 stderr，同样不是部署。`--json` 失败时 `data` 为 null。不要根据计划、绑定、资产 id 或一次成功的 begin 推断文件已经落盘。

## 退出码

完整对照在 `agent-hub --help`。

- 0 成功
- 2 参数或校验（`VALIDATION`、`NOT_FOUND`）
- 3 未认证（缺少 PAT，或 `UNAUTHENTICATED`）
- 4 版本冲突（`CONFLICT`、`IDEMPOTENCY_REPLAY`）
- 5 部署冲突（`STALE_PLAN`、`TARGET_PATH_CONFLICT`、`EXTERNAL_WRITE_CONFLICT`、`ROOT_IDENTITY_CHANGED`、`RECOVERY_REQUIRED`）
- 6 网络（`NETWORK`）
- 7 不支持或编译门拒绝（`UNSUPPORTED`、`PRECONDITION_FAILED`、`PENDING_COMPILATION`、`CROSS_READER_SEMANTIC_GAP` 等）
- 8 本地权限或 `FORBIDDEN`

本地门拒绝只说明该条路径的形状，不含密钥：

```json
{
  "ok": false,
  "data": null,
  "error": {
    "code": "PRECONDITION_FAILED",
    "message": "<原样转述>",
    "details": {
      "deployed": false,
      "filesWritten": 0,
      "profileDeployable": false,
      "status": "refused"
    }
  },
  "requestId": "<id>"
}
```
