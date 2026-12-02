# 云端托管 Skill 的本机安装

云端托管资产用 `installations install` 正式安装到本机 Agent。`deploy plan/apply` 是另一套计划与诊断入口；当前 `deploy apply` 仍不写 Agent 目录，不能用 begin、计划或绑定成功代替安装结果。

## 安装到一个或多个 Agent

需要可用 PAT、当前服务账户和已登记的本机设备。CLI 使用自己的登录，不读取 App 登录；可先查看 `auth status` 与 `devices list`。只有名称而没有 asset ID 时先搜索并读取真实资产，不猜测 UUID。

```bash
"$hub_cli" installations install --asset-id "<asset-id>" --agent claude --scope global --json
"$hub_cli" installations install --asset-id "<asset-id>" --agent claude --agent codex --agent grok --scope global --json
"$hub_cli" installations install --asset-id "<asset-id>" --agent codex --scope project --project "/absolute/path/to/project" --automatic-updates false --json
```

- 多 Agent 使用重复 `--agent`，不要拼成逗号分隔的一个参数。共用同一目录的 Agent 只写一次。
- 全局范围是 `global`；项目范围是 `project`，并必须传用户选定的绝对 `--project`。不要从 cwd 或云端路径猜测。
- `--automatic-updates` 只接受 `true|false`，省略为 `true`。`false` 固定本次选择的版本，之后可用 `installations configure` 改回自动更新。
- 批次在某项失败或等待确认时停止，已经完成的项保留，后续项标为 `pending`。不能只看进程最终成功或失败就推断每个 Agent 的状态。
- 先检查退出码和信封 `ok`，再检查 `data.installed`、`data.receiptPending` 及 `data.items[*]`。只有全部目标完成时 `installed=true`；`receiptPending=true` 表示本机结果已保存，但服务端回执仍待确认。

## 调用方式修复与旧订阅确认

安装可能返回 `INVOCATION_REPAIR_REQUIRED` 或 `TARGET_PATH_CONFLICT`，并在当前项给出 `reviewPath`。原始安装会保存完整批次，不需要重跑安装或手动重输 Agent 列表。

先阅读审阅文件中的 findings/candidates，确认它属于当前服务、账户、设备和目标资产。不要手改 completed、digest、fingerprint 或安装 ID 来绕过检查。确认后按错误类型选择一条：

```bash
"$hub_cli" installations repair-invocation --review-file "/absolute/path/to/invocation-repair.json" --confirm --json
"$hub_cli" installations resolve-subscriptions --review-file "/absolute/path/to/legacy-subscription.json" --confirm --json
```

- 没有 `--confirm` 不会发布修正、修改订阅或安装。
- 确认后从当前点继续原批次；已完成项会重新核对台账和文件完整性，不重复安装，剩余项保持原顺序和共享目录去重。
- 部分失败仍非零退出并保留 `data.items`。修复发布成功不等于所有 Agent 已安装，继续看最终结果。
- 也可用 `installations review` 只生成调用方式审阅文件，不发布、不安装；多 Agent 同样使用重复 `--agent`。参数与输出位置以当前帮助为准。

## 覆盖、查询和更新

只有用户明确要求覆盖这一处已有 Skill 时才加 `--replace-selected`：

```bash
"$hub_cli" installations install --asset-id "<asset-id>" --agent claude --scope global --replace-selected --json
```

它只替换本次选定的一个真实 Skill 目录，不跟随软链，不影响其他 Skill，也不会成为后台自动更新的默认行为。选择解析为多个不同目录时会在写入前拒绝；不要为了绕过拒绝而分批覆盖。

```bash
"$hub_cli" installations list --json
"$hub_cli" installations get --id "<installation-id>" --json
"$hub_cli" installations check --json
"$hub_cli" installations configure --id "<installation-id>" --automatic-updates false --json
"$hub_cli" installations update --detailed --json
"$hub_cli" sync run --once --json
```

`check` 发现异常项时非零退出。`update` 只处理开启自动更新的记录，共享中央实体每轮只更新一次；`--detailed` 返回逐项 updated/skipped/failed/receiptPending。`sync run --watch` 可在当前进程持续检查，退出即停止，不安装后台服务。

`installations uninstall` 用于已纳管的 `hubCheckout` 或外部来源记录；正式 `hubRevision` hosted 安装当前没有卸载入口。不要手工删除 Agent 目录或台账来冒充受管卸载。
