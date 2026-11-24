---
name: agent-hub
description: 通过 agent-hub CLI 搜索、创建、绑定、计划和查看 Agent Hub 资产。保存资产不是部署。技能编译门已开放，但 deploy apply 仍不写本机 Agent 目录。apply 失败时必须原样报告错误码。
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
5. `deploy apply --plan-file`：读取计划 JSON，或上一步 `--json` 输出的整封信封。这才是部署入口。
6. `deploy status --device-id`：查看期望状态。它不能证明本机文件已经写好。

需要机器可读结果时加 `--json`。信封是 `{ok,data,error,requestId}`。`ok: true` 只表示该命令自己成功。

## 编译门

技能 profile 已开放。命令、提示词和规则仍关闭。`deploy apply` 这个入口仍然不写本机 Agent 目录。它拒绝时非 0 退出。

不要把技能门开放说成本机文件已经写入。

`--json` 时读取 `error.code`。门拒绝的代码是 `PRECONDITION_FAILED`。把这个代码原样告诉用户，不要改成别的代码，不要说已部署、已生效、已写入或成功。

人类可读输出里的失败同样不是部署。`data` 在失败时为空。不要根据计划、绑定或资产 id 推断文件已经落盘。

服务端如果返回 `VALIDATION`、`CONFLICT`、`STALE_PLAN`、`UNSUPPORTED` 或其他代码，也原样报告，并停在这一步。不要自行改目标目录把部署做完。

## 退出码

- 0 成功
- 2 参数或校验
- 3 未认证
- 4 版本冲突
- 5 部署冲突
- 6 网络
- 7 不支持，或编译门拒绝（含 `PRECONDITION_FAILED`）
- 8 本地权限或 `FORBIDDEN`

失败示例只说明形状，不含密钥：

```json
{
  "ok": false,
  "data": null,
  "error": {
    "code": "PRECONDITION_FAILED",
    "message": "<原样转述>",
    "details": null
  },
  "requestId": "<id>"
}
```
