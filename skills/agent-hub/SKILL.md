---
name: agent-hub
description: 通过 agent-hub CLI 搜索、创建、绑定、计划和查看 Agent Hub 资产。保存资产不是部署。技能编译门已开放。deploy apply 有 PAT 时会先 begin，但 begin 成功仍不写本机 Agent 目录。apply 失败时必须原样报告错误码。
user-invocable: true
disable-model-invocation: true
---

# agent-hub

用 `agent-hub` CLI 管理资产。不要绕过 CLI 去改本机 Agent 目录或安装清单。

先运行 `agent-hub --help`，只使用帮助里的结构化选项。不要发明未列出的参数，不要把密码放进命令行。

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
